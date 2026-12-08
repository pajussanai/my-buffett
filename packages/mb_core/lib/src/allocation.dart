/// 월별 자산 배분 엔진(설계 06 §6, Phase 7-2). AI 없이 결정론적으로 계산한다. 계산 결과는 제안일 뿐이며
/// 거래를 만들거나 바꾸지 않는다(실제 매매는 사용자가 직접 하고 기록한다).
///
/// 순서
/// 1. 투자 후 총액 T = 확인된 평가액 + 현금 + 월 예산 B. 가격·환율 미확인 자산은 합계에서 빠지고 "미확인"으로 표시한다.
/// 2. 현금 유보 R = max(B × 현금 확보 비율, 최소 현금 부족분). 최대 현금 비중을 넘으면 줄이되 최소 현금은 항상 지킨다.
///    최소 현금을 채우려면 예산이 모자라면 예산 전부를 현금으로 두고 투자하지 않는다.
/// 3. 투자 가능액 I = B − R 을 자산군 부족분 비율로 나눈다. 자산군 상한·종목 상한·그 자산군에 담을 종목 여력을 넘지 않는다.
///    부족분보다 많이 배분하지 않는다(목표를 넘겨 사지 않음).
/// 4. 자산군 안에서는 종목 목표(직접 입력) 또는 현재 평가액 비율로 종목 목표를 정하고, 종목 부족분 비율로 나눈다.
/// 5. 1주(코인은 최소 단위) 단위로 내림하고, 남은 돈은 현금 유보에 더한다. 항상 Σ매수 + 현금 유보 = B.
/// 6. 보유 종목은 기본 "보유". 목표·상한을 넘는 금액은 "감축 검토 금액"으로만 보여 주고 자동으로 팔지 않는다.
library;

import 'package:decimal/decimal.dart';

import 'enums.dart';
import 'models.dart';

/// 배분 단위 자산군 7개. ETF 는 국내·해외 ETF 를 합친다(DB target_allocation 에는 kr_etf 행으로 저장).
enum AllocGroup {
  krStock('kr_stock', '국내 주식', [AssetClass.krStock]),
  globalStock('global_stock', '해외 주식', [AssetClass.globalStock]),
  etf('etf', 'ETF', [AssetClass.krEtf, AssetClass.globalEtf]),
  bond('bond', '채권', [AssetClass.bond]),
  cash('cash', '현금·예금', [AssetClass.cashEquivalent]),
  crypto('crypto', '암호화폐', [AssetClass.crypto]),
  other('other', '기타 자산', [AssetClass.other]);

  const AllocGroup(this.code, this.label, this.classes);
  final String code;
  final String label;
  final List<AssetClass> classes;

  static AllocGroup of(AssetClass c) => values.firstWhere((g) => g.classes.contains(c));

  /// DB target_allocation 에 저장하는 자산군 코드(ETF 는 kr_etf)
  AssetClass get storageClass => classes.first;
}

/// 계획 항목 행동(DB plan_item.action)
enum PlanAction {
  increase('increase', '추가 매수 제안'),
  maintain('maintain', '보유'),
  reduce('reduce', '감축 검토'),
  holdOff('hold_off', '보류'),
  newEntry('new_entry', '신규 매수 제안');

  const PlanAction(this.code, this.label);
  final String code;
  final String label;
  static PlanAction fromCode(String c) => values.firstWhere((a) => a.code == c, orElse: () => PlanAction.maintain);
}

class AllocTargets {
  const AllocTargets({required this.weights, this.maxWeights = const {}});

  /// 자산군 목표 비중(0~1). 빠진 자산군은 0
  final Map<AllocGroup, Decimal> weights;

  /// 자산군 최대 비중(없으면 제한 없음). 현금은 [RiskSettings.maxCash] 를 쓴다
  final Map<AllocGroup, Decimal?> maxWeights;

  Decimal weight(AllocGroup g) => weights[g] ?? Decimal.zero;
  Decimal? max(AllocGroup g) => maxWeights[g];
  Decimal get sum => weights.values.fold(Decimal.zero, (s, w) => s + w);

