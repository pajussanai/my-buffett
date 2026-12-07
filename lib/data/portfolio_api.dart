import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';

import '../api/api_client.dart';

/// 서버에서 한 번에 받는 포트폴리오 원본 데이터(GET /portfolio)
class PortfolioData {
  const PortfolioData({
    required this.accounts,
    required this.assets,
    required this.txns,
    required this.prices,
    required this.fx,
    this.autoPrices = const [],
    this.truncated = false,
  });

  final List<Account> accounts;
  final List<Asset> assets;
  final List<Txn> txns;
  final List<PriceQuote> prices;
  final List<FxQuote> fx;

  /// 연결된 공용 종목의 자동 수집 시세(출처별 최신). 직접 입력 가격(prices)과 합치는 규칙은 mb_core mergePriceQuotes
  final List<PriceQuote> autoPrices;

  /// 거래가 5,000건을 넘어 일부만 받았는지
  final bool truncated;
}

/// 데이터 출처(공용 data_source)
class DataSourceInfo {
  const DataSourceInfo({required this.id, required this.name, required this.kind, this.url, this.terms});
  final String id;
  final String name;
  final String kind;
  final String? url;
  final String? terms;
}

/// 성과 분석용 가격·환율 이력(GET /history). 없는 날은 오지 않는다(서버도 만들지 않음).
class HistoryData {
  const HistoryData({
    required this.from,
    required this.to,
    required this.prices,
    required this.fx,
    required this.sources,
    this.autoPrices = const [],
    this.truncated = false,
  });
  final DateTime from;
  final DateTime to;
  final List<PriceQuote> prices;
  final List<FxQuote> fx;
  final List<DataSourceInfo> sources;

  /// 기간 안 자동 수집 시세(날짜별·출처별)
  final List<PriceQuote> autoPrices;

  /// 한도(20,000행)에 걸려 일부만 받았는지
  final bool truncated;
}

/// Workers 데이터 API(workers/src/resources.ts)와 mb_core 모델 사이 변환.
/// 금액·수량은 부동소수 오차가 없도록 문자열로 주고받는다. user_id 는 보내지 않는다.
class PortfolioApi {
  PortfolioApi(this.client);
  final ApiClient client;

  bool get isConfigured => client.isConfigured;

  Future<PortfolioData> fetch() async {
    final j = await client.getJson('/portfolio');
    return PortfolioData(
      accounts: _list(j['accounts']).map(accountFromJson).toList(),
      assets: _list(j['assets']).map(assetFromJson).toList(),
      txns: _list(j['txns']).map(txnFromJson).toList(),
      prices: _list(j['prices']).map(priceFromJson).toList(),
      fx: _list(j['fx']).map(fxFromJson).toList(),
      autoPrices: _list(j['auto_prices']).map(autoPriceFromJson).toList(),
      truncated: j['txns_truncated'] == true,
    );
  }

  Future<void> saveAccount(Account a) =>
      a.id == null ? client.sendJson('POST', '/accounts', accountToJson(a)) : client.sendJson('PUT', '/accounts/${a.id}', accountToJson(a));
  Future<void> deleteAccount(String id) => client.sendJson('DELETE', '/accounts/$id');

  Future<void> saveAsset(Asset a) =>
      a.id == null ? client.sendJson('POST', '/assets', assetToJson(a)) : client.sendJson('PUT', '/assets/${a.id}', assetToJson(a));
  Future<void> deleteAsset(String id) => client.sendJson('DELETE', '/assets/$id');

  Future<void> saveTxn(Txn t) =>
      t.id == null ? client.sendJson('POST', '/txns', txnToJson(t)) : client.sendJson('PUT', '/txns/${t.id}', txnToJson(t));

  /// 삭제 표시(원본·수정 이력은 서버에 남는다)
  Future<void> deleteTxn(String id) => client.sendJson('DELETE', '/txns/$id');

