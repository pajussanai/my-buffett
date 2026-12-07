// 대시보드 데이터 기준일(priceAsOf): 보유 자산에 쓰인 가격 날짜만, 직접 입력 우선, 미래 날짜 제외, 가격 없음은 날짜를 만들지 않음
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);
DateTime day(int m, int dd) => DateTime.utc(2026, m, dd);

const acc = Account(id: 'acc', userId: 'u', name: '증권', institution: '테스트', type: AccountType.brokerage);
const sam = Asset(id: 'sam', userId: 'u', name: '삼성전자', symbol: '005930', currency: 'KRW', assetClass: AssetClass.krStock);
const etf = Asset(id: 'etf', userId: 'u', name: 'KODEX 200', symbol: '069500', currency: 'KRW', assetClass: AssetClass.krStock);
const btc = Asset(id: 'btc', userId: 'u', name: 'BTC', currency: 'KRW', assetClass: AssetClass.crypto);
const nop = Asset(id: 'nop', userId: 'u', name: '가격 없음', symbol: '000000', currency: 'KRW', assetClass: AssetClass.krStock);
const dep = Asset(id: 'dep', userId: 'u', name: '예금', currency: 'KRW', assetClass: AssetClass.cashEquivalent);

Txn open(String asset, String q) => Txn(
    id: 'o-$asset', userId: 'u', accountId: 'acc', assetId: asset, type: TxnType.openingBalance, tradeDate: day(11, 1),
    quantity: d(q), price: d('1000'), fee: Decimal.zero, tax: Decimal.zero, currency: 'KRW');
PriceQuote q(String asset, DateTime date, String p, {bool auto = false}) =>
    PriceQuote(assetId: asset, price: d(p), currency: 'KRW', date: date, automatic: auto, source: auto ? 'datagokr' : 'manual');

PortfolioReport report(List<Asset> assets, List<Txn> txns, {List<PriceQuote> manual = const [], List<PriceQuote> auto = const []}) =>
    computePortfolio(accounts: [acc], assets: assets, txns: txns, prices: latestPriceQuotes(mergePriceQuotes(manual: manual, automatic: auto, assets: assets)));

void main() {
  final today = day(12, 2);

  test('가장 최근·가장 오래된 기준일, 오래됨은 성과 화면과 같은 기준(주식 7일·코인 2일)', () {
    final r = report([sam, etf, btc], [open('sam', '1'), open('etf', '1'), open('btc', '1')],
        auto: [q('sam', day(12, 1), '193200', auto: true), q('etf', day(11, 20), '83000', auto: true), q('btc', day(11, 29), '1', auto: true)]);
    final a = priceAsOf(r, today);
    expect([a.latest, a.oldest, a.priced, a.stale, a.unpriced, a.future], [day(12, 1), day(11, 20), 3, 2, 0, 0]);
    // 경계: 정확히 7일 전은 오래됨 아님(> 7 일 때만)
    final edge = priceAsOf(report([sam], [open('sam', '1')], auto: [q('sam', day(11, 25), '1', auto: true)]), today);
    expect(edge.stale, 0);
  });

  test('같은 날 직접 입력과 자동 시세가 있으면 직접 입력이 평가에 쓰이고 기준일도 그 날짜', () {
    final r = report([sam], [open('sam', '1')], manual: [q('sam', day(12, 1), '190000')], auto: [q('sam', day(12, 1), '193200', auto: true)]);
    expect(r.holdings.single.price, d('190000'));
    expect(priceAsOf(r, today).latest, day(12, 1));
  });

  test('미래 날짜 가격은 기준일로 쓰지 않음, 가격 없는 자산은 날짜를 만들지 않음, 현금성·매도 끝난 자산은 제외', () {
    final r = report([sam, nop, dep, etf], [
      open('sam', '1'),
      open('nop', '1'),
      open('dep', '1'),
      open('etf', '1'),
      Txn(id: 's', userId: 'u', accountId: 'acc', assetId: 'etf', type: TxnType.sell, tradeDate: day(11, 2), quantity: d('1'), price: d('1000'), fee: Decimal.zero, tax: Decimal.zero, currency: 'KRW'),
    ], manual: [q('sam', day(12, 5), '1'), q('etf', day(12, 1), '1')]);
    final a = priceAsOf(r, today);
    expect([a.latest, a.priced, a.future, a.unpriced, a.none], [null, 0, 1, 1, false]);
  });

  test('보유 없음·현금성만 → none(임의 날짜 없음)', () {
    expect(priceAsOf(report([dep], [open('dep', '1')]), today).none, true);
    expect(priceAsOf(report([], []), today).latest, isNull);
  });
}
