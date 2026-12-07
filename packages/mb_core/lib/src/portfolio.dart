/// 포트폴리오 현재 상태 계산(설계 docs/design/05-performance-calculation.md §3·§4·§5).
///
/// · 원가: 이동평균법, 매수 수수료·세금은 원가에 포함, 매도 시 평균 단가 유지.
/// · 원화 원가: 거래 환율(txn.fxRate)로 환산해 따로 누적(평균 매입 환율 = 원화 원가 ÷ 현지 원가).
/// · 평가: 시세가 있는 자산만. 시세가 없으면 평가액을 만들지 않고 "미확인"으로 둔다.
///   예금·현금성(cash_equivalent)은 1단위 = 1통화(원금 기준)로 본다.
/// · 원화 평가: 최근 기준 환율(fx_daily)이 있으면 그것, 없으면 마지막 거래 환율을 "추정"으로 쓴다.
/// · 누적 순투자원금 = Σ입금 − Σ출금 + 기초 잔고 원화 원가. 누적 수익률(단순)은 참고 지표.
library;

import 'package:decimal/decimal.dart';

import 'enums.dart';
import 'models.dart';

/// 자산 1단위 가격(마지막으로 확인된 값)
class PriceQuote {
  const PriceQuote({
    required this.assetId,
    required this.price,
    required this.currency,
    required this.date,
    this.source,
    this.automatic = false,
    this.fetchedAt,
  });
  final String assetId;
  final Decimal price;
  final String currency;
  final DateTime date;
  final String? source;

  /// 자동 수집 시세(공용 종목 연결, Phase 7-3). false 면 사용자가 직접 입력한 가격
  final bool automatic;

  /// 수집(또는 입력) 시각. 같은 날 값이 여럿일 때 최신을 고르는 데 쓴다
  final DateTime? fetchedAt;
}

/// 1 통화 = ? 원(KRW)
class FxQuote {
  const FxQuote({required this.currency, required this.rateToKrw, required this.date});
  final String currency;
  final Decimal rateToKrw;
  final DateTime date;
}

enum ValueBasis {
  /// 확인된 시세
  marketPrice,

  /// 예금·현금성: 원금(1단위 = 1통화)
  principal,

  /// 시세 없음 → 평가액 미확인
  unknown,
}

enum IssueKind { oversell, missingPrice, missingFx, fxEstimated, priceCurrencyMismatch, unsupportedType, missingAsset }

class PortfolioIssue {
  const PortfolioIssue(this.kind, this.message, {this.assetId, this.txnId, this.currency});
  final IssueKind kind;
  final String message;
  final String? assetId;
  final String? txnId;
  final String? currency;
}

/// 계좌 × 자산 보유분
class Position {
  Position({required this.accountId, required this.assetId});
  final String accountId;
  final String assetId;
  Decimal quantity = Decimal.zero;
  Decimal costLocal = Decimal.zero;
  Decimal costKrw = Decimal.zero;
  Decimal realizedLocal = Decimal.zero;
  Decimal realizedKrw = Decimal.zero;
  Decimal incomeLocal = Decimal.zero;
  Decimal incomeKrw = Decimal.zero;

  // 평가(계산 후 채움)
  ValueBasis basis = ValueBasis.unknown;
  Decimal? price;
  DateTime? priceDate;
  Decimal? valueLocal;
  Decimal? valueKrw;
  bool fxEstimated = false;

  bool get isOpen => quantity > Decimal.zero;
  Decimal? get avgPriceLocal => isOpen ? _div(costLocal, quantity) : null;
  Decimal? get unrealizedLocal => valueLocal == null ? null : valueLocal! - costLocal;
  Decimal? get unrealizedKrw => valueKrw == null ? null : valueKrw! - costKrw;
}

/// 자산별 합계(계좌를 합친 보유 현황)
class AssetHolding {
  AssetHolding(this.asset);
  final Asset asset;
  final List<Position> positions = [];