  /// 제안 기본값(합계 100%). 저장 전에는 "기본값"으로 표시한다
  static final defaults = AllocTargets(weights: {
    AllocGroup.krStock: Decimal.parse('0.25'),
    AllocGroup.globalStock: Decimal.parse('0.25'),
    AllocGroup.etf: Decimal.parse('0.20'),
    AllocGroup.bond: Decimal.parse('0.10'),
    AllocGroup.cash: Decimal.parse('0.10'),
    AllocGroup.crypto: Decimal.parse('0.05'),
    AllocGroup.other: Decimal.parse('0.05'),
  }, maxWeights: {
    AllocGroup.krStock: Decimal.parse('0.5'),
    AllocGroup.globalStock: Decimal.parse('0.5'),
    AllocGroup.etf: Decimal.parse('0.5'),
    AllocGroup.bond: Decimal.parse('0.4'),
    AllocGroup.crypto: Decimal.parse('0.1'),
    AllocGroup.other: Decimal.parse('0.2'),
  });
}

class RiskSettings {
  const RiskSettings({
    required this.minCash,
    required this.maxCash,
    required this.cashReserveRatio,
    required this.maxSingleAsset,
    this.stalePriceDays = 7,
  });

  final Decimal minCash;
  final Decimal maxCash;

  /// 월 예산 중 현금으로 남길 비율
  final Decimal cashReserveRatio;

  /// 종목 하나의 최대 비중(투자 후 총액 기준)
  final Decimal maxSingleAsset;
  final int stalePriceDays;

  static final defaults = RiskSettings(
    minCash: Decimal.parse('0.05'),
    maxCash: Decimal.parse('0.30'),
    cashReserveRatio: Decimal.parse('0.10'),
    maxSingleAsset: Decimal.parse('0.20'),
  );
}

/// 종목 하나의 입력. [valueKrw] 가 null 이면 가격·환율 미확인(보유 중인데 평가 불가).
class AllocAssetInput {
  const AllocAssetInput({
    required this.asset,
    required this.held,
    this.valueKrw,
    this.unitPriceKrw,
    this.priceStale = false,
    this.fxEstimated = false,
  });
  final Asset asset;
  final bool held;
  final Decimal? valueKrw;

  /// 1단위 원화 가격(매수 단위 내림용). 없으면 신규 매수는 계산하지 않는다
  final Decimal? unitPriceKrw;
  final bool priceStale;
  final bool fxEstimated;

  bool get unknown => held ? valueKrw == null : unitPriceKrw == null;
  Decimal get knownValue => valueKrw ?? Decimal.zero;
}

enum AllocIssueKind {
  // 설정 오류(계획을 만들지 않음)
  targetsSumNot100,
  targetAboveMax,
  minCashAboveMax,
  cashTargetOutsideRange,
  ratioOutOfRange,
  assetTargetsExceedGroup,
  assetTargetsMismatch,
  assetTargetAboveSingleCap,
  budgetMissing,
  // 경고(계획은 만들되 표시)
  unknownValues,
  staleData,
  fxEstimated,
  minCashUnmet,
  maxCashExceeded,
  groupWithoutAssets,
  overTarget,
}

class AllocIssue {
  const AllocIssue(this.kind, {this.group, this.assetId, this.detail});
  final AllocIssueKind kind;
  final AllocGroup? group;
  final String? assetId;
  final String? detail;

  bool get blocking => kind.index <= AllocIssueKind.budgetMissing.index;

  String get message => switch (kind) {
        AllocIssueKind.targetsSumNot100 => '자산군 목표 비중의 합이 100%가 아니에요${detail == null ? '' : '(현재 $detail)'}',
        AllocIssueKind.targetAboveMax => '${group?.label} 목표 비중이 최대 비중보다 커요',
        AllocIssueKind.minCashAboveMax => '최소 현금 비중이 최대 현금 비중보다 커요',
        AllocIssueKind.cashTargetOutsideRange => '현금·예금 목표 비중이 최소~최대 현금 비중 범위 밖이에요',
        AllocIssueKind.ratioOutOfRange => '비율은 0~100% 사이여야 해요${detail == null ? '' : '($detail)'}',
        AllocIssueKind.assetTargetsExceedGroup => '${group?.label} 종목 목표 합계가 자산군 목표보다 커요',
        AllocIssueKind.assetTargetsMismatch => '${group?.label} 종목 목표 합계가 자산군 목표와 달라요',
        AllocIssueKind.assetTargetAboveSingleCap => '종목 목표가 종목별 최대 비중보다 커요',
        AllocIssueKind.budgetMissing => '월 투자 예산이 설정되지 않았어요',
        AllocIssueKind.unknownValues => '가격·환율이 확인되지 않은 자산은 합계에서 빠져 있어요. 목표 금액이 실제보다 작게 계산될 수 있어요',
        AllocIssueKind.staleData => '오래된 가격으로 평가한 자산이 있어요',
        AllocIssueKind.fxEstimated => '추정 환율(마지막 거래 환율)로 평가한 자산이 있어요',
        AllocIssueKind.minCashUnmet => '예산을 모두 현금으로 남겨도 최소 현금 비중을 채우지 못해요(투자 제안 없음)',
        AllocIssueKind.maxCashExceeded => '담을 곳이 없어 남은 돈이 현금으로 남아 최대 현금 비중을 넘어요',
        AllocIssueKind.groupWithoutAssets => '${group?.label}에 투자할 종목이 없어 그 몫은 현금으로 남아요. 종목을 추가하고 목표를 정해 주세요',
        AllocIssueKind.overTarget => '${group?.label}이(가) 목표보다 많아요. 자동으로 팔지 않고 감축 검토 금액만 보여 드려요',
      };
}

