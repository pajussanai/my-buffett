/// 투자 성과 분석(설계 05 §5·§6·§7). Phase 6 의 portfolio.dart 는 바꾸지 않고 함께 쓴다.
///
/// 원칙: 가격·환율이 없거나 오래된 날은 평가하지 않는다(값을 만들지 않음). 그런 날이 끼면 TWR 연결을 끊고
/// "계산 가능한 구간"만 보여 준다. XIRR 은 해가 없거나 흐름이 부족하면 상태로 알리고 수익률을 내지 않는다.
///
/// 일별 평가: 그날 장 마감 기준. 가격·환율은 그날 이전 가장 가까운 값을 쓰되 기한(주식 7일·코인 2일·환율 7일)을
/// 넘으면 미확인. 외화는 기준 환율(fx_daily)이 없으면 그날까지의 마지막 거래 환율을 "추정"으로 쓴다(Phase 6 정책과 같음).
/// 외부 현금흐름(05 §2): 입금(+), 출금(−), 기초 잔고 원가(+). 매수·매도·배당·이자·수수료·환전은 포트폴리오 안의 일이다.
library;

import 'dart:math' as math;

import 'package:decimal/decimal.dart';

import 'enums.dart';
import 'models.dart';
import 'portfolio.dart';

class PerfOptions {
  const PerfOptions({this.staleStockDays = 7, this.staleCryptoDays = 2, this.staleFxDays = 7});

  /// 주식·ETF·채권·기타 가격이 이 일수보다 오래되면 미확인
  final int staleStockDays;
  final int staleCryptoDays;
  final int staleFxDays;
}

/// 자산 가격의 유효 일수(이보다 오래되면 미확인·오래됨). 성과 화면과 대시보드가 같은 기준을 쓴다
int staleDaysForAsset(Asset a, [PerfOptions options = const PerfOptions()]) =>
    a.assetClass == AssetClass.crypto ? options.staleCryptoDays : options.staleStockDays;

// ───────────────────────── XIRR ─────────────────────────

/// 투자자 관점 현금흐름(원화): 낸 돈 −, 받은 돈 +
class CashFlow {
  const CashFlow(this.date, this.amount);
  final DateTime date;
  final double amount;
}

enum XirrStatus {
  ok,

  /// 낸 돈(−)과 받은 돈(+)이 모두 있어야 한다
  insufficientFlows,

  /// 평가 시점 잔액(마지막 흐름)을 알 수 없다(시세·환율 미확인)
  incompleteValuation,

  /// 외부 흐름의 원화 환산 환율이 없다
  missingFx,

  /// NPV = 0 이 되는 수익률이 없다
  noSolution,

  /// 반복 계산이 수렴하지 않았다
  notConverged,
}

enum XirrMode {
  /// 입금·출금·기초 잔고 + 평가 시점 총자산(현금 포함) — 기본
  external,

  /// 입금 기록이 없을 때: 매수(−)·매도·배당·이자(+)·별도 수수료·세금(−) + 평가 시점 보유 평가액(현금 제외)
  tradeBased,
}

class XirrResult {
  const XirrResult(this.status, {this.rate, this.mode = XirrMode.external, this.flowCount = 0, this.start, this.end});
  final XirrStatus status;

  /// 연 수익률(예: 0.1 = 10%). status 가 ok 일 때만 값이 있다
  final double? rate;
  final XirrMode mode;
  final int flowCount;
  final DateTime? start;
  final DateTime? end;

  /// 1년 미만 기간의 연환산 값(크게 부풀 수 있어 참고용)
  bool get shortPeriod => start != null && end != null && end!.difference(start!).inDays < 365;
}