  Decimal get quantity => _sum(positions.map((p) => p.quantity));
  Decimal get costLocal => _sum(positions.map((p) => p.costLocal));
  Decimal get costKrw => _sum(positions.map((p) => p.costKrw));
  Decimal get realizedKrw => _sum(positions.map((p) => p.realizedKrw));
  Decimal get incomeKrw => _sum(positions.map((p) => p.incomeKrw));
  Decimal? get avgPriceLocal => quantity > Decimal.zero ? _div(costLocal, quantity) : null;
  ValueBasis get basis => positions.isEmpty ? ValueBasis.unknown : positions.first.basis;
  Decimal? get price => positions.isEmpty ? null : positions.first.price;
  DateTime? get priceDate => positions.isEmpty ? null : positions.first.priceDate;
  bool get fxEstimated => positions.any((p) => p.fxEstimated);
  List<Position> get open => positions.where((p) => p.isOpen).toList();

  Decimal? get valueLocal => _sumKnown(open.map((p) => p.valueLocal));
  Decimal? get valueKrw => _sumKnown(open.map((p) => p.valueKrw));
  Decimal? get unrealizedKrw => valueKrw == null ? null : valueKrw! - _sum(open.map((p) => p.costKrw));
}

class AccountSummary {
  AccountSummary(this.account);
  final Account account;
  final List<Position> positions = [];

  /// 통화별 현금 잔액(음수면 입금 기록이 빠졌을 가능성)
  final Map<String, Decimal> cash = {};
  Decimal? cashKrw;
  Decimal positionsValueKrw = Decimal.zero;
  int unknownValues = 0;

  Decimal? get totalKrw => cashKrw == null ? null : cashKrw! + positionsValueKrw;
}

class AllocationSlice {
  const AllocationSlice({required this.key, required this.label, required this.valueKrw, required this.weight});

  /// AssetClass.code 또는 'cash'
  final String key;
  final String label;
  final Decimal valueKrw;
  final Decimal weight;
}

class PortfolioReport {
  PortfolioReport({
    required this.accounts,
    required this.holdings,
    required this.allocation,
    required this.issues,
    required this.cashByCurrency,
    required this.securitiesValueKrw,
    required this.cashKrw,
    required this.netContributionKrw,
    required this.realizedKrw,
    required this.incomeKrw,
    required this.expensesKrw,
    required this.unrealizedKrw,
    required this.totalCostKrw,
    required this.unknownValueCount,
  });

  final List<AccountSummary> accounts;
  final List<AssetHolding> holdings;
  final List<AllocationSlice> allocation;
  final List<PortfolioIssue> issues;
  final Map<String, Decimal> cashByCurrency;

  /// 시세가 확인된 보유분 평가액 합(원화)
  final Decimal securitiesValueKrw;
  final Decimal cashKrw;
  final Decimal netContributionKrw;
  final Decimal realizedKrw;
  final Decimal incomeKrw;
  final Decimal expensesKrw;

  /// 평가액이 확인된 보유분의 미실현손익 합
  final Decimal unrealizedKrw;

  /// 보유 중인 자산의 원화 원가 합
  final Decimal totalCostKrw;

  /// 평가액을 알 수 없는 보유분(시세·환율 없음) 개수
  final int unknownValueCount;

  bool get hasData => holdings.isNotEmpty || cashByCurrency.isNotEmpty;

  /// 평가액이 모두 확인됐는지(아니면 총자산·수익률은 일부만 반영)
  bool get complete => unknownValueCount == 0 && !issues.any((i) => i.kind == IssueKind.missingFx);

  /// 총 금융자산(확인된 부분) = 평가액 + 현금
  Decimal get totalAssetsKrw => securitiesValueKrw + cashKrw;

  /// 총투자금: 입금·기초 잔고 기록이 있으면 누적 순투자원금, 없으면 보유 원가
  Decimal get investedKrw => netContributionKrw > Decimal.zero ? netContributionKrw : totalCostKrw;
  bool get investedFromCostBasis => netContributionKrw <= Decimal.zero;