/// 설정 검증(저장 전·계산 전 공통). 오류가 하나라도 있으면 계획을 만들지 않는다.
List<AllocIssue> validateAllocationSettings(AllocTargets t, RiskSettings r) {
  final out = <AllocIssue>[];
  bool inRange(Decimal v) => v >= Decimal.zero && v <= Decimal.one;
  for (final g in AllocGroup.values) {
    final w = t.weight(g);
    final m = t.max(g);
    if (!inRange(w) || (m != null && !inRange(m))) out.add(AllocIssue(AllocIssueKind.ratioOutOfRange, group: g, detail: g.label));
    if (m != null && w > m) out.add(AllocIssue(AllocIssueKind.targetAboveMax, group: g));
  }
  if (t.sum != Decimal.one) out.add(AllocIssue(AllocIssueKind.targetsSumNot100, detail: '${(t.sum * Decimal.fromInt(100)).toString()}%'));
  for (final (v, name) in [
    (r.minCash, '최소 현금'),
    (r.maxCash, '최대 현금'),
    (r.cashReserveRatio, '현금 확보 비율'),
    (r.maxSingleAsset, '종목별 최대'),
  ]) {
    if (!inRange(v)) out.add(AllocIssue(AllocIssueKind.ratioOutOfRange, detail: name));
  }
  if (r.maxSingleAsset <= Decimal.zero) out.add(const AllocIssue(AllocIssueKind.ratioOutOfRange, detail: '종목별 최대는 0보다 커야 해요'));
  if (r.minCash > r.maxCash) out.add(const AllocIssue(AllocIssueKind.minCashAboveMax));
  final cw = t.weight(AllocGroup.cash);
  if (cw < r.minCash || cw > r.maxCash) out.add(const AllocIssue(AllocIssueKind.cashTargetOutsideRange));
  return out;
}

class AssetAllocation {
  AssetAllocation(this.input) : group = AllocGroup.of(input.asset.assetClass);
  final AllocAssetInput input;
  final AllocGroup group;
  Asset get asset => input.asset;

  /// 목표 비중(투자 후 총액 기준). null = 목표 없음(미확인 등)
  Decimal? targetWeight;
  bool manualTarget = false;
  Decimal? targetKrw;
  Decimal buyKrw = Decimal.zero;

  /// 목표·상한 초과분(자동 매도 아님, 사용자가 검토)
  Decimal reduceReviewKrw = Decimal.zero;

  /// 매수 단위로 내림한 수량(가격을 알 때)
  Decimal? units;
  Decimal? postWeight;
  Decimal? currentWeight;
  PlanAction action = PlanAction.maintain;
  bool capLimited = false;
  String? note;

  /// 현재 평가액(미확인이면 null)
  Decimal? get currentKrw => input.held ? input.valueKrw : Decimal.zero;

  /// 목표 대비(+ 부족, − 초과). 미확인이면 null
  Decimal? get gapKrw => (targetKrw == null || currentKrw == null) ? null : targetKrw! - currentKrw!;

  /// 유지(보유) 금액 = 현재 평가액 − 감축 검토 금액
  Decimal? get holdKrw => currentKrw == null ? null : currentKrw! - reduceReviewKrw;
}

