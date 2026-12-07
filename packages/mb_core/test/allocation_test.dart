// 월별 자산 배분 엔진 — 손으로 계산한 예제(Phase 7-2)
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);

const kr = Asset(id: 'kr', userId: 'u', name: '국내A', currency: 'KRW', assetClass: AssetClass.krStock);
const kr2 = Asset(id: 'kr2', userId: 'u', name: '국내C', currency: 'KRW', assetClass: AssetClass.krStock);
const us = Asset(id: 'us', userId: 'u', name: '해외B', currency: 'USD', assetClass: AssetClass.globalStock);
const etf = Asset(id: 'etf', userId: 'u', name: 'ETF-D', currency: 'KRW', assetClass: AssetClass.krEtf);
const btc = Asset(id: 'btc', userId: 'u', name: 'BTC', currency: 'KRW', assetClass: AssetClass.crypto, quantityDecimals: 8);

AllocTargets targets(Map<AllocGroup, String> w, [Map<AllocGroup, String?> max = const {}]) => AllocTargets(
      weights: {for (final e in w.entries) e.key: d(e.value)},
      maxWeights: {for (final e in max.entries) e.key: e.value == null ? null : d(e.value!)},
    );
RiskSettings risk({String min = '0.1', String max = '0.3', String reserve = '0.1', String single = '0.5'}) =>
    RiskSettings(minCash: d(min), maxCash: d(max), cashReserveRatio: d(reserve), maxSingleAsset: d(single));

// 국내A 3,000,000(1주 50,000) · 해외B 1,000,000(1주 100,000원) · 현금 1,000,000 · 예산 1,000,000 → T = 6,000,000
final base = [
  AllocAssetInput(asset: kr, held: true, valueKrw: d('3000000'), unitPriceKrw: d('50000')),
  AllocAssetInput(asset: us, held: true, valueKrw: d('1000000'), unitPriceKrw: d('100000')),
];
final t442 = targets({AllocGroup.krStock: '0.4', AllocGroup.globalStock: '0.4', AllocGroup.cash: '0.2'});

AllocAssetInput? byId(AllocationResult r, String id) => r.assets.firstWhere((a) => a.asset.id == id).input;
AssetAllocation of(AllocationResult r, String id) => r.assets.firstWhere((a) => a.asset.id == id);
void invariant(AllocationResult r) => expect(r.buyTotal + r.cashReserve, r.budget, reason: 'Σ매수 + 현금 유보 = 예산');