/// 불규칙 현금흐름의 연 내부수익률. 뉴턴법 → 실패하면 이분법.
XirrResult solveXirr(List<CashFlow> flows, {XirrMode mode = XirrMode.external}) {
  final fs = flows.where((f) => f.amount != 0).toList()..sort((a, b) => a.date.compareTo(b.date));
  if (fs.isEmpty || !fs.any((f) => f.amount < 0) || !fs.any((f) => f.amount > 0)) {
    return XirrResult(XirrStatus.insufficientFlows, mode: mode, flowCount: fs.length);
  }
  final t0 = fs.first.date;
  final years = [for (final f in fs) f.date.difference(t0).inDays / 365.0];
  double npv(double r) {
    var s = 0.0;
    for (var i = 0; i < fs.length; i++) {
      s += fs[i].amount / math.pow(1 + r, years[i]);
    }
    return s;
  }

  double dnpv(double r) {
    var s = 0.0;
    for (var i = 0; i < fs.length; i++) {
      s -= years[i] * fs[i].amount / math.pow(1 + r, years[i] + 1);
    }
    return s;
  }

  XirrResult ok(double r) => XirrResult(XirrStatus.ok, rate: r, mode: mode, flowCount: fs.length, start: t0, end: fs.last.date);
  final scale = fs.fold(0.0, (s, f) => s + f.amount.abs());

  // 뉴턴법
  var r = 0.1;
  for (var i = 0; i < 100; i++) {
    final f = npv(r);
    final d = dnpv(r);
    if (!f.isFinite || !d.isFinite || d == 0) break;
    final next = r - f / d;
    if (!next.isFinite || next <= -0.999999) break;
    if ((next - r).abs() < 1e-12) {
      if (npv(next).abs() <= 1e-7 * scale) return ok(next);
      break;
    }
    r = next;
  }

  // 이분법: 부호가 바뀌는 구간을 찾는다
  var lo = -0.999999, hi = 1.0;
  var flo = npv(lo), fhi = npv(hi);
  while (flo.sign == fhi.sign && hi < 1e6) {
    hi *= 4;
    fhi = npv(hi);
  }
  if (!flo.isFinite || !fhi.isFinite || flo.sign == fhi.sign) {
    return XirrResult(XirrStatus.noSolution, mode: mode, flowCount: fs.length, start: t0, end: fs.last.date);
  }
  for (var i = 0; i < 300; i++) {
    final mid = (lo + hi) / 2;
    final fm = npv(mid);
    if (fm.abs() <= 1e-9 * scale || (hi - lo) < 1e-12) return ok(mid);
    if (fm.sign == flo.sign) {
      lo = mid;
      flo = fm;
    } else {
      hi = mid;
    }
  }
  return XirrResult(XirrStatus.notConverged, mode: mode, flowCount: fs.length, start: t0, end: fs.last.date);
}

// ───────────────────────── 일별 평가 ─────────────────────────

enum DayStatus {
  /// 평가 완료
  ok,

  /// 보유·현금이 없음(시작 전 또는 전부 회수)
  empty,

  /// 시세 없음·오래됨
  unknownPrice,

  /// 환율 없음
  unknownFx,
}

class DailyValue {
  DailyValue({required this.date, required this.status, this.valueKrw, this.securitiesKrw, this.cashKrw, required this.flowKrw,
      required this.flowKnown, required this.incomeKrw, required this.investedKrw, this.fxEstimated = false, this.missing = const []});
  final DateTime date;
  final DayStatus status;

  /// 총 금융자산(평가 + 현금). status 가 ok 일 때만
  final Decimal? valueKrw;
  final Decimal? securitiesKrw;
  final Decimal? cashKrw;

  /// 그날 외부 현금흐름(입금·기초 잔고 +, 출금 −)
  final Decimal flowKrw;
  final bool flowKnown;

  /// 그날 배당·이자(세후, 원화)
  final Decimal incomeKrw;

  /// 그날까지 누적 순투자원금
  final Decimal investedKrw;

  /// 마지막 거래 환율로 추정한 환율을 썼는지
  final bool fxEstimated;

  /// 평가하지 못한 자산 id 또는 통화 코드
  final List<String> missing;
}

// ───────────────────────── TWR ─────────────────────────

class TwrSegment {
  const TwrSegment({required this.start, required this.end, required this.returnRate, required this.days, required this.fxEstimated});

  /// 기준일(이날 평가액이 출발점)
  final DateTime start;
  final DateTime end;
  final double returnRate;
  final int days;
  final bool fxEstimated;
}

class TwrResult {
  const TwrResult({required this.segments, required this.complete, this.firstValuation});

  /// 평가가 이어진 구간들(끊긴 곳에서 나뉜다)
  final List<TwrSegment> segments;

  /// 첫 평가일부터 기준일까지 끊김 없이 계산됐는지
  final bool complete;
  final DateTime? firstValuation;

  /// 전체 기간 TWR(끊김이 없을 때만)
  double? get cumulative => complete && segments.length == 1 ? segments.first.returnRate : null;
  TwrSegment? get latest => segments.isEmpty ? null : segments.last;
}

// ───────────────────────── 월별 ─────────────────────────

class MonthlyPerf {
  MonthlyPerf({required this.year, required this.month});
  final int year;
  final int month;
  Decimal? startValueKrw;
  Decimal? endValueKrw;
  Decimal netFlowKrw = Decimal.zero;
  Decimal incomeKrw = Decimal.zero;
  Decimal investedEndKrw = Decimal.zero;
  Decimal investedChangeKrw = Decimal.zero;

  /// 그 달 TWR(그 달의 모든 날이 평가됐을 때만)
  double? twr;
  bool fxEstimated = false;