class GroupAllocation {
  GroupAllocation(this.group);
  final AllocGroup group;
  Decimal targetWeight = Decimal.zero;
  Decimal? maxWeight;
  Decimal currentKrw = Decimal.zero;
  Decimal targetKrw = Decimal.zero;
  Decimal buyKrw = Decimal.zero;
  Decimal postKrw = Decimal.zero;
  Decimal currentWeight = Decimal.zero;
  Decimal postWeight = Decimal.zero;
  int unknownCount = 0;
  bool capLimited = false;

  Decimal get shortfallKrw => targetKrw > currentKrw ? targetKrw - currentKrw : Decimal.zero;
  Decimal get excessKrw => currentKrw > targetKrw ? currentKrw - targetKrw : Decimal.zero;
}

class AllocationResult {
  AllocationResult({required this.budget});
  final Decimal budget;
  final List<AllocIssue> issues = [];
  final Map<AllocGroup, GroupAllocation> groups = {for (final g in AllocGroup.values) g: GroupAllocation(g)};
  final List<AssetAllocation> assets = [];

  /// 확인된 현재 총액(평가액 + 현금)
  Decimal currentTotal = Decimal.zero;

  /// 투자 후 예상 총액 = 현재 총액 + 예산
  Decimal postTotal = Decimal.zero;
  Decimal cashCurrent = Decimal.zero;
  Decimal cashReserve = Decimal.zero;
  Decimal investable = Decimal.zero;

  bool get ok => !issues.any((i) => i.blocking);
  Decimal get buyTotal => assets.fold(Decimal.zero, (s, a) => s + a.buyKrw);
  Decimal get cashPost => groups[AllocGroup.cash]!.postKrw;
  int get unknownCount => assets.where((a) => a.input.held && a.input.unknown).length;
}

Decimal _div(Decimal a, Decimal b) => (a / b).toDecimal(scaleOnInfinitePrecision: 12);
Decimal _floorWon(Decimal v) => v.floor();
Decimal _max(Decimal a, Decimal b) => a > b ? a : b;
Decimal _min(Decimal a, Decimal b) => a < b ? a : b;