void main() {
  test('목표 비중 합계가 100%가 아니면 계획을 만들지 않는다(매수 0)', () {
    final r = computeAllocation(
      budget: d('1000000'),
      cashKrw: d('1000000'),
      assets: base,
      targets: targets({AllocGroup.krStock: '0.4', AllocGroup.globalStock: '0.4', AllocGroup.cash: '0.1'}),
      risk: risk(),
    );
    expect(r.ok, isFalse);
    expect(r.issues.map((i) => i.kind), contains(AllocIssueKind.targetsSumNot100));
    expect(r.buyTotal, Decimal.zero);
    expect(validateAllocationSettings(t442, risk()), isEmpty);
    // 상호 충돌: 최소 > 최대, 현금 목표가 범위 밖
    final bad = validateAllocationSettings(t442, risk(min: '0.4', max: '0.3'));
    expect(bad.map((i) => i.kind), containsAll([AllocIssueKind.minCashAboveMax, AllocIssueKind.cashTargetOutsideRange]));
  });

  test('부족한 자산군 우선 배분, 초과 자산은 자동 매도 없이 보유 + 감축 검토 금액', () {
    final r = computeAllocation(budget: d('1000000'), cashKrw: d('1000000'), assets: base, targets: t442, risk: risk());
    expect(r.ok, isTrue);
    expect(r.postTotal, d('6000000'));
    expect(r.cashReserve, d('100000')); // 예산의 10%, 최소 현금(600,000)은 이미 충족
    final a = of(r, 'kr'), b = of(r, 'us');
    expect(b.buyKrw, d('900000')); // 해외 부족 1,400,000 중 투자 가능액 900,000 → 9주
    expect(b.units, d('9'));
    expect(b.action, PlanAction.increase);
    expect(a.buyKrw, Decimal.zero);
    expect(a.action, PlanAction.maintain); // 기본 보유(HOLD)
    expect(a.reduceReviewKrw, d('600000')); // 목표 2,400,000 초과분 — 제안일 뿐
    expect(a.holdKrw, d('2400000'));
    expect(r.groups[AllocGroup.krStock]!.excessKrw, d('600000'));
    expect(r.issues.map((i) => i.kind), contains(AllocIssueKind.overTarget));
    expect(r.groups[AllocGroup.cash]!.postKrw, d('1100000'));
    invariant(r);
  });

  test('현금 최소 비중: 예산으로도 못 채우면 전부 현금, 투자 제안 없음', () {
    final r = computeAllocation(
      budget: d('1000000'),
      cashKrw: Decimal.zero,
      assets: [AllocAssetInput(asset: us, held: true, valueKrw: d('9000000'), unitPriceKrw: d('100000'))],
      targets: targets({AllocGroup.globalStock: '0.8', AllocGroup.cash: '0.2'}),
      risk: risk(min: '0.2', max: '0.3'),
    );
    expect(r.cashReserve, d('1000000')); // 필요 2,000,000 > 예산
    expect(r.buyTotal, Decimal.zero);
    expect(r.issues.map((i) => i.kind), contains(AllocIssueKind.minCashUnmet));
    invariant(r);

    // 일부만 필요하면 그만큼 먼저 확보: T 6,000,000 × 20% − 현금 1,000,000 = 200,000 > 예산 10%
    final r2 = computeAllocation(budget: d('1000000'), cashKrw: d('1000000'), assets: base, targets: t442, risk: risk(min: '0.2'));
    expect(r2.cashReserve, d('200000'));
    expect(r2.cashPost >= d('1200000'), isTrue);
    invariant(r2);
  });

  test('자산군 최대 비중·종목별 최대 비중을 넘지 않는다(남는 돈은 현금)', () {
    // 해외 자산군 최대 25% → 1,500,000 − 1,000,000 = 500,000 까지만
    final g = computeAllocation(
      budget: d('1000000'),
      cashKrw: d('1000000'),
      assets: base,
      targets: targets({AllocGroup.krStock: '0.4', AllocGroup.globalStock: '0.25', AllocGroup.cash: '0.3', AllocGroup.bond: '0.05'},
          {AllocGroup.globalStock: '0.25'}),
      risk: risk(),
    );
    expect(of(g, 'us').buyKrw, d('500000'));
    expect(g.groups[AllocGroup.globalStock]!.postWeight <= d('0.25'), isTrue);
    expect(g.issues.map((i) => i.kind), contains(AllocIssueKind.groupWithoutAssets)); // 채권 종목 없음 → 그 몫은 현금
    invariant(g);

    // 종목별 최대 20% → 1,200,000 − 1,000,000 = 200,000 까지만. 국내A 는 상한 초과분 1,800,000 감축 검토
    final s = computeAllocation(budget: d('1000000'), cashKrw: d('1000000'), assets: base, targets: t442, risk: risk(single: '0.2'));
    expect(of(s, 'us').buyKrw, d('200000'));
    expect(of(s, 'us').capLimited, isTrue);
    expect(of(s, 'us').postWeight! <= d('0.2'), isTrue);
    expect(of(s, 'kr').reduceReviewKrw, d('1800000'));
    expect(of(s, 'kr').action, PlanAction.maintain);
    expect(s.cashReserve, d('800000'));
    invariant(s);
  });

  test('가격·환율 미확인: 0 으로 넣지 않고 제외·보류 표시', () {
    final r = computeAllocation(
      budget: d('1000000'),
      cashKrw: d('1000000'),
      assets: [...base, const AllocAssetInput(asset: kr2, held: true)],
      targets: t442,
      risk: risk(),
    );
    final c = of(r, 'kr2');
    expect(c.currentKrw, isNull);
    expect(c.gapKrw, isNull);
    expect(c.action, PlanAction.holdOff);
    expect(c.buyKrw, Decimal.zero);
    expect(r.currentTotal, d('5000000')); // 미확인 자산은 합계에서 빠짐
    expect(r.groups[AllocGroup.krStock]!.unknownCount, 1);
    expect(r.issues.map((i) => i.kind), contains(AllocIssueKind.unknownValues));
    expect(byId(r, 'kr2')!.unknown, isTrue);
    invariant(r);
  });

  test('종목 목표 직접 입력: 신규 종목 매수 제안, 합계 불일치는 계획 중단', () {
    final t = targets({AllocGroup.krStock: '0.3', AllocGroup.globalStock: '0.3', AllocGroup.etf: '0.1', AllocGroup.cash: '0.3'});
    final assets = [...base, AllocAssetInput(asset: etf, held: false, unitPriceKrw: d('10000'))];
    final r = computeAllocation(budget: d('1000000'), cashKrw: d('1000000'), assets: assets, targets: t, risk: risk(), manualTargets: {'etf': d('0.1')});
    final e = of(r, 'etf');
    expect(e.manualTarget, isTrue);
    expect(e.targetKrw, d('600000'));
    expect(e.action, PlanAction.newEntry);
    expect(e.buyKrw > Decimal.zero, isTrue);
    invariant(r);

    final bad = computeAllocation(budget: d('1000000'), cashKrw: d('1000000'), assets: assets, targets: t, risk: risk(), manualTargets: {'etf': d('0.05')});
    expect(bad.ok, isFalse);
    expect(bad.issues.map((i) => i.kind), contains(AllocIssueKind.assetTargetsMismatch));
    final over = computeAllocation(budget: d('1000000'), cashKrw: d('1000000'), assets: assets, targets: t, risk: risk(), manualTargets: {'etf': d('0.2')});
    expect(over.issues.map((i) => i.kind), contains(AllocIssueKind.assetTargetsExceedGroup));
  });

  test('코인은 소수 8자리 단위로 내림, 계획 금액 검증', () {
    final r = computeAllocation(
      budget: d('100000'),
      cashKrw: Decimal.zero,
      assets: [AllocAssetInput(asset: btc, held: true, valueKrw: d('100000'), unitPriceKrw: d('130000000'))],
      targets: targets({AllocGroup.crypto: '0.9', AllocGroup.cash: '0.1'}),
      risk: risk(min: '0', max: '0.3', reserve: '0', single: '1'),
    );
    final b = of(r, 'btc');
    // T 200,000 · 목표 180,000 − 보유 100,000 = 부족 80,000 → 80,000 ÷ 130,000,000 = 0.000615384… → 0.00061538
    expect(b.units, d('0.00061538'));
    expect(b.buyKrw, d('79999')); // 0.00061538 × 130,000,000 = 79,999.4 → 내림
    expect(r.cashReserve, d('20001')); // 내림 잔액은 현금으로
    invariant(r);
    expect(validatePlanAmounts(budget: d('100'), cashReserve: d('40'), amounts: [d('60')]), isEmpty);
    expect(validatePlanAmounts(budget: d('100'), cashReserve: d('30'), amounts: [d('60')]), isNotEmpty);
    expect(validatePlanAmounts(budget: d('100'), cashReserve: d('39.5'), amounts: [d('60.5')]), isNotEmpty);
  });
}