  /// 기간 [from]~[to] 의 가격·환율 이력과 출처
  Future<HistoryData> fetchHistory({required DateTime from, required DateTime to}) async {
    final j = await client.getJson('/history', query: {'from': ymd(from), 'to': ymd(to)});
    return HistoryData(
      from: _date(j['from']),
      to: _date(j['to']),
      prices: _list(j['prices']).map(priceFromJson).toList(),
      fx: _list(j['fx']).map(fxFromJson).toList(),
      sources: [
        for (final s in _list(j['sources']))
          DataSourceInfo(id: s['id'] as String, name: s['name'] as String, kind: s['kind'] as String, url: _str(s['url']), terms: _str(s['terms_note'])),
      ],
      autoPrices: _list(j['auto_prices']).map(autoPriceFromJson).toList(),
      truncated: j['prices_truncated'] == true || j['fx_truncated'] == true || j['auto_truncated'] == true,
    );
  }

  /// 연결할 공용 종목 검색(활성만, 읽기 전용)
  Future<List<InstrumentInfo>> searchInstruments({String? q, String? currency}) async {
    final j = await client.getJson('/instruments', query: {if (q != null && q.trim().isNotEmpty) 'q': q.trim(), 'currency': ?currency});
    return _list(j['items']).map(instrumentFromJson).toList();
  }

  /// 자산의 연결 상태(연결 안 됨이면 null)
  Future<InstrumentInfo?> assetInstrument(String assetId) async {
    final j = await client.getJson('/assets/$assetId/instrument');
    final i = j['instrument'];
    return i is Map<String, dynamic> ? instrumentFromJson(i) : null;
  }

  /// 연결·변경·해제(null)
  Future<void> linkInstrument(String assetId, String? instrumentId) =>
      client.sendJson('PUT', '/assets/$assetId/instrument', {'instrument_id': instrumentId});

  /// 사용자가 확인한 가격 입력(서버 0006 적용 후 사용 가능)
  Future<void> putManualPrice({required String assetId, required DateTime date, required Decimal price, required String currency}) =>
      client.sendJson('PUT', '/prices', {'asset_id': assetId, 'price_date': ymd(date), 'close': price.toString(), 'currency': currency});
}

List<Map<String, dynamic>> _list(Object? v) => v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];
Decimal? _dec(Object? v) => v == null || v == '' ? null : Decimal.tryParse(v.toString());
String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;
DateTime _date(Object? v) {
  final s = v.toString();
  final p = s.split('-').map(int.parse).toList();
  return DateTime.utc(p[0], p[1], p[2]);
}

DateTime? _ts(Object? v) => v is String ? DateTime.tryParse(v) : null;
String ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Account accountFromJson(Map<String, dynamic> j) => Account(
      id: j['id'] as String,
      userId: '',
      name: j['name'] as String,
      institution: j['institution'] as String,
      type: AccountType.fromCode(j['account_type'] as String),
      baseCurrency: (j['base_currency'] as String).trim(),
      fractionalAllowed: j['fractional_allowed'] == true,
      isActive: j['is_active'] != false,
      memo: _str(j['memo']),
    );

Map<String, Object?> accountToJson(Account a) => {
      'name': a.name,
      'institution': a.institution,
      'account_type': a.type.code,
      'base_currency': a.baseCurrency,
      'fractional_allowed': a.fractionalAllowed,
      'is_active': a.isActive,
      'memo': a.memo,
    };