  /// 금액 손익 = 월말 평가액 − 월초 평가액 − 순입금
  Decimal? get moneyPnlKrw =>
      (startValueKrw == null || endValueKrw == null) ? null : endValueKrw! - startValueKrw! - netFlowKrw;
}

// ───────────────────────── 외화 손익 ─────────────────────────

enum FxRateStatus {
  /// 기준 환율(기한 안)
  current,

  /// 마지막 거래 환율로 추정
  estimated,

  /// 기준 환율이 기한보다 오래됨 → 분해하지 않음
  stale,

  /// 환율 없음
  missing,
}

class AssetFx {
  AssetFx(this.asset);
  final Asset asset;
  Decimal quantity = Decimal.zero;
  Decimal costLocal = Decimal.zero;
  Decimal costKrw = Decimal.zero;
  Decimal? valueLocal;
  Decimal? valueKrw;

  /// 평균 매입 환율 X₀ = 원화 원가 ÷ 현지 원가
  Decimal? avgFx;

  /// 가격 효과 = q·(P₁−P₀)·X₀
  Decimal? priceEffectKrw;

  /// 환율 효과 = q·P₁·(X₁−X₀)
  Decimal? fxEffectKrw;
  DateTime? priceDate;
  bool priceStale = false;

  Decimal? get unrealizedKrw => valueKrw == null ? null : valueKrw! - costKrw;
}

class CurrencyFx {
  CurrencyFx(this.currency);
  final String currency;
  FxRateStatus status = FxRateStatus.missing;

  /// 평가 시점 환율 X₁(1 통화 = ? 원)과 기준일
  Decimal? rate;
  DateTime? rateDate;
  final List<AssetFx> assets = [];

  /// 외화 현금 잔액과 원화 원가(환전·입금 시점 환율 기준)
  Decimal cashLocal = Decimal.zero;
  Decimal cashCostKrw = Decimal.zero;
  Decimal? cashFxEffectKrw;
  Decimal realizedKrw = Decimal.zero;
  Decimal incomeKrw = Decimal.zero;

  /// 별도 수수료·세금(거래와 따로 기록한 것)
  Decimal standaloneFeesKrw = Decimal.zero;

  /// 매매에 붙은 수수료·세금(원가·실현손익에 이미 반영, 참고용)
  Decimal tradeFeesKrw = Decimal.zero;

  bool get decomposable => status == FxRateStatus.current || status == FxRateStatus.estimated;
  Decimal? get priceEffectKrw => _sumOrNull(assets.where((a) => a.quantity > Decimal.zero).map((a) => a.priceEffectKrw));
  Decimal? get fxEffectKrw => _sumOrNull(assets.where((a) => a.quantity > Decimal.zero).map((a) => a.fxEffectKrw));
  Decimal? get unrealizedKrw => _sumOrNull(assets.where((a) => a.quantity > Decimal.zero).map((a) => a.unrealizedKrw));
  Decimal? get valueLocal => _sumOrNull(assets.where((a) => a.quantity > Decimal.zero).map((a) => a.valueLocal));
  Decimal get costLocal => assets.fold(Decimal.zero, (s, a) => s + a.costLocal);

  /// 원화 기준 총손익 = 미실현(가격+환율) + 실현 + 배당·이자 + 외화 현금 환율 효과 − 별도 수수료·세금
  Decimal? get totalKrw {
    final u = unrealizedKrw;
    final c = cashLocal > Decimal.zero ? cashFxEffectKrw : Decimal.zero;
    if (u == null || c == null) return null;
    return u + realizedKrw + incomeKrw + c - standaloneFeesKrw;
  }
}

// ───────────────────────── 보고서 ─────────────────────────

class DataFreshness {
  const DataFreshness({required this.key, this.date, required this.stale, required this.missing, this.estimated = false});

  /// 자산 id 또는 통화 코드
  final String key;
  final DateTime? date;
  final bool stale;
  final bool missing;
  final bool estimated;
}

class PerformanceReport {
  PerformanceReport({
    required this.asOf,
    required this.daily,
    required this.twr,
    required this.xirr,
    required this.monthly,
    required this.fx,
    required this.priceFreshness,
    required this.fxFreshness,
  });

  final DateTime asOf;
  final List<DailyValue> daily;
  final TwrResult twr;
  final XirrResult xirr;
  final List<MonthlyPerf> monthly;
  final List<CurrencyFx> fx;
  final List<DataFreshness> priceFreshness;
  final List<DataFreshness> fxFreshness;

  DateTime? get start => daily.isEmpty ? null : daily.first.date;

