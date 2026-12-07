/// 투자 분석(현재 시점 스냅숏)과 다음 달 제안의 근거 정리.
///
/// 새 계산 기준을 만들지 않는다. 값은 모두 기존 엔진 결과에서 온다.
/// · 평가·원가·손익·누적 수익률: computePortfolio(PortfolioReport) — 대시보드와 같은 값
/// · 자산군 분류: AllocGroup(배분 엔진·목표 비중과 같은 7개 자산군)
/// · 다음 달 제안: computeAllocation(AllocationResult) — 월간 투자 계획과 같은 값
///
/// 원칙
/// 1. 평가액을 모르는 보유분(시세 없음·환율 없음)은 합계·비중에 넣지 않고 "평가 제외"로 따로 센다.
/// 2. 비중의 분모는 확인된 총액(확인된 평가액 + 현금)이다. 그래서 자산군 비중의 합은 100%이고,
///    빠진 자산은 [PortfolioAnalysis.excluded] 로 함께 보여 준다.
/// 3. 제안 금액은 엔진의 매수 금액·현금 유보를 그대로 쓴다(Σ매수 + 현금 유보 = 월 예산). 감축은 검토 금액일 뿐 매도 지시가 아니다.
library;

import 'package:decimal/decimal.dart';

import 'allocation.dart';
import 'models.dart';
import 'performance.dart';
import 'portfolio.dart';
import 'price_asof.dart';

/// 보유 자산의 평가 상태
enum ValueStatus {
  /// 확인된 시세로 평가
  priced('시세 평가'),

  /// 예금·현금성: 원금 기준
  principal('원금 기준'),

  /// 시세가 없어 평가 제외
  missingPrice('시세 미확인'),

  /// 시세는 있지만 환율이 없어 원화 평가 제외
  missingFx('환율 미확인');

  const ValueStatus(this.label);
  final String label;
  bool get known => this == priced || this == principal;
}

/// 자산별 성과 한 줄(계좌 합산)
class HoldingRow {
  const HoldingRow({
    required this.asset,
    required this.group,
    required this.quantity,
    required this.avgPriceLocal,
    required this.costKrw,
    required this.status,
    this.valueKrw,
    this.pnlKrw,
    this.returnRatio,
    this.weight,
    this.priceDate,
    this.priceStale = false,
    this.fxEstimated = false,
    this.accountIds = const [],
  });
  final Asset asset;

  /// 이 자산을 보유한 계좌(보유 수량이 있는 계좌만)
  final List<String> accountIds;
  final AllocGroup group;
  final Decimal quantity;

  /// 평균 매입 단가(자산 통화, 이동평균·수수료 포함)
  final Decimal? avgPriceLocal;

  /// 보유분 원화 원가
  final Decimal costKrw;
  final ValueStatus status;
  final Decimal? valueKrw;
  final Decimal? pnlKrw;

  /// 평가 손익 ÷ 보유 원가. 원가를 모르면 null
  final Decimal? returnRatio;

  /// 확인된 총액 대비 비중. 평가 제외면 null
  final Decimal? weight;
  final DateTime? priceDate;
  final bool priceStale;
  final bool fxEstimated;
}

/// 계좌별 자산 구성(computePortfolio 의 계좌 요약을 그대로 쓴다)
class AccountRow {
  const AccountRow({
    required this.account,
    required this.cashKrw,
    required this.positionsValueKrw,
    required this.unknownCount,
    required this.holdingCount,
    this.totalKrw,
    this.weight,
  });
  final Account account;

  /// 계좌 현금(원화 환산). 외화 현금의 환율이 없으면 null
  final Decimal? cashKrw;

  /// 평가가 확인된 보유분 합(예금·현금성 포함)
  final Decimal positionsValueKrw;

  /// 평가 미확인 보유분 수
  final int unknownCount;

  /// 보유 중인 자산 수
  final int holdingCount;

  /// 현금 + 확인된 평가액(현금을 환산하지 못하면 null)
  final Decimal? totalKrw;

  /// 확인된 총액 대비 비중
  final Decimal? weight;
}

/// 자산군 한 줄
class GroupRow {
  GroupRow(this.group);
  final AllocGroup group;
  Decimal valueKrw = Decimal.zero;
  Decimal weight = Decimal.zero;

  /// 저장된 목표 비중(없으면 null = 목표 미설정)
  Decimal? targetWeight;