/// 배분 계산. [manualTargets] 는 종목별 목표 비중(투자 후 총액 기준, asset.meta.target_weight).
AllocationResult computeAllocation({
  required Decimal? budget,
  required Decimal cashKrw,
  required List<AllocAssetInput> assets,
  required AllocTargets targets,
  required RiskSettings risk,
  Map<String, Decimal> manualTargets = const {},
}) {
  final res = AllocationResult(budget: budget ?? Decimal.zero);
  if (budget == null || budget < Decimal.zero) res.issues.add(const AllocIssue(AllocIssueKind.budgetMissing));
  res.issues.addAll(validateAllocationSettings(targets, risk));
  final b = res.budget.floor();

  final allocs = [for (final a in assets) AssetAllocation(a)];
  res.assets.addAll(allocs);
  if (allocs.any((a) => a.input.held && a.input.unknown)) res.issues.add(const AllocIssue(AllocIssueKind.unknownValues));
  if (allocs.any((a) => a.input.held && !a.input.unknown && a.input.priceStale)) res.issues.add(const AllocIssue(AllocIssueKind.staleData));
  if (allocs.any((a) => a.input.held && !a.input.unknown && a.input.fxEstimated)) res.issues.add(const AllocIssue(AllocIssueKind.fxEstimated));

  // 1. 총액
  for (final a in allocs) {
    if (a.input.held && !a.input.unknown) res.groups[a.group]!.currentKrw += a.input.knownValue;
    if (a.input.held && a.input.unknown) res.groups[a.group]!.unknownCount++;
  }
  res.groups[AllocGroup.cash]!.currentKrw += cashKrw;
  res.cashCurrent = res.groups[AllocGroup.cash]!.currentKrw;
  res.currentTotal = res.groups.values.fold(Decimal.zero, (s, g) => s + g.currentKrw);
  final total = res.currentTotal + b;
  res.postTotal = total;
  for (final g in res.groups.values) {
    g.targetWeight = targets.weight(g.group);
    g.maxWeight = g.group == AllocGroup.cash ? risk.maxCash : targets.max(g.group);
    g.targetKrw = _floorWon(g.targetWeight * total);
    if (res.currentTotal > Decimal.zero) g.currentWeight = _div(g.currentKrw, res.currentTotal);
  }

  // 종목 목표(자산군 안: 직접 입력 우선, 나머지는 현재 평가액 비율)
  for (final g in AllocGroup.values) {
    final members = allocs.where((a) => a.group == g).toList();
    final w = targets.weight(g);
    var manualSum = Decimal.zero;
    for (final a in members) {
      final m = manualTargets[a.asset.id];
      if (m == null) continue;
      a.targetWeight = m;
      a.manualTarget = true;
      manualSum += m;
      if (m > risk.maxSingleAsset) res.issues.add(AllocIssue(AllocIssueKind.assetTargetAboveSingleCap, assetId: a.asset.id, group: g));
    }
    if (manualSum > w) res.issues.add(AllocIssue(AllocIssueKind.assetTargetsExceedGroup, group: g));
    final autos = members.where((a) => !a.manualTarget && a.input.held && !a.input.unknown && a.input.knownValue > Decimal.zero).toList();
    final autoValue = autos.fold(Decimal.zero, (s, a) => s + a.input.knownValue);
    final remainder = w - manualSum;
    if (autos.isNotEmpty && autoValue > Decimal.zero) {
      for (final a in autos) {
        a.targetWeight = _div(remainder * a.input.knownValue, autoValue);
      }
    } else if (remainder > Decimal.zero && g != AllocGroup.cash) {
      final hasManual = members.any((a) => a.manualTarget);
      res.issues.add(hasManual
          ? AllocIssue(AllocIssueKind.assetTargetsMismatch, group: g)
          : AllocIssue(AllocIssueKind.groupWithoutAssets, group: g));
    }
    for (final a in members) {
      if (a.targetWeight != null) a.targetKrw = _floorWon(a.targetWeight! * total);
    }
  }
  if (!res.ok) return _finish(res, total, b, risk);

  // 2. 현금 유보
  final cashNow = res.cashCurrent;
  final r0 = _floorWon(b * risk.cashReserveRatio);
  final needMin = _max(Decimal.zero, (risk.minCash * total - cashNow).ceil());
  var reserve = _max(r0, needMin);
  if (reserve > b) {
    reserve = b;
    if (needMin > b) res.issues.add(const AllocIssue(AllocIssueKind.minCashUnmet));
  }
  final capCash = _floorWon(risk.maxCash * total - cashNow);
  if (reserve > capCash && reserve > needMin) reserve = _max(needMin, _max(Decimal.zero, capCash));
  final investable = b - reserve;
  res.investable = investable;

  // 3. 종목 여력 → 자산군 여력
  final assetCap = <AssetAllocation, Decimal>{};
  for (final a in allocs) {
    if (a.group == AllocGroup.cash || a.targetWeight == null || a.input.unknown) continue;
    final v = a.input.held ? a.input.knownValue : Decimal.zero;
    final short = _max(Decimal.zero, a.targetWeight! * total - v);
    final room = _max(Decimal.zero, risk.maxSingleAsset * total - v);
    if (room < short) a.capLimited = true;
    final cap = _floorWon(_min(short, room));
    if (cap > Decimal.zero) assetCap[a] = cap;
  }
  final groupCap = <AllocGroup, Decimal>{};
  for (final g in res.groups.values.where((g) => g.group != AllocGroup.cash)) {
    final short = g.shortfallKrw;
    final room = g.maxWeight == null ? short : _max(Decimal.zero, _floorWon(g.maxWeight! * total) - g.currentKrw);
    if (room < short) g.capLimited = true;
    final placeable = assetCap.entries.where((e) => e.key.group == g.group).fold(Decimal.zero, (s, e) => s + e.value);
    final cap = _min(_min(short, room), placeable);
    if (cap > Decimal.zero) groupCap[g.group] = cap;
  }

  // 4. 배분(부족분 비율, 상한 안에서)
  final capSum = groupCap.values.fold(Decimal.zero, (s, v) => s + v);
  for (final e in groupCap.entries) {
    final alloc = investable >= capSum ? e.value : _floorWon(_div(investable * e.value, capSum));
    final members = assetCap.entries.where((x) => x.key.group == e.key).toList();
    final memberSum = members.fold(Decimal.zero, (s, x) => s + x.value);
    for (final m in members) {
      final amount = alloc >= memberSum ? m.value : _floorWon(_div(alloc * m.value, memberSum));
      _buy(m.key, amount);
    }
  }
  return _finish(res, total, b, risk);
}