  /// 평가하지 못한 날의 연속 구간(시작, 끝, 사유)
  List<(DateTime, DateTime, DayStatus)> get gaps {
    final out = <(DateTime, DateTime, DayStatus)>[];
    for (final d in daily) {
      if (d.status == DayStatus.ok || d.status == DayStatus.empty) continue;
      if (out.isNotEmpty && out.last.$3 == d.status && out.last.$2.add(const Duration(days: 1)) == d.date) {
        out[out.length - 1] = (out.last.$1, d.date, d.status);
      } else {
        out.add((d.date, d.date, d.status));
      }
    }
    return out;
  }
}

DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// 성과 분석. [priceHistory]·[fxHistory] 는 날짜별 이력(없는 날을 만들지 않는다). [asOf] 는 평가 기준일.
PerformanceReport computePerformance({
  required List<Account> accounts,
  required List<Asset> assets,
  required List<Txn> txns,
  List<PriceQuote> priceHistory = const [],
  List<FxQuote> fxHistory = const [],
  required DateTime asOf,
  PerfOptions options = const PerfOptions(),
}) {
  final end = _day(asOf);
  final assetById = {for (final a in assets) a.id!: a};
  final ordered = [...txns.where((t) => !_day(t.tradeDate).isAfter(end))]..sort((a, b) {
      final d = a.tradeDate.compareTo(b.tradeDate);
      if (d != 0) return d;
      final c = (a.createdAt ?? a.tradeDate).compareTo(b.createdAt ?? b.tradeDate);
      return c != 0 ? c : (a.id ?? '').compareTo(b.id ?? '');
    });

  // 이력: 자산·통화별 날짜 오름차순
  final prices = <String, List<PriceQuote>>{};
  for (final p in priceHistory) {
    prices.putIfAbsent(p.assetId, () => []).add(p);
  }
  for (final l in prices.values) {
    l.sort((a, b) => a.date.compareTo(b.date));
  }
  final fxs = <String, List<FxQuote>>{};
  for (final q in fxHistory) {
    fxs.putIfAbsent(q.currency, () => []).add(q);
  }
  for (final l in fxs.values) {
    l.sort((a, b) => a.date.compareTo(b.date));
  }

  T? latestOnOrBefore<T>(List<T>? list, DateTime d, DateTime Function(T) dateOf) {
    if (list == null || list.isEmpty) return null;
    var lo = 0, hi = list.length - 1, best = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (!dateOf(list[mid]).isAfter(d)) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best < 0 ? null : list[best];
  }

  int staleDaysFor(Asset a) => staleDaysForAsset(a, options);

  // ───── 일별 재생 ─────
  final daily = <DailyValue>[];
  final qty = <String, Decimal>{};
  final cash = <String, Decimal>{};
  final lastTxnFx = <String, (DateTime, Decimal)>{};
  var invested = Decimal.zero;
  final xirrExternal = <CashFlow>[];
  final xirrTrade = <CashFlow>[];
  var externalMissingFx = false;
  var tradeMissingFx = false;
  var hasExternal = false;

  (Decimal?, bool) fxAt(String currency, DateTime d) {
    if (currency == 'KRW') return (Decimal.one, false);
    final q = latestOnOrBefore(fxs[currency], d, (x) => x.date);
    if (q != null && d.difference(q.date).inDays <= options.staleFxDays) return (q.rateToKrw, false);
    final t = lastTxnFx[currency];
    if (t != null && !t.$1.isAfter(d)) return (t.$2, true);
    return (null, false);
  }

  void remember(String c, DateTime d, Decimal r) {
    if (c == 'KRW' || r <= Decimal.zero) return;
    final prev = lastTxnFx[c];
    if (prev == null || !d.isBefore(prev.$1)) lastTxnFx[c] = (d, r);
  }

  void addCash(String c, Decimal v) => cash[c] = (cash[c] ?? Decimal.zero) + v;

  var ti = 0;
  final start = ordered.isEmpty ? null : _day(ordered.first.tradeDate);
  if (start != null) {
    for (var d = start; !d.isAfter(end); d = d.add(const Duration(days: 1))) {
      var flow = Decimal.zero;
      var flowKnown = true;
      var income = Decimal.zero;
      while (ti < ordered.length && !_day(ordered[ti].tradeDate).isAfter(d)) {
        final t = ordered[ti++];
        if (t.fxRate != null) remember(t.currency, d, t.fxRate!);
        final Decimal? rate = t.currency == 'KRW' ? Decimal.one : (t.fxRate ?? fxAt(t.currency, d).$1);
        Decimal? krw(Decimal v) => rate == null ? null : v * rate;
        final q = t.quantity ?? Decimal.zero;
        final p = t.price ?? Decimal.zero;
        final gross = t.grossAmount ?? Decimal.zero;
        final costs = t.fee + t.tax;
        void ext(Decimal local, {required bool positive}) {
          hasExternal = true;
          final k = krw(local);
          if (k == null) {
            flowKnown = false;
            externalMissingFx = true;
            return;
          }
          flow += positive ? k : -k;
          invested += positive ? k : -k;
          xirrExternal.add(CashFlow(d, decimalToDouble(positive ? -k : k)));
        }

        void trade(Decimal local, {required bool investorPays}) {
          final k = krw(local);
          if (k == null) {
            tradeMissingFx = true;
            return;
          }
          xirrTrade.add(CashFlow(d, decimalToDouble(investorPays ? -k : k)));
        }

        switch (t.type) {
          case TxnType.deposit:
            addCash(t.currency, gross - costs);
            ext(gross, positive: true);
          case TxnType.withdraw:
            addCash(t.currency, -(gross + costs));
            ext(gross, positive: false);
          case TxnType.openingBalance:
            if (t.assetId == null) break;
            qty[t.assetId!] = (qty[t.assetId!] ?? Decimal.zero) + q;
            ext(q * p + costs, positive: true);
            trade(q * p + costs, investorPays: true);
          case TxnType.buy:
            if (t.assetId == null) break;
            qty[t.assetId!] = (qty[t.assetId!] ?? Decimal.zero) + q;
            addCash(t.currency, -(q * p + costs));
            trade(q * p + costs, investorPays: true);
          case TxnType.sell:
            if (t.assetId == null) break;
            final held = qty[t.assetId!] ?? Decimal.zero;
            qty[t.assetId!] = q > held ? Decimal.zero : held - q;
            addCash(t.currency, q * p - costs);
            trade(q * p - costs, investorPays: false);
          case TxnType.dividend || TxnType.interest:
            addCash(t.currency, gross - costs);
            final k = krw(gross - costs);
            if (k != null) income += k;
            trade(gross - costs, investorPays: false);
          case TxnType.fee || TxnType.tax:
            addCash(t.currency, -gross);
            trade(gross, investorPays: true);
          case TxnType.fxExchange:
            addCash(t.currency, -(gross + costs));
            if (t.counterCurrency != null && t.counterAmount != null) {
              addCash(t.counterCurrency!, t.counterAmount!);
              if (t.currency == 'KRW' && t.counterAmount! > Decimal.zero) {
                remember(t.counterCurrency!, d, _div(gross, t.counterAmount!));
              } else if (t.counterCurrency == 'KRW' && gross > Decimal.zero) {
                remember(t.currency, d, _div(t.counterAmount!, gross));
              }
            }
          case TxnType.transferIn:
            if (t.assetId == null) break;
            qty[t.assetId!] = (qty[t.assetId!] ?? Decimal.zero) + q;
          case TxnType.transferOut:
            if (t.assetId == null) break;
            final held = qty[t.assetId!] ?? Decimal.zero;
            qty[t.assetId!] = q > held ? Decimal.zero : held - q;
          case TxnType.split:
            if (t.assetId == null || t.splitRatio == null) break;
            qty[t.assetId!] = (qty[t.assetId!] ?? Decimal.zero) * t.splitRatio!;
          case TxnType.productOpen || TxnType.productMature:
            break;
        }
      }

      // 평가
      var securities = Decimal.zero;
      var cashKrw = Decimal.zero;
      var estimated = false;
      final missingPrice = <String>[];
      final missingFx = <String>[];
      var holdsAnything = false;
      for (final e in qty.entries) {
        if (e.value <= Decimal.zero) continue;
        final a = assetById[e.key];
        if (a == null) continue;
        holdsAnything = true;
        Decimal? price;
        if (a.assetClass == AssetClass.cashEquivalent) {
          price = Decimal.one;
        } else {
          final pq = latestOnOrBefore(prices[a.id], d, (x) => x.date);
          if (pq != null && pq.currency == a.currency && d.difference(pq.date).inDays <= staleDaysFor(a)) price = pq.price;
        }
        if (price == null) {
          missingPrice.add(a.id!);
          continue;
        }
        final (rate, est) = fxAt(a.currency, d);
        if (rate == null) {
          missingFx.add(a.currency);
          continue;
        }
        estimated |= est;
        securities += e.value * price * rate;
      }
      for (final c in cash.entries) {
        if (c.value == Decimal.zero) continue;
        holdsAnything = true;
        final (rate, est) = fxAt(c.key, d);
        if (rate == null) {
          missingFx.add(c.key);
          continue;
        }
        estimated |= est;
        cashKrw += c.value * rate;
      }
      final status = missingPrice.isNotEmpty
          ? DayStatus.unknownPrice
          : (missingFx.isNotEmpty || !flowKnown)
              ? DayStatus.unknownFx
              : (!holdsAnything ? DayStatus.empty : DayStatus.ok);
      final ok = status == DayStatus.ok;
      daily.add(DailyValue(
        date: d,
        status: status,
        valueKrw: ok ? securities + cashKrw : null,
        securitiesKrw: ok ? securities : null,
        cashKrw: ok ? cashKrw : null,
        flowKrw: flow,
        flowKnown: flowKnown,
        incomeKrw: income,
        investedKrw: invested,
        fxEstimated: ok && estimated,
        missing: [...missingPrice, ...{...missingFx}],
      ));
    }
  }

  // ───── TWR ─────
  final segments = <TwrSegment>[];
  DateTime? segStart;
  DateTime? segEnd;
  double segFactor = 1;
  var segDays = 0;
  var segEst = false;
  Decimal? prevValue;
  DateTime? firstValuation;
  var broken = false;
  void closeSegment() {
    if (segStart != null && segDays > 0) {
      segments.add(TwrSegment(start: segStart!, end: segEnd!, returnRate: segFactor - 1, days: segDays, fxEstimated: segEst));
    }
    segStart = null;
    segFactor = 1;
    segDays = 0;
    segEst = false;
    prevValue = null;
  }

  for (final dv in daily) {
    if (dv.status != DayStatus.ok) {
      if (firstValuation != null && dv.status != DayStatus.empty) broken = true;
      closeSegment();
      continue;
    }
    final v = dv.valueKrw!;
    firstValuation ??= dv.date;
    if (prevValue == null || prevValue! <= Decimal.zero) {
      // 출발점: 이날 평가액(유입 포함)을 기준으로 다음 날부터 수익률을 잇는다(05 §6.1·§7)
      closeSegment();
      segStart = dv.date;
      segEnd = dv.date;
      prevValue = v;
      continue;
    }
    final r = decimalToDouble(v - dv.flowKrw) / decimalToDouble(prevValue!) - 1;
    segFactor *= 1 + r;
    segDays++;
    segEnd = dv.date;
    segEst |= dv.fxEstimated;
    prevValue = v;
  }
  closeSegment();
  final lastDay = daily.isEmpty ? null : daily.last;
  final twr = TwrResult(
    segments: segments,
    complete: !broken && segments.length == 1 && lastDay?.status == DayStatus.ok && segments.first.end == end,
    firstValuation: firstValuation,
  );

  // ───── XIRR ─────
  XirrResult xirr;
  if (hasExternal) {
    if (externalMissingFx) {
      xirr = const XirrResult(XirrStatus.missingFx);
    } else if (lastDay == null || lastDay.status != DayStatus.ok) {
      xirr = const XirrResult(XirrStatus.incompleteValuation);
    } else {
      xirr = solveXirr([...xirrExternal, CashFlow(end, decimalToDouble(lastDay.valueKrw!))]);
    }
  } else {
    if (tradeMissingFx) {
      xirr = const XirrResult(XirrStatus.missingFx, mode: XirrMode.tradeBased);
    } else if (lastDay == null || (lastDay.status != DayStatus.ok && lastDay.status != DayStatus.empty)) {
      xirr = const XirrResult(XirrStatus.incompleteValuation, mode: XirrMode.tradeBased);
    } else {
      xirr = solveXirr([...xirrTrade, CashFlow(end, decimalToDouble(lastDay.securitiesKrw ?? Decimal.zero))], mode: XirrMode.tradeBased);
    }
  }

  // ───── 월별 ─────
  final monthly = <MonthlyPerf>[];
  final dailyReturn = <DateTime, double>{};
  {
    Decimal? prev;
    for (final dv in daily) {
      if (dv.status == DayStatus.ok && prev != null && prev > Decimal.zero) {
        dailyReturn[dv.date] = decimalToDouble(dv.valueKrw! - dv.flowKrw) / decimalToDouble(prev) - 1;
      }
      prev = dv.status == DayStatus.ok ? dv.valueKrw : null;
    }
  }
  Decimal investedBefore = Decimal.zero;
  DailyValue? lastOfPrevMonth;
  for (var i = 0; i < daily.length;) {
    final y = daily[i].date.year, m = daily[i].date.month;
    final mp = MonthlyPerf(year: y, month: m);
    final monthDays = <DailyValue>[];
    while (i < daily.length && daily[i].date.year == y && daily[i].date.month == m) {
      monthDays.add(daily[i++]);
    }
    for (final dv in monthDays) {
      mp.netFlowKrw += dv.flowKrw;
      mp.incomeKrw += dv.incomeKrw;
    }
    final last = monthDays.last;
    mp.endValueKrw = last.status == DayStatus.ok ? last.valueKrw : null;
    if (lastOfPrevMonth == null) {
      mp.startValueKrw = Decimal.zero; // 첫 달: 시작 전 0(첫 유입이 순입금에 포함)
    } else {
      mp.startValueKrw = lastOfPrevMonth.status == DayStatus.ok
          ? lastOfPrevMonth.valueKrw
          : (lastOfPrevMonth.status == DayStatus.empty ? Decimal.zero : null);
    }
    mp.investedEndKrw = last.investedKrw;
    mp.investedChangeKrw = last.investedKrw - investedBefore;
    // 그 달 TWR: 이어진 일별 수익률만으로(첫 평가일은 출발점이라 제외). 하루라도 미확인이면 계산하지 않는다.
    final chain = monthDays.where((dv) => dv.date != firstValuation && dv.status != DayStatus.empty).toList();
    if (chain.isNotEmpty && chain.every((dv) => dailyReturn.containsKey(dv.date))) {
      mp.twr = chain.fold<double>(1, (f, dv) => f * (1 + dailyReturn[dv.date]!)) - 1;
      mp.fxEstimated = chain.any((dv) => dv.fxEstimated);
    }
    monthly.add(mp);
    investedBefore = last.investedKrw;
    lastOfPrevMonth = last;
  }

  // ───── 외화 손익(평가 시점) ─────
  final latestPrices = [for (final l in prices.values) l.last];
  final latestFx = [for (final l in fxs.values) if (!l.last.date.isAfter(end)) l.last];
  final report = computePortfolio(accounts: accounts, assets: assets, txns: ordered, prices: latestPrices, fx: latestFx);
  final byCurrency = <String, CurrencyFx>{};
  CurrencyFx cur(String c) => byCurrency.putIfAbsent(c, () => CurrencyFx(c));
  for (final h in report.holdings.where((h) => h.asset.currency != 'KRW')) {
    final c = cur(h.asset.currency);
    final a = AssetFx(h.asset)
      ..quantity = h.quantity
      ..costLocal = h.costLocal
      ..costKrw = h.costKrw
      ..valueLocal = h.valueLocal
      ..valueKrw = h.valueKrw
      ..priceDate = h.priceDate
      ..priceStale = h.priceDate != null && end.difference(h.priceDate!).inDays > staleDaysFor(h.asset);
    if (h.costLocal > Decimal.zero) a.avgFx = _div(h.costKrw, h.costLocal);
    c.assets.add(a);
    c.realizedKrw += h.realizedKrw;
    c.incomeKrw += h.incomeKrw;
  }
  // 외화 현금 원가(이동평균): 들어온 외화는 그때 환율로, 나간 외화는 평균 원가만큼 뺀다
  final cashBal = <String, Decimal>{};
  final cashCost = <String, Decimal>{};
  void cashIn(String c, Decimal amount, Decimal? costKrw) {
    if (c == 'KRW' || amount <= Decimal.zero) return;
    cashBal[c] = (cashBal[c] ?? Decimal.zero) + amount;
    cashCost[c] = (cashCost[c] ?? Decimal.zero) + (costKrw ?? Decimal.zero);
  }

  Decimal cashOut(String c, Decimal amount) {
    if (c == 'KRW' || amount <= Decimal.zero) return Decimal.zero;
    final bal = cashBal[c] ?? Decimal.zero;
    final cost = cashCost[c] ?? Decimal.zero;
    final out = bal > Decimal.zero ? cost * _div(amount > bal ? bal : amount, bal) : Decimal.zero;
    cashBal[c] = bal - amount;
    cashCost[c] = cost - out;
    return out;
  }

  for (final t in ordered) {
    final rate = t.currency == 'KRW' ? Decimal.one : t.fxRate;
    final q = t.quantity ?? Decimal.zero;
    final p = t.price ?? Decimal.zero;
    final gross = t.grossAmount ?? Decimal.zero;
    final costs = t.fee + t.tax;
    if (t.currency != 'KRW') {
      final c = cur(t.currency);
      if (rate != null) {
        if (t.type == TxnType.fee || t.type == TxnType.tax) c.standaloneFeesKrw += gross * rate;
        if (costs > Decimal.zero) c.tradeFeesKrw += costs * rate;
      }
    }
    switch (t.type) {
      case TxnType.deposit:
        cashIn(t.currency, gross - costs, rate == null ? null : (gross - costs) * rate);
      case TxnType.sell:
        cashIn(t.currency, q * p - costs, rate == null ? null : (q * p - costs) * rate);
      case TxnType.dividend || TxnType.interest:
        cashIn(t.currency, gross - costs, rate == null ? null : (gross - costs) * rate);
      case TxnType.withdraw:
        cashOut(t.currency, gross + costs);
      case TxnType.buy:
        cashOut(t.currency, q * p + costs);
      case TxnType.fee || TxnType.tax:
        cashOut(t.currency, gross);
      case TxnType.fxExchange:
        if (t.counterCurrency == null || t.counterAmount == null) break;
        final paidKrw = t.currency == 'KRW' ? gross + costs : cashOut(t.currency, gross + costs);
        cashIn(t.counterCurrency!, t.counterAmount!, paidKrw);
      default:
        break;
    }
  }
  for (final c in byCurrency.values) {
    c.cashLocal = cashBal[c.currency] ?? Decimal.zero;
    c.cashCostKrw = cashCost[c.currency] ?? Decimal.zero;
    final q = latestOnOrBefore(fxs[c.currency], end, (x) => x.date);
    final t = lastTxnFx[c.currency];
    if (q != null && end.difference(q.date).inDays <= options.staleFxDays) {
      c.status = FxRateStatus.current;
      c.rate = q.rateToKrw;
      c.rateDate = q.date;
    } else if (t != null) {
      // 일별 평가(fxAt)와 같은 순서: 기한 안 기준 환율 → 마지막 거래 환율(추정) → 미확인
      c.status = FxRateStatus.estimated;
      c.rate = t.$2;
      c.rateDate = t.$1;
    } else if (q != null) {
      c.status = FxRateStatus.stale;
      c.rate = q.rateToKrw;
      c.rateDate = q.date;
    }
    if (!c.decomposable) {
      for (final a in c.assets) {
        a.valueKrw = null; // 오래되거나 없는 환율로 만든 원화 평가액은 쓰지 않는다
      }
      continue;
    }
    final x1 = c.rate!;
    for (final a in c.assets.where((a) => a.quantity > Decimal.zero)) {
      if (a.valueLocal == null || a.avgFx == null) continue;
      a.valueKrw = a.valueLocal! * x1;
      a.priceEffectKrw = (a.valueLocal! - a.costLocal) * a.avgFx!;
      a.fxEffectKrw = a.valueLocal! * (x1 - a.avgFx!);
    }
    if (c.cashLocal > Decimal.zero) c.cashFxEffectKrw = c.cashLocal * x1 - c.cashCostKrw;
  }

  // ───── 데이터 기준일 ─────
  final heldAssets = report.holdings.where((h) => h.quantity > Decimal.zero).map((h) => h.asset);
  final priceFreshness = [
    for (final a in heldAssets.where((a) => a.assetClass != AssetClass.cashEquivalent))
      () {
        final q = latestOnOrBefore(prices[a.id], end, (x) => x.date);
        return DataFreshness(
          key: a.id!,
          date: q?.date,
          missing: q == null,
          stale: q != null && end.difference(q.date).inDays > staleDaysFor(a),
        );
      }(),
  ];
  final currencies = {
    ...heldAssets.map((a) => a.currency),
    ...report.cashByCurrency.keys,
  }.where((c) => c != 'KRW');
  final fxFreshness = [
    for (final c in currencies)
      () {
        final q = latestOnOrBefore(fxs[c], end, (x) => x.date);
        final t = lastTxnFx[c];
        return DataFreshness(
          key: c,
          date: q?.date ?? t?.$1,
          missing: q == null && t == null,
          stale: q != null && end.difference(q.date).inDays > options.staleFxDays,
          estimated: q == null && t != null,
        );
      }(),
  ];

  return PerformanceReport(
    asOf: end,
    daily: daily,
    twr: twr,
    xirr: xirr,
    monthly: monthly,
    fx: byCurrency.values.where((c) => c.assets.isNotEmpty || c.cashLocal != Decimal.zero).toList(),
    priceFreshness: priceFreshness,
    fxFreshness: fxFreshness,
  );
}

/// Decimal → double. decimal 3.2.7 의 `Decimal.toDouble()` 은 웹(JS)에서 큰 내부값(numeric(38,18) 끼리 곱한 값 등)을
/// `'1.2e+21e-36'` 같은 문자열로 만들어 FormatException 을 낸다(VM 에서는 재현되지 않음). 정확한 십진 문자열로 바꾼다.
double decimalToDouble(Decimal v) => double.parse(v.toString());

Decimal _div(Decimal a, Decimal b) => (a / b).toDecimal(scaleOnInfinitePrecision: 12);
Decimal? _sumOrNull(Iterable<Decimal?> xs) {
  final l = xs.toList();
  if (l.isEmpty) return Decimal.zero;
  if (l.any((x) => x == null)) return null;
  return l.fold<Decimal>(Decimal.zero, (s, x) => s + x!);
}