  /// 평가 제외 보유 자산 수와 그 원가(참고)
  int excludedCount = 0;
  Decimal excludedCostKrw = Decimal.zero;

  /// 현재 비중 − 목표 비중(목표가 없으면 null)
  Decimal? get gap => targetWeight == null ? null : weight - targetWeight!;
}

/// 통화별 환율 기준일
class FxAsOf {
  const FxAsOf({required this.currency, this.date, this.stale = false, this.estimated = false});
  final String currency;

  /// 평가에 쓴 기준 환율 날짜(없으면 null)
  final DateTime? date;
  final bool stale;

  /// 기준 환율이 없어 마지막 거래 환율로 추정
  final bool estimated;
  bool get missing => date == null && !estimated;
}

class PortfolioAnalysis {
  PortfolioAnalysis({
    required this.report,
    required this.holdings,
    required this.groups,
    required this.priceAsOf,
    required this.fx,
    this.accounts = const [],
  });
  final PortfolioReport report;

  /// 계좌별 구성(등록 순서)
  final List<AccountRow> accounts;

  /// 보유 중인 자산(평가액 큰 순, 평가 제외는 뒤)
  final List<HoldingRow> holdings;

  /// 자산군 7개(순서 고정)
  final List<GroupRow> groups;
  final PriceAsOf priceAsOf;
  final List<FxAsOf> fx;

  bool get hasData => report.hasData;
  List<HoldingRow> get excluded => holdings.where((h) => !h.status.known).toList();

  /// 확인된 총액(확인된 평가액 + 계좌 현금) = 대시보드 "총 금융자산"
  Decimal get knownTotalKrw => report.totalAssetsKrw;

  /// 현금 보유액 = 계좌 현금(예수금) + 예금·현금성 원금
  Decimal get cashTotalKrw => groups.firstWhere((g) => g.group == AllocGroup.cash).valueKrw;
  Decimal get depositKrw => cashTotalKrw - report.cashKrw;
  bool get hasTargets => groups.any((g) => g.targetWeight != null);
}

Decimal _div(Decimal a, Decimal b) => (a / b).toDecimal(scaleOnInfinitePrecision: 12);