/// 매수 단위로 내림(국내 주식 1주, 코인 소수 자릿수). 가격을 모르는 보유 상품(예금 등)은 원 단위.
void _buy(AssetAllocation a, Decimal amount) {
  if (amount <= Decimal.zero) return;
  final p = a.input.unitPriceKrw;
  if (p == null || p <= Decimal.zero) {
    a.buyKrw = amount;
    return;
  }
  final d = a.asset.quantityDecimals;
  final step = d <= 0 ? Decimal.one : Decimal.parse('0.${'0' * (d - 1)}1');
  final units = (_div(amount, p) / step).toDecimal(scaleOnInfinitePrecision: 12).floor() * step;
  a.units = units;
  a.buyKrw = _floorWon(units * p);
  if (a.buyKrw < amount && units == Decimal.zero) a.note = '1단위 가격보다 배분액이 작아 매수 제안 없음';
}

AllocationResult _finish(AllocationResult res, Decimal total, Decimal b, RiskSettings risk) {
  final bought = res.assets.fold(Decimal.zero, (s, a) => s + a.buyKrw);
  res.cashReserve = b - bought; // 내림 잔액·담을 곳 없는 돈 포함 → 항상 Σ매수 + 유보 = B
  for (final g in res.groups.values) {
    g.buyKrw = res.assets.where((a) => a.group == g.group).fold(Decimal.zero, (s, a) => s + a.buyKrw);
    g.postKrw = g.currentKrw + g.buyKrw + (g.group == AllocGroup.cash ? res.cashReserve : Decimal.zero);
    if (total > Decimal.zero) g.postWeight = _div(g.postKrw, total);
    if (g.excessKrw > Decimal.zero && g.group != AllocGroup.cash) res.issues.add(AllocIssue(AllocIssueKind.overTarget, group: g.group));
  }
  for (final a in res.assets) {
    final v = a.currentKrw;
    if (total > Decimal.zero && v != null) {
      a.postWeight = _div(v + a.buyKrw, total);
      if (res.currentTotal > Decimal.zero) a.currentWeight = _div(v, res.currentTotal);
    }
    if (v != null && a.input.held && a.group != AllocGroup.cash) {
      final overTarget = a.targetKrw == null ? Decimal.zero : _max(Decimal.zero, v - a.targetKrw!);
      final overCap = _max(Decimal.zero, v - _floorWon(risk.maxSingleAsset * total));
      a.reduceReviewKrw = _max(overTarget, overCap);
      if (overCap > Decimal.zero) a.note ??= '종목별 최대 비중 초과(감축 검토)';
    }
    if (a.input.unknown) {
      a.action = PlanAction.holdOff;
      a.note = a.input.held ? '가격·환율 미확인 — 계산에서 제외' : '가격·환율 미확인 — 신규 매수 계산 불가';
    } else if (a.buyKrw > Decimal.zero) {
      a.action = a.input.held ? PlanAction.increase : PlanAction.newEntry;
    } else {
      a.action = a.input.held ? PlanAction.maintain : PlanAction.holdOff;
    }
  }
  final cashPost = res.cashPost;
  if (total > Decimal.zero && cashPost > (risk.maxCash * total).ceil() && res.ok) {
    res.issues.add(const AllocIssue(AllocIssueKind.maxCashExceeded));
  }
  if (res.ok && total > Decimal.zero && cashPost < _floorWon(risk.minCash * total) &&
      !res.issues.any((i) => i.kind == AllocIssueKind.minCashUnmet)) {
    res.issues.add(const AllocIssue(AllocIssueKind.minCashUnmet));
  }
  return res;
}

/// 계획 저장 전 최종 검증(앱·서버 공통 규칙): 금액은 0 이상 정수, Σ매수 + 유보 = 예산.
List<String> validatePlanAmounts({required Decimal budget, required Decimal cashReserve, required Iterable<Decimal> amounts}) {
  final out = <String>[];
  final list = amounts.toList();
  if (list.any((a) => a < Decimal.zero || a != a.floor())) out.add('금액은 0 이상 원 단위여야 해요');
  if (cashReserve < Decimal.zero) out.add('합계가 월 예산을 넘어요');
  final sum = list.fold(Decimal.zero, (s, a) => s + a);
  if (sum + cashReserve != budget) out.add('매수 합계와 현금 유보의 합이 월 예산과 달라요');
  return out;
}