Asset assetFromJson(Map<String, dynamic> j) {
  final meta = j['meta'] is Map ? (j['meta'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
  return Asset(
    id: j['id'] as String,
    userId: '',
    name: j['name'] as String,
    symbol: _str(j['symbol']),
    exchange: _str(j['exchange']),
    currency: (j['currency'] as String).trim(),
    assetClass: AssetClass.fromCode(j['asset_class'] as String),
    quantityDecimals: (j['quantity_decimals'] as num?)?.toInt() ?? 0,
    isManualValuation: j['is_manual_valuation'] == true,
    country: _str(meta['country']),
    memo: _str(meta['memo']),
    defaultAccountId: _str(meta['default_account_id']),
    targetWeight: _dec(meta['target_weight']),
    instrumentId: _str(j['instrument_id']),
  );
}

Map<String, Object?> assetToJson(Asset a) => {
      'name': a.name,
      'symbol': a.symbol,
      'exchange': a.exchange,
      'currency': a.currency,
      'asset_class': a.assetClass.code,
      'quantity_decimals': a.quantityDecimals,
      'is_manual_valuation': a.isManualValuation,
      'meta': {
        if (a.country != null) 'country': a.country,
        if (a.memo != null) 'memo': a.memo,
        if (a.defaultAccountId != null) 'default_account_id': a.defaultAccountId,
      },
    };

Txn txnFromJson(Map<String, dynamic> j) => Txn(
      id: j['id'] as String,
      userId: '',
      accountId: j['account_id'] as String,
      assetId: _str(j['asset_id']),
      type: TxnType.fromCode(j['txn_type'] as String),
      tradeDate: _date(j['trade_date']),
      settleDate: j['settle_date'] == null ? null : _date(j['settle_date']),
      quantity: _dec(j['quantity']),
      price: _dec(j['price']),
      currency: (j['currency'] as String).trim(),
      grossAmount: _dec(j['gross_amount']),
      fee: _dec(j['fee']),
      tax: _dec(j['tax']),
      fxRate: _dec(j['fx_rate']),
      fxRateKind: FxRateKind.fromCode((j['fx_rate_kind'] as String?) ?? 'none'),
      counterCurrency: _str(j['counter_currency'])?.trim(),
      counterAmount: _dec(j['counter_amount']),
      splitRatio: _dec(j['split_ratio']),
      memo: _str(j['memo']),
      createdAt: _ts(j['created_at']),
    );

Map<String, Object?> txnToJson(Txn t) => {
      'account_id': t.accountId,
      'asset_id': t.assetId,
      'txn_type': t.type.code,
      'trade_date': ymd(t.tradeDate),
      'settle_date': t.settleDate == null ? null : ymd(t.settleDate!),
      'quantity': t.quantity?.toString(),
      'price': t.price?.toString(),
      'currency': t.currency,
      'gross_amount': t.grossAmount?.toString(),
      'fee': t.fee.toString(),
      'tax': t.tax.toString(),
      'fx_rate': t.fxRate?.toString(),
      'fx_rate_kind': t.fxRateKind.code,
      'counter_currency': t.counterCurrency,
      'counter_amount': t.counterAmount?.toString(),
      'split_ratio': t.splitRatio?.toString(),
      'memo': t.memo,
    };

PriceQuote priceFromJson(Map<String, dynamic> j) => PriceQuote(
      assetId: j['asset_id'] as String,
      price: Decimal.parse(j['close'].toString()),
      currency: (j['currency'] as String).trim(),
      date: _date(j['price_date']),
      source: _str(j['source_id']),
      fetchedAt: _ts(j['fetched_at']),
    );

/// 자동 수집 시세(공용 종목 → 연결된 자산)
PriceQuote autoPriceFromJson(Map<String, dynamic> j) => PriceQuote(
      assetId: j['asset_id'] as String,
      price: Decimal.parse(j['close'].toString()),
      currency: (j['currency'] as String).trim(),
      date: _date(j['price_date']),
      source: _str(j['source_id']),
      automatic: true,
      fetchedAt: _ts(j['fetched_at']),
    );

/// 공용 종목(시장 데이터). id = "<거래소>:<기호>"
class InstrumentInfo {
  const InstrumentInfo({
    required this.id,
    required this.name,
    required this.kind,
    required this.currency,
    required this.sourceId,
    required this.sourceSymbol,
    this.altSymbols = const {},
    this.isActive = true,
  });
  final String id;
  final String name;
  final String kind;
  final String currency;
  final String sourceId;
  final String sourceSymbol;
  final Map<String, String> altSymbols;
  final bool isActive;

  String get exchange => id.split(':').first;
  String get symbol => id.substring(id.indexOf(':') + 1);
}

InstrumentInfo instrumentFromJson(Map<String, dynamic> j) => InstrumentInfo(
      id: j['id'] as String,
      name: j['name'] as String,
      kind: j['kind'] as String,
      currency: (j['currency'] as String).trim(),
      sourceId: j['source_id'] as String,
      sourceSymbol: j['source_symbol'] as String,
      altSymbols: j['alt_symbols'] is Map ? (j['alt_symbols'] as Map).map((k, v) => MapEntry('$k', '$v')) : const {},
      isActive: j['is_active'] != false,
    );

FxQuote fxFromJson(Map<String, dynamic> j) => FxQuote(
      currency: (j['base'] as String).trim(),
      rateToKrw: Decimal.parse(j['rate'].toString()),
      date: _date(j['rate_date']),
    );