/// [report] 는 computePortfolio 결과, [fx] 는 평가에 넣은 기준 환율(최근값), [targets] 는 저장된 목표 비중(없으면 null).
PortfolioAnalysis analyzePortfolio({
  required PortfolioReport report,
  required List<FxQuote> fx,
  required DateTime today,
  AllocTargets? targets,
  PerfOptions options = const PerfOptions(),
}) {
  final end = DateTime.utc(today.year, today.month, today.day);
  final total = report.totalAssetsKrw;
  final groups = {for (final g in AllocGroup.values) g: GroupRow(g)..targetWeight = targets?.weight(g)};
  groups[AllocGroup.cash]!.valueKrw += report.cashKrw;

  final rows = <HoldingRow>[];
  for (final h in report.holdings) {
    final open = h.open;
    if (open.isEmpty) continue;
    final group = AllocGroup.of(h.asset.assetClass);
    final cost = open.fold(Decimal.zero, (s, p) => s + p.costKrw);
    final value = h.valueKrw;
    final ValueStatus status;
    if (value != null) {
      status = h.basis == ValueBasis.principal ? ValueStatus.principal : ValueStatus.priced;
    } else {
      status = h.basis == ValueBasis.unknown ? ValueStatus.missingPrice : ValueStatus.missingFx;
    }
    final pnl = value == null ? null : value - cost;
    final d = h.basis == ValueBasis.marketPrice ? h.priceDate : null;
    final stale = d != null && end.difference(DateTime.utc(d.year, d.month, d.day)).inDays > staleDaysForAsset(h.asset, options);
    rows.add(HoldingRow(
      asset: h.asset,
      group: group,
      quantity: h.quantity,
      avgPriceLocal: h.avgPriceLocal,
      costKrw: cost,
      status: status,
      valueKrw: value,
      pnlKrw: pnl,
      returnRatio: pnl == null || cost <= Decimal.zero ? null : _div(pnl, cost),
      weight: value == null || total <= Decimal.zero ? null : _div(value, total),
      priceDate: d,
      priceStale: stale,
      fxEstimated: h.fxEstimated,
      accountIds: [for (final p in open) p.accountId],
    ));
    final g = groups[group]!;
    if (value != null) {
      g.valueKrw += value;
    } else {
      g.excludedCount++;
      g.excludedCostKrw += cost;
    }
  }
  rows.sort((a, b) {
    if (a.valueKrw == null || b.valueKrw == null) return a.valueKrw == null ? (b.valueKrw == null ? 0 : 1) : -1;
    return b.valueKrw!.compareTo(a.valueKrw!);
  });
  if (total > Decimal.zero) {
    for (final g in groups.values) {
      g.weight = _div(g.valueKrw, total);
    }
  }

  // 환율 기준일: 보유 외화 자산·외화 현금의 통화
  final currencies = <String>{
    for (final r in rows)
      if (r.asset.currency != 'KRW') r.asset.currency,
    for (final e in report.cashByCurrency.entries)
      if (e.key != 'KRW' && e.value != Decimal.zero) e.key,
  };
  final estimated = {for (final i in report.issues) if (i.kind == IssueKind.fxEstimated && i.txnId == null) i.currency};
  final fxRows = <FxAsOf>[];
  for (final c in currencies.toList()..sort()) {
    final quotes = fx.where((q) => q.currency == c).toList()..sort((a, b) => b.date.compareTo(a.date));
    final q = quotes.firstOrNull;
    fxRows.add(FxAsOf(
      currency: c,
      date: q?.date,
      stale: q != null && end.difference(DateTime.utc(q.date.year, q.date.month, q.date.day)).inDays > options.staleFxDays,
      estimated: q == null && estimated.contains(c),
    ));
  }

  final accountRows = [
    for (final s in report.accounts)
      AccountRow(
        account: s.account,
        cashKrw: s.cashKrw,
        positionsValueKrw: s.positionsValueKrw,
        unknownCount: s.unknownValues,
        holdingCount: s.positions.where((p) => p.isOpen).length,
        totalKrw: s.totalKrw,
        weight: s.totalKrw == null || total <= Decimal.zero ? null : _div(s.totalKrw!, total),
      ),
  ];
  return PortfolioAnalysis(
    accounts: accountRows,
    report: report,
    holdings: rows,
    groups: AllocGroup.values.map((g) => groups[g]!).toList(),
    priceAsOf: priceAsOf(report, today, options: options),
    fx: fxRows,
  );
}

// ───────────────────────── 다음 달 제안 ─────────────────────────

enum SuggestionKind {
  buy('매수·투자 확대'),
  reduce('투자 축소 검토'),
  maintain('유지'),
  cash('현금 비중 확보'),
  watch('관망'),
  holdOff('보류(데이터 확인 필요)');

  const SuggestionKind(this.label);
  final String label;
}

class Suggestion {
  const Suggestion({required this.kind, required this.title, required this.amountKrw, required this.reasons, this.assetId, this.group});
  final SuggestionKind kind;
  final String title;

  /// 매수 제안·현금 유보는 이번 달 예산에서 쓰는 돈. 감축은 검토 금액(예산과 무관, 자동 매도 아님). 유지·보류는 0
  final Decimal amountKrw;
  final List<String> reasons;
  final String? assetId;
  final AllocGroup? group;

  /// 월 예산에서 쓰는 돈인지(매수·현금 유보)
  bool get fromBudget => kind == SuggestionKind.buy || kind == SuggestionKind.cash;
}

class SuggestionSet {
  const SuggestionSet({required this.items, required this.budget, required this.context});
  final List<Suggestion> items;
  final Decimal budget;

  /// 제안 전체에 공통인 근거(예산·월급 비율, 현금 비중 등)
  final List<String> context;

  Decimal get buyTotal => items.where((i) => i.kind == SuggestionKind.buy).fold(Decimal.zero, (s, i) => s + i.amountKrw);
  Decimal get cashReserve => items.where((i) => i.kind == SuggestionKind.cash).fold(Decimal.zero, (s, i) => s + i.amountKrw);
  Decimal get reduceReviewTotal => items.where((i) => i.kind == SuggestionKind.reduce).fold(Decimal.zero, (s, i) => s + i.amountKrw);
}

String _p(Decimal r) => '${(r * Decimal.fromInt(100)).toStringAsFixed(1)}%';
String _w(Decimal v) {
  final n = v.round().toBigInt();
  final s = n.abs().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return '${n.isNegative ? '−' : ''}₩$b';
}

