import 'package:decimal/decimal.dart';
import 'package:flutter/foundation.dart';
import 'package:mb_core/mb_core.dart';

import '../api/api_client.dart';
import 'portfolio_api.dart';

/// 로그인 사용자 한 명의 포트폴리오 상태. 서버에서 원본(계좌·자산·거래·시세·환율)을 받아
/// mb_core 계산 엔진(computePortfolio)으로 화면 값을 만든다. 저장·삭제 뒤에는 다시 받아 계산한다.
class PortfolioStore extends ChangeNotifier {
  PortfolioStore(this.api);
  final PortfolioApi api;

  bool loading = false;
  ApiException? error;
  PortfolioData? data;
  PortfolioReport? report;

  // 성과 분석(Phase 7-1): 성과 화면을 처음 열 때 이력을 받고, 이후 저장·삭제 때마다 함께 다시 받는다.
  HistoryData? history;
  PerformanceReport? performance;
  bool historyLoading = false;
  ApiException? historyError;

  /// API 오류가 아닌 실패(응답 해석·계산 예외). 화면에 사유와 재시도를 보여 준다.
  String? historyFailure;
  bool _historyWanted = false;

  /// 평가 기준일(오늘, 날짜만). 시험에서 바꿀 수 있다.
  DateTime Function() today = () {
    final n = DateTime.now();
    return DateTime.utc(n.year, n.month, n.day);
  };

  bool get isConfigured => api.isConfigured;
  List<Account> get accounts => data?.accounts ?? const [];
  List<Asset> get assets => data?.assets ?? const [];
  List<Txn> get txns => data?.txns ?? const [];

  Account? account(String? id) => accounts.where((a) => a.id == id).firstOrNull;
  Asset? asset(String? id) => assets.where((a) => a.id == id).firstOrNull;
  /// 직접 입력 + 자동 수집을 같은 규칙(mb_core mergePriceQuotes)으로 합친 자산별 최신 가격
  List<PriceQuote> latestPrices = const [];
  PriceQuote? latestPrice(String assetId) => latestPrices.where((p) => p.assetId == assetId).firstOrNull;
  AssetHolding? holding(String assetId) => report?.holdings.where((h) => h.asset.id == assetId).firstOrNull;

  /// 계좌·자산의 현재 보유 수량(거래 입력 시 초과 매도 경고용). [excludeTxnId] 는 수정 중인 거래.
  Decimal positionQuantity(String accountId, String assetId, {String? excludeTxnId}) {
    final d = data;
    if (d == null) return Decimal.zero;
    final r = computePortfolio(
      accounts: d.accounts,
      assets: d.assets,
      txns: d.txns.where((t) => t.id != excludeTxnId).toList(),
    );
    return r.holdings
            .where((h) => h.asset.id == assetId)
            .expand((h) => h.positions)
            .where((p) => p.accountId == accountId)
            .firstOrNull
            ?.quantity ??
        Decimal.zero;
  }

  int _oversells(List<Txn> list) => computePortfolio(accounts: accounts, assets: assets, txns: list)
      .issues
      .where((i) => i.kind == IssueKind.oversell)
      .length;

  /// 거래 목록을 [next] 로 바꾸면 "보유보다 많이 매도·출고"한 기록이 새로 생기는지(정합성 검사).
  /// 매도 입력·수정뿐 아니라, 매수를 지워 이후 매도가 보유를 넘게 되는 경우도 잡는다.
  bool breaksHoldings(List<Txn> next) => _oversells(next) > _oversells(txns);

  Future<void> load() async {
    if (!api.isConfigured) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final d = await api.fetch();
      data = d;
      latestPrices = latestPriceQuotes(mergePriceQuotes(manual: d.prices, automatic: d.autoPrices, assets: d.assets));
      report = computePortfolio(accounts: d.accounts, assets: d.assets, txns: d.txns, prices: latestPrices, fx: d.fx);
    } on ApiException catch (e) {
      error = e;
    } finally {
      loading = false;
      notifyListeners();
    }
    if (_historyWanted && error == null) await loadHistory();
  }

  /// 첫 거래일 10일 전(가격 유효 기한 7일 + 여유)부터 오늘까지 이력을 받아 성과를 계산한다.
  Future<void> loadHistory() async {
    _historyWanted = true;
    final d = data;
    if (d == null || !api.isConfigured || historyLoading) return;
    if (d.txns.isEmpty) {
      history = null;
      performance = null;
      notifyListeners();
      return;
    }
    historyLoading = true;
    historyError = null;
    historyFailure = null;
    notifyListeners();
    try {
      final asOf = today();
      final first = d.txns.map((t) => t.tradeDate).reduce((a, b) => a.isBefore(b) ? a : b);
      final h = await api.fetchHistory(from: first.subtract(const Duration(days: 10)), to: asOf);
      history = h;
      performance = computePerformance(
        accounts: d.accounts,
        assets: d.assets,
        txns: d.txns,
        // 포트폴리오와 같은 선택 규칙(같은 날 직접 입력 우선, 통화 불일치 자동 시세 제외). 이력 + 최근값 모두 넣고 (자산, 날짜)로 하나만 남긴다
        priceHistory: mergePriceQuotes(manual: [...h.prices, ...d.prices], automatic: [...h.autoPrices, ...d.autoPrices], assets: d.assets),
        fxHistory: _merge(h.fx, d.fx, (q) => '${q.currency}|${q.date}'),
        asOf: asOf,
      );
    } on ApiException catch (e) {
      historyError = e;
    } catch (e, st) {
      // 응답 해석·계산 중 예외(API 오류가 아님)도 무한 로딩이 되지 않도록 오류 상태로 바꾼다
      historyFailure = '성과를 계산하지 못했어요. 다시 시도해 주세요. 계속되면 오류 내용을 알려 주세요.';
      debugPrint('loadHistory 실패: $e\n$st');
    } finally {
      historyLoading = false;
      notifyListeners();
    }
  }

  /// 이력 + 최근값(기간 밖의 마지막 가격도 기준일 평가에 쓰일 수 있다). 같은 날은 이력 쪽을 쓴다.
  static List<T> _merge<T>(List<T> history, List<T> latest, String Function(T) key) {
    final seen = {for (final x in history) key(x)};
    return [...history, ...latest.where((x) => !seen.contains(key(x)))];
  }

  /// 저장·삭제를 실행하고 성공하면 다시 불러온다. 실패하면 사용자에게 보여 줄 메시지를 돌려준다.
  Future<String?> mutate(Future<void> Function(PortfolioApi api) op) async {
    try {
      await op(api);
    } on ApiException catch (e) {
      return e.message;
    }
    await load();
    return error?.message;
  }
}