  /// 누적 손익 = 총 금융자산 − 총투자금(평가가 모두 확인됐을 때만)
  Decimal? get cumulativePnlKrw => complete && investedKrw > Decimal.zero ? totalAssetsKrw - investedKrw : null;

  /// 누적 수익률(단순, 참고)
  Decimal? get cumulativeReturn => cumulativePnlKrw == null ? null : _div(cumulativePnlKrw!, investedKrw);
}

final _krw = 'KRW';

/// 포트폴리오 계산. [txns] 는 삭제 표시되지 않은 거래만 넘긴다.
PortfolioReport computePortfolio({
  required List<Account> accounts,
  required List<Asset> assets,
  required List<Txn> txns,
  List<PriceQuote> prices = const [],
  List<FxQuote> fx = const [],
}) {
  final assetById = {for (final a in assets) a.id!: a};
  final issues = <PortfolioIssue>[];
  final positions = <String, Position>{};
  final cash = <String, Map<String, Decimal>>{}; // accountId → currency → amount
  final lastTxnFx = <String, (DateTime, Decimal)>{}; // currency → (거래일, 환율)
  final fxNow = {for (final q in fx) q.currency: q};
  var netContribution = Decimal.zero;
  var expenses = Decimal.zero;
  var income = Decimal.zero;

  Position pos(String accountId, String assetId) =>
      positions.putIfAbsent('$accountId|$assetId', () => Position(accountId: accountId, assetId: assetId));
  void addCash(String accountId, String currency, Decimal amount) {
    final m = cash.putIfAbsent(accountId, () => {});
    m[currency] = (m[currency] ?? Decimal.zero) + amount;
  }

  void rememberFx(String currency, DateTime date, Decimal rate) {
    if (currency == _krw || rate <= Decimal.zero) return;
    final prev = lastTxnFx[currency];
    if (prev == null || !date.isBefore(prev.$1)) lastTxnFx[currency] = (date, rate);
  }

  final ordered = [...txns]..sort((a, b) {
      final d = a.tradeDate.compareTo(b.tradeDate);
      if (d != 0) return d;
      final c = (a.createdAt ?? a.tradeDate).compareTo(b.createdAt ?? b.tradeDate);
      return c != 0 ? c : (a.id ?? '').compareTo(b.id ?? '');
    });

  for (final t in ordered) {
    // 거래 환율: 원화 1, 외화는 거래에 기록된 환율(없으면 현재 기준 환율로 추정)
    Decimal? rate;
    if (t.currency == _krw) {
      rate = Decimal.one;
    } else if (t.fxRate != null) {
      rate = t.fxRate;
      rememberFx(t.currency, t.tradeDate, t.fxRate!);
    } else if (fxNow[t.currency] != null) {
      rate = fxNow[t.currency]!.rateToKrw;
      issues.add(PortfolioIssue(IssueKind.fxEstimated, '거래 환율이 없어 기준 환율로 추정했어요', txnId: t.id, currency: t.currency));
    } else {
      issues.add(PortfolioIssue(IssueKind.missingFx, '${t.currency} 환율이 없어 원화로 환산하지 못했어요', txnId: t.id, currency: t.currency));
    }
    Decimal krw(Decimal local) => rate == null ? Decimal.zero : local * rate;

    final q = t.quantity ?? Decimal.zero;
    final p = t.price ?? Decimal.zero;
    final gross = t.grossAmount ?? Decimal.zero;
    final costs = t.fee + t.tax;

    switch (t.type) {
      case TxnType.deposit:
        addCash(t.accountId, t.currency, gross - costs);
        netContribution += krw(gross);
      case TxnType.withdraw:
        addCash(t.accountId, t.currency, -(gross + costs));
        netContribution -= krw(gross);
      case TxnType.buy:
        if (!_hasAsset(t, assetById, issues)) continue;
        final x = pos(t.accountId, t.assetId!);
        final amount = q * p + costs;
        x.quantity += q;
        x.costLocal += amount;
        x.costKrw += krw(amount);
        addCash(t.accountId, t.currency, -amount);
      case TxnType.openingBalance:
        if (!_hasAsset(t, assetById, issues)) continue;
        final x = pos(t.accountId, t.assetId!);
        final amount = q * p + costs;
        x.quantity += q;
        x.costLocal += amount;
        x.costKrw += krw(amount);
        netContribution += krw(amount); // 기초 잔고 원화 원가 = 그날 입금으로 본다(§7)
      case TxnType.sell:
        if (!_hasAsset(t, assetById, issues)) continue;
        final x = pos(t.accountId, t.assetId!);
        final proceeds = q * p - costs;
        addCash(t.accountId, t.currency, proceeds);
        var sold = q;
        var proceedsEff = proceeds;
        if (q > x.quantity) {
          issues.add(PortfolioIssue(IssueKind.oversell, '보유 수량보다 많이 매도했어요(거래 기록을 확인하세요)', assetId: t.assetId, txnId: t.id));
          sold = x.quantity;
          proceedsEff = q > Decimal.zero ? _div(proceeds * sold, q) : Decimal.zero;
        }
        if (sold > Decimal.zero) {
          final ratio = _div(sold, x.quantity);
          final outLocal = x.costLocal * ratio;
          final outKrw = x.costKrw * ratio;
          x.realizedLocal += proceedsEff - outLocal;
          x.realizedKrw += krw(proceedsEff) - outKrw;
          x.quantity -= sold;
          x.costLocal -= outLocal;
          x.costKrw -= outKrw;
        }
        _zeroIfClosed(x);
      case TxnType.dividend || TxnType.interest:
        final net = gross - costs;
        addCash(t.accountId, t.currency, net);
        income += krw(net);
        if (t.assetId != null && assetById.containsKey(t.assetId)) {
          final x = pos(t.accountId, t.assetId!);
          x.incomeLocal += net;
          x.incomeKrw += krw(net);
        }
      case TxnType.fee || TxnType.tax:
        addCash(t.accountId, t.currency, -gross);
        expenses += krw(gross);
      case TxnType.fxExchange:
        // gross(currency) 를 팔고 counterAmount(counterCurrency) 를 산다
        addCash(t.accountId, t.currency, -(gross + costs));
        if (t.counterCurrency != null && t.counterAmount != null) {
          addCash(t.accountId, t.counterCurrency!, t.counterAmount!);
          // 원화가 한쪽이면 체결 환율을 "마지막 확인 환율"로 기억
          if (t.currency == _krw && t.counterAmount! > Decimal.zero) {
            rememberFx(t.counterCurrency!, t.tradeDate, _div(gross, t.counterAmount!));
          } else if (t.counterCurrency == _krw && gross > Decimal.zero) {
            rememberFx(t.currency, t.tradeDate, _div(t.counterAmount!, gross));
          }
        }
      case TxnType.transferIn:
        if (!_hasAsset(t, assetById, issues)) continue;
        final x = pos(t.accountId, t.assetId!);
        x.quantity += q;
        x.costLocal += q * p;
        x.costKrw += krw(q * p);
      case TxnType.transferOut:
        if (!_hasAsset(t, assetById, issues)) continue;
        final x = pos(t.accountId, t.assetId!);
        final out = q > x.quantity ? x.quantity : q;
        if (q > x.quantity) {
          issues.add(PortfolioIssue(IssueKind.oversell, '보유 수량보다 많이 이체 출고했어요', assetId: t.assetId, txnId: t.id));
        }
        if (out > Decimal.zero) {
          final ratio = _div(out, x.quantity);
          x.costLocal -= x.costLocal * ratio;
          x.costKrw -= x.costKrw * ratio;
          x.quantity -= out;
        }
        _zeroIfClosed(x);
      case TxnType.split:
        if (!_hasAsset(t, assetById, issues) || t.splitRatio == null) continue;
        final x = pos(t.accountId, t.assetId!);
        x.quantity *= t.splitRatio!; // 원가는 그대로, 평균 단가 ÷ 비율
      case TxnType.productOpen || TxnType.productMature:
        issues.add(PortfolioIssue(IssueKind.unsupportedType, '${t.type.label} 거래는 아직 계산하지 않아요', txnId: t.id));
    }
  }

  // ───── 평가 ─────
  final priceByAsset = <String, PriceQuote>{};
  for (final q in prices) {
    final prev = priceByAsset[q.assetId];
    if (prev == null || q.date.isAfter(prev.date)) priceByAsset[q.assetId] = q;
  }
  (Decimal?, bool) fxFor(String currency) {
    if (currency == _krw) return (Decimal.one, false);
    final now = fxNow[currency];
    if (now != null) return (now.rateToKrw, false);
    final last = lastTxnFx[currency];
    if (last != null) return (last.$2, true);
    return (null, false);
  }

  final fxEstimatedCurrencies = <String>{};
  final missingFxCurrencies = <String>{};
  var unknownCount = 0;
  for (final x in positions.values) {
    final asset = assetById[x.assetId]!;
    if (asset.assetClass == AssetClass.cashEquivalent) {
      x.basis = ValueBasis.principal;
      x.price = Decimal.one;
    } else if (priceByAsset[x.assetId] case final q?) {
      if (q.currency != asset.currency) {
        issues.add(PortfolioIssue(IssueKind.priceCurrencyMismatch, '시세 통화(${q.currency})가 자산 통화(${asset.currency})와 달라 평가하지 않았어요', assetId: x.assetId));
      } else {
        x.basis = ValueBasis.marketPrice;
        x.price = q.price;
        x.priceDate = q.date;
      }
    }
    if (!x.isOpen) continue;
    if (x.basis == ValueBasis.unknown) {
      unknownCount++;
      continue;
    }
    x.valueLocal = x.quantity * x.price!;
    final (rate, estimated) = fxFor(asset.currency);
    if (rate == null) {
      unknownCount++;
      missingFxCurrencies.add(asset.currency);
      continue;
    }
    x.valueKrw = x.valueLocal! * rate;
    x.fxEstimated = estimated;
    if (estimated) fxEstimatedCurrencies.add(asset.currency);
  }
  for (final x in positions.values.where((p) => p.isOpen && p.basis == ValueBasis.unknown)) {
    issues.add(PortfolioIssue(IssueKind.missingPrice, '시세가 아직 없어 평가액을 표시하지 않아요', assetId: x.assetId));
  }

  // ───── 계좌·현금 ─────
  final summaries = <String, AccountSummary>{for (final a in accounts) a.id!: AccountSummary(a)};
  final cashByCurrency = <String, Decimal>{};
  var cashKrw = Decimal.zero;
  for (final entry in cash.entries) {
    final s = summaries[entry.key];
    var accountCashKrw = Decimal.zero;
    var accountCashKnown = true;
    for (final c in entry.value.entries) {
      if (c.value == Decimal.zero) continue;
      s?.cash[c.key] = c.value;
      cashByCurrency[c.key] = (cashByCurrency[c.key] ?? Decimal.zero) + c.value;
      final (rate, estimated) = fxFor(c.key);
      if (rate == null) {
        accountCashKnown = false;
        missingFxCurrencies.add(c.key);
        continue;
      }
      if (estimated) fxEstimatedCurrencies.add(c.key);
      accountCashKrw += c.value * rate;
    }
    cashKrw += accountCashKrw;
    if (s != null) s.cashKrw = accountCashKnown ? accountCashKrw : null;
  }
  for (final s in summaries.values) {
    s.cashKrw ??= cash.containsKey(s.account.id) ? null : Decimal.zero;
  }
  for (final x in positions.values) {
    final s = summaries[x.accountId];
    if (s == null) continue;
    if (x.quantity != Decimal.zero || x.realizedKrw != Decimal.zero || x.incomeKrw != Decimal.zero) s.positions.add(x);
    if (!x.isOpen) continue;
    if (x.valueKrw == null) {
      s.unknownValues++;
    } else {
      s.positionsValueKrw += x.valueKrw!;
    }
  }
  for (final c in fxEstimatedCurrencies) {
    issues.add(PortfolioIssue(IssueKind.fxEstimated, '$c 기준 환율이 없어 마지막 거래 환율로 추정했어요', currency: c));
  }
  for (final c in missingFxCurrencies) {
    issues.add(PortfolioIssue(IssueKind.missingFx, '$c 환율이 없어 원화로 환산하지 못했어요', currency: c));
  }

  // ───── 자산별 합계·비중 ─────
  final holdings = <String, AssetHolding>{};
  for (final x in positions.values) {
    holdings.putIfAbsent(x.assetId, () => AssetHolding(assetById[x.assetId]!)).positions.add(x);
  }
  final securities = _sum(positions.values.where((p) => p.isOpen && p.valueKrw != null).map((p) => p.valueKrw!));
  final unrealized = _sum(positions.values.where((p) => p.isOpen && p.valueKrw != null).map((p) => p.valueKrw! - p.costKrw));
  final totalCost = _sum(positions.values.where((p) => p.isOpen).map((p) => p.costKrw));
  final byClass = <String, Decimal>{};
  for (final x in positions.values.where((p) => p.isOpen && p.valueKrw != null)) {
    final code = assetById[x.assetId]!.assetClass.code;
    byClass[code] = (byClass[code] ?? Decimal.zero) + x.valueKrw!;
  }
  if (cashKrw > Decimal.zero) byClass['cash'] = cashKrw;
  final allocBase = _sum(byClass.values.where((v) => v > Decimal.zero));
  final allocation = [
    for (final e in byClass.entries.where((e) => e.value > Decimal.zero))
      AllocationSlice(
        key: e.key,
        label: e.key == 'cash' ? '현금(예수금)' : AssetClass.fromCode(e.key).label,
        valueKrw: e.value,
        weight: allocBase > Decimal.zero ? _div(e.value, allocBase) : Decimal.zero,
      ),
  ]..sort((a, b) => b.valueKrw.compareTo(a.valueKrw));

  return PortfolioReport(
    accounts: summaries.values.toList(),
    holdings: holdings.values.toList()..sort((a, b) => (b.valueKrw ?? b.costKrw).compareTo(a.valueKrw ?? a.costKrw)),
    allocation: allocation,
    issues: issues,
    cashByCurrency: cashByCurrency,
    securitiesValueKrw: securities,
    cashKrw: cashKrw,
    netContributionKrw: netContribution,
    realizedKrw: _sum(positions.values.map((p) => p.realizedKrw)),
    incomeKrw: income,
    expensesKrw: expenses,
    unrealizedKrw: unrealized,
    totalCostKrw: totalCost,
    unknownValueCount: unknownCount,
  );
}

bool _hasAsset(Txn t, Map<String, Asset> assets, List<PortfolioIssue> issues) {
  if (t.assetId != null && assets.containsKey(t.assetId)) return true;
  issues.add(PortfolioIssue(IssueKind.missingAsset, '${t.type.label} 거래에 자산 정보가 없어요', txnId: t.id));
  return false;
}

void _zeroIfClosed(Position x) {
  // 수량이 0이면 원가도 0으로 정리(반올림 찌꺼기 제거, §3)
  if (x.quantity <= Decimal.zero) {
    x.quantity = Decimal.zero;
    x.costLocal = Decimal.zero;
    x.costKrw = Decimal.zero;
  }
}

Decimal _div(Decimal a, Decimal b) => (a / b).toDecimal(scaleOnInfinitePrecision: 12);
Decimal _sum(Iterable<Decimal> xs) => xs.fold(Decimal.zero, (s, x) => s + x);
Decimal? _sumKnown(Iterable<Decimal?> xs) {
  final list = xs.toList();
  if (list.isEmpty || list.any((x) => x == null)) return null;
  return _sum(list.cast<Decimal>());
}