/// 배분 결과 → 제안과 근거. [r] 이 설정 오류(blocking)면 제안을 만들지 않는다(빈 목록).
/// [analysis] 가 있으면 자산별 평가 손익을 근거에 덧붙인다.
SuggestionSet buildSuggestions({
  required AllocationResult r,
  required RiskSettings risk,
  Decimal? salary,
  PortfolioAnalysis? analysis,
}) {
  final ctx = <String>[];
  final b = r.budget.floor();
  if (salary != null && salary > Decimal.zero) {
    ctx.add('월 투자 예산 ${_w(b)} = 월급 ${_w(salary)}의 ${_p(_div(b, salary))}. 제안 합계는 이 예산을 넘지 않아요.');
  } else {
    ctx.add('월 투자 예산 ${_w(b)}${salary == null ? '(월급 미설정)' : ''}. 제안 합계는 이 예산을 넘지 않아요.');
  }
  if (!r.ok) return SuggestionSet(items: const [], budget: b, context: ctx);

  final total = r.postTotal;
  ctx.add('투자 후 예상 총액 ${_w(total)} = 확인된 자산 ${_w(r.currentTotal)} + 예산 ${_w(b)}. 목표 비중은 이 총액 기준이에요.');
  if (r.unknownCount > 0) ctx.add('평가 제외 자산 ${r.unknownCount}개는 계산에 넣지 않았어요(시세·환율 미확인).');

  final rows = {for (final h in analysis?.holdings ?? const <HoldingRow>[]) h.asset.id: h};
  String? pnlNote(String? id) {
    final h = rows[id];
    if (h == null || h.pnlKrw == null) return null;
    return '평가 손익 ${h.pnlKrw! >= Decimal.zero ? '+' : ''}${_w(h.pnlKrw!)}${h.returnRatio == null ? '' : '(${h.returnRatio! >= Decimal.zero ? '+' : ''}${_p(h.returnRatio!)})'}';
  }

  /// 감축 검토 금액만큼 줄였을 때 실현될 손익(평가 손익률 × 금액, 참고). 손실이면 손실 확정을 분명히 알린다
  String? realizeNote(String? id, Decimal amount) {
    final h = rows[id];
    if (h == null || h.pnlKrw == null || h.valueKrw == null || h.valueKrw! <= Decimal.zero) return null;
    final est = (amount * h.pnlKrw! / h.valueKrw!).toDecimal(scaleOnInfinitePrecision: 6);
    final base = pnlNote(id)!;
    if (h.pnlKrw! < Decimal.zero) {
      return '$base — 지금 줄이면 약 ${_w(-est)}의 손실이 확정(실현)돼요. 손실 확정 여부를 신중히 판단하세요';
    }
    if (h.pnlKrw! > Decimal.zero) {
      return '$base — 줄이면 약 ${_w(est)}의 이익이 실현돼요(세금·수수료가 생길 수 있어요)';
    }
    return '$base — 줄여도 실현 손익은 거의 없어요';
  }

  final items = <Suggestion>[];
  for (final a in r.assets) {
    final g = r.groups[a.group]!;
    final groupLine = '${a.group.label} 자산군 현재 ${_p(g.currentWeight)} · 목표 ${_p(g.targetWeight)}${g.maxWeight == null ? '' : ' · 최대 ${_p(g.maxWeight!)}'}';
    final id = a.asset.id;
    if (a.input.unknown) {
      items.add(Suggestion(
        kind: SuggestionKind.holdOff,
        title: a.asset.name,
        amountKrw: Decimal.zero,
        assetId: id,
        group: a.group,
        reasons: [a.note ?? '가격·환율 미확인 — 계산에서 제외', '시세·환율이 확인되면 다시 계산해요'],
      ));
      continue;
    }
    if (a.buyKrw > Decimal.zero) {
      items.add(Suggestion(
        kind: SuggestionKind.buy,
        title: a.asset.name,
        amountKrw: a.buyKrw,
        assetId: id,
        group: a.group,
        reasons: [
          if (a.targetWeight != null)
            '종목 현재 ${_p(a.currentWeight ?? Decimal.zero)} → 목표 ${_p(a.targetWeight!)}${a.manualTarget ? '(직접 입력)' : '(자산군 목표를 현재 비율로 나눔)'}'
                '${a.gapKrw == null || a.gapKrw! <= Decimal.zero ? '' : ', 부족 ${_w(a.gapKrw!)}'}',
          groupLine,
          if (a.units != null) '${a.asset.quantityDecimals > 0 ? '약 ' : ''}${a.units} 단위(매수 단위 내림) · 투자 후 비중 ${_p(a.postWeight ?? Decimal.zero)}',
          if (a.capLimited) '종목별 최대 비중 ${_p(risk.maxSingleAsset)} 한도까지만 제안',
          if (g.capLimited) '${a.group.label} 최대 비중 한도까지만 제안',
          ?pnlNote(id),
        ],
      ));
    }
    if (a.reduceReviewKrw > Decimal.zero) {
      final overCap = a.currentKrw != null && a.currentKrw! > (risk.maxSingleAsset * total).floor();
      items.add(Suggestion(
        kind: SuggestionKind.reduce,
        title: a.asset.name,
        amountKrw: a.reduceReviewKrw,
        assetId: id,
        group: a.group,
        reasons: [
          if (overCap)
            '집중도: 투자 후 총액 대비 ${_p(_div(a.currentKrw!, total))}로 종목별 최대 비중 ${_p(risk.maxSingleAsset)}를 넘어요'
          else if (a.targetKrw != null)
            '현재 ${_w(a.currentKrw!)}가 목표 ${_w(a.targetKrw!)}(${_p(a.targetWeight!)})보다 ${_w(a.reduceReviewKrw)} 많아요',
          groupLine,
          ?realizeNote(id, a.reduceReviewKrw),
          '자동으로 팔지 않아요. 검토용 금액이며 이번 달 예산과 별개예요',
        ],
      ));
    }
    if (!a.input.held && a.buyKrw == Decimal.zero && a.group != AllocGroup.cash) {
      items.add(Suggestion(
        kind: SuggestionKind.watch,
        title: a.asset.name,
        amountKrw: Decimal.zero,
        assetId: id,
        group: a.group,
        reasons: [
          a.note ?? '보유하지 않은 목표 종목이에요. 이번 달은 다른 자산군이 더 부족하거나 배분할 금액이 없어 매수하지 않아요',
          groupLine,
        ],
      ));
    }
    if (a.input.held && a.buyKrw == Decimal.zero && a.reduceReviewKrw == Decimal.zero && a.group != AllocGroup.cash) {
      items.add(Suggestion(
        kind: SuggestionKind.maintain,
        title: a.asset.name,
        amountKrw: Decimal.zero,
        assetId: id,
        group: a.group,
        reasons: [
          a.note ??
              (a.targetWeight == null
                  ? '목표가 정해지지 않아 현재 보유를 유지해요'
                  : '종목 현재 ${_p(a.currentWeight ?? Decimal.zero)} · 목표 ${_p(a.targetWeight!)} — 목표 이상이거나 다른 자산군이 더 부족해요'),
          groupLine,
          ?pnlNote(id),
        ],
      ));
    }
  }

  if (r.cashReserve > Decimal.zero) {
    final c = r.groups[AllocGroup.cash]!;
    final hasIssue = r.issues.map((i) => i.kind).toSet();
    items.add(Suggestion(
      kind: SuggestionKind.cash,
      title: '현금으로 남기기',
      amountKrw: r.cashReserve,
      group: AllocGroup.cash,
      reasons: [
        '예산 중 현금 확보 비율 ${_p(risk.cashReserveRatio)} · 현재 현금 비중 ${_p(c.currentWeight)}(최소 ${_p(risk.minCash)} · 최대 ${_p(risk.maxCash)})',
        '투자 후 현금 비중 ${_p(c.postWeight)}',
        if (r.cashReserve > (b * risk.cashReserveRatio).floor()) '매수 단위 내림 잔액과 목표까지 담을 곳이 없는 금액이 포함돼요',
        if (hasIssue.contains(AllocIssueKind.minCashUnmet)) '최소 현금 비중을 채우기 위해 예산을 현금으로 남겨요',
      ],
    ));
  }

  const order = [SuggestionKind.buy, SuggestionKind.cash, SuggestionKind.reduce, SuggestionKind.maintain, SuggestionKind.watch, SuggestionKind.holdOff];
  items.sort((x, y) {
    final k = order.indexOf(x.kind).compareTo(order.indexOf(y.kind));
    return k != 0 ? k : y.amountKrw.compareTo(x.amountKrw);
  });
  return SuggestionSet(items: items, budget: b, context: ctx);
}
