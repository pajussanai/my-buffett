// 투자 분석·다음 달 제안 — 손으로 계산한 예제
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);
DateTime day(int m, int dd) => DateTime.utc(2026, m, dd);

const acc = Account(id: 'acc', userId: 'u', name: '증권', institution: '테스트', type: AccountType.brokerage);
const kr = Asset(id: 'kr', userId: 'u', name: '국내A', currency: 'KRW', assetClass: AssetClass.krStock);
const us = Asset(id: 'us', userId: 'u', name: '해외B', currency: 'USD', assetClass: AssetClass.globalStock);
const dep = Asset(id: 'dep', userId: 'u', name: '정기예금', currency: 'KRW', assetClass: AssetClass.cashEquivalent);
const nop = Asset(id: 'nop', userId: 'u', name: '시세없음', currency: 'KRW', assetClass: AssetClass.krStock);

var _seq = 0;
Txn t(TxnType type, DateTime date, {String? asset, String q = '', String p = '', String gross = '', String currency = 'KRW', String? fx}) => Txn(
      id: 't${_seq++}',
      userId: 'u',
      accountId: 'acc',
      assetId: asset,
      type: type,
      tradeDate: date,
      quantity: q.isEmpty ? null : d(q),
      price: p.isEmpty ? null : d(p),
      grossAmount: gross.isEmpty ? null : d(gross),
      fee: Decimal.zero,
      tax: Decimal.zero,
      currency: currency,
      fxRate: fx == null ? null : d(fx),
      fxRateKind: fx == null ? FxRateKind.none : FxRateKind.actual,
    );

// 입금 1,000만 + USD 1,000(환율 1,300) → 국내A 100주@50,000 · 해외B 10주@USD100 · 예금 200만 · 시세없음 10주@10,000
// 평가: 국내A 60,000 → 600만(+100만, +20%) · 해외B USD120×1,400 → 168만(원가 130만, +38만) · 예금 200만(기초 잔고) · 현금 490만
// 확인된 총액 = 600만 + 168만 + 200만 + 490만 = 1,458만. 시세없음(원가 10만)은 평가 제외
final txns = [
  t(TxnType.deposit, day(11, 1), gross: '10000000'),
  t(TxnType.deposit, day(11, 1), gross: '1000', currency: 'USD', fx: '1300'),
  t(TxnType.buy, day(11, 2), asset: 'kr', q: '100', p: '50000'),
  t(TxnType.buy, day(11, 2), asset: 'us', q: '10', p: '100', currency: 'USD', fx: '1300'),
  t(TxnType.openingBalance, day(11, 2), asset: 'dep', q: '2000000', p: '1'),
  t(TxnType.buy, day(11, 3), asset: 'nop', q: '10', p: '10000'),
];
final fxNow = [FxQuote(currency: 'USD', rateToKrw: d('1400'), date: day(12, 4))];
PortfolioReport report({List<FxQuote>? fx, List<PriceQuote>? prices}) => computePortfolio(
      accounts: [acc],
      assets: [kr, us, dep, nop],
      txns: txns,
      prices: prices ??
          [
            PriceQuote(assetId: 'kr', price: d('60000'), currency: 'KRW', date: day(12, 4)),
            PriceQuote(assetId: 'us', price: d('120'), currency: 'USD', date: day(12, 4)),
          ],
      fx: fx ?? fxNow,
    );

HoldingRow row(PortfolioAnalysis a, String id) => a.holdings.firstWhere((h) => h.asset.id == id);
GroupRow grp(PortfolioAnalysis a, AllocGroup g) => a.groups.firstWhere((x) => x.group == g);
Decimal sumWeights(PortfolioAnalysis a) => a.groups.fold(Decimal.zero, (s, g) => s + g.weight);

void main() {
  test('전체 자산·자산별 성과: 대시보드와 같은 값, 평가 제외는 합계·비중에서 빠진다', () {
    final r = report();
    final a = analyzePortfolio(report: r, fx: fxNow, today: day(12, 7));
    expect(a.knownTotalKrw, d('14580000'));
    expect(a.knownTotalKrw, r.totalAssetsKrw);
    expect(a.cashTotalKrw, d('6900000')); // 예수금 490만 + 예금 200만(기초 잔고라 예수금에서 빠지지 않음)
    expect(a.depositKrw, d('2000000'));
    expect(r.cashKrw, d('4900000'));

    final k = row(a, 'kr');
    expect([k.status, k.quantity, k.avgPriceLocal, k.costKrw, k.valueKrw, k.pnlKrw, k.returnRatio],
        [ValueStatus.priced, d('100'), d('50000'), d('5000000'), d('6000000'), d('1000000'), d('0.2')]);
    expect(k.weight!.toStringAsFixed(6), (6000000 / 14580000).toStringAsFixed(6));

    final u = row(a, 'us');
    expect([u.status, u.costKrw, u.valueKrw, u.pnlKrw], [ValueStatus.priced, d('1300000'), d('1680000'), d('380000')]);
    expect(row(a, 'dep').status, ValueStatus.principal);

    final n = row(a, 'nop');
    expect([n.status, n.valueKrw, n.pnlKrw, n.returnRatio, n.weight], [ValueStatus.missingPrice, null, null, null, null]);
    expect(a.excluded.map((h) => h.asset.id), ['nop']);
    expect(a.holdings.last.asset.id, 'nop', reason: '평가 제외는 뒤에');
  });

  test('자산군 배분: 7개 자산군, 비중 합 100%(확인된 총액 기준), 제외 자산은 자산군별로 따로 센다', () {
    final a = analyzePortfolio(report: report(), fx: fxNow, today: day(12, 7));
    expect(a.groups.map((g) => g.group), AllocGroup.values);
    expect(grp(a, AllocGroup.krStock).valueKrw, d('6000000'));
    expect(grp(a, AllocGroup.globalStock).valueKrw, d('1680000'));
    expect(grp(a, AllocGroup.cash).valueKrw, d('6900000'));
    expect(grp(a, AllocGroup.etf).valueKrw, Decimal.zero);
    expect((sumWeights(a) - Decimal.one).abs() < d('0.000000001'), isTrue);
    final g = grp(a, AllocGroup.krStock);
    expect([g.excludedCount, g.excludedCostKrw], [1, d('100000')]);
    expect(g.targetWeight, isNull, reason: '목표가 없으면 비교하지 않는다');
    expect(a.hasTargets, isFalse);

    final withT = analyzePortfolio(
      report: report(),
      fx: fxNow,
      today: day(12, 7),
      targets: AllocTargets(weights: {AllocGroup.krStock: d('0.5'), AllocGroup.globalStock: d('0.2'), AllocGroup.cash: d('0.3')}),
    );
    final kg = grp(withT, AllocGroup.krStock);
    expect(kg.targetWeight, d('0.5'));
    expect(kg.gap!.toStringAsFixed(4), (6000000 / 14580000 - 0.5).toStringAsFixed(4));
    expect(grp(withT, AllocGroup.etf).targetWeight, Decimal.zero);
  });

  test('시세·환율 기준일: 오래된 가격·오래된 환율 표시, 환율 없음은 평가 제외(임의 환율 없음)', () {
    final a = analyzePortfolio(report: report(), fx: fxNow, today: day(12, 20));
    expect(a.priceAsOf.latest, day(12, 4));
    expect(a.priceAsOf.stale, 2);
    expect(row(a, 'kr').priceStale, isTrue);
    expect(a.fx.single.currency, 'USD');
    expect(a.fx.single.date, day(12, 4));
    expect(a.fx.single.stale, isTrue);

    final fresh = analyzePortfolio(report: report(), fx: fxNow, today: day(12, 7));
    expect(fresh.fx.single.stale, isFalse);
    expect(row(fresh, 'kr').priceStale, isFalse);

    // 기준 환율이 없으면 마지막 거래 환율(1,300)로 "추정" — 엔진 규칙 그대로, 추정임을 표시
    final est = analyzePortfolio(report: report(fx: const []), fx: const [], today: day(12, 7));
    expect(row(est, 'us').fxEstimated, isTrue);
    expect(est.fx.single.estimated, isTrue);
    expect(est.fx.single.date, isNull);
  });

  test('빈 포트폴리오: 데이터 없음, 비중 0, 임의 값 없음', () {
    final r = computePortfolio(accounts: [acc], assets: const [], txns: const []);
    final a = analyzePortfolio(report: r, fx: const [], today: day(12, 7));
    expect(a.hasData, isFalse);
    expect(a.holdings, isEmpty);
    expect(a.groups.every((g) => g.weight == Decimal.zero && g.valueKrw == Decimal.zero), isTrue);
    expect(a.priceAsOf.latest, isNull);
    expect(a.fx, isEmpty);
  });

  group('다음 달 제안', () {
    final risk = RiskSettings(minCash: d('0.1'), maxCash: d('0.5'), cashReserveRatio: d('0.1'), maxSingleAsset: d('0.6'));
    AllocationResult alloc({Decimal? budget, AllocTargets? targets, List<AllocAssetInput>? assets, Decimal? cash}) => computeAllocation(
          budget: budget ?? d('1000000'),
          cashKrw: cash ?? d('2900000'),
          assets: assets ??
              [
                AllocAssetInput(asset: kr, held: true, valueKrw: d('6000000'), unitPriceKrw: d('60000')),
                AllocAssetInput(asset: us, held: true, valueKrw: d('1680000'), unitPriceKrw: d('168000')),
                AllocAssetInput(asset: dep, held: true, valueKrw: d('2000000')),
                const AllocAssetInput(asset: nop, held: true),
              ],
          targets: targets ?? AllocTargets(weights: {AllocGroup.krStock: d('0.4'), AllocGroup.globalStock: d('0.3'), AllocGroup.cash: d('0.3')}),
          risk: risk,
        );

    test('매수·감축·현금·보류 + 근거, Σ매수 + 현금 = 월 예산(초과 없음), 감축은 예산과 별개', () {
      final r = alloc();
      final a = analyzePortfolio(report: report(), fx: fxNow, today: day(12, 7));
      final s = buildSuggestions(r: r, risk: risk, salary: d('4000000'), analysis: a);
      expect(s.buyTotal + s.cashReserve, d('1000000'));
      expect(s.buyTotal + s.cashReserve, r.buyTotal + r.cashReserve, reason: '월간 계획과 같은 금액');
      expect(s.context.first, contains('월급 ₩4,000,000의 25.0%'));

      final buy = s.items.where((i) => i.kind == SuggestionKind.buy).toList();
      expect(buy.map((i) => i.assetId), ['us']); // 해외 부족(목표 30% × 1,358만 = 407.4만 > 168만), 국내는 초과
      expect(buy.single.amountKrw, d('840000')); // 투자 가능 90만 → 1주 168,000 × 5 = 84만(내림)
      expect(buy.single.reasons.join('\n'), contains('해외 주식 자산군 현재'));

      final reduce = s.items.where((i) => i.kind == SuggestionKind.reduce).single;
      expect(reduce.assetId, 'kr');
      expect(reduce.amountKrw, d('6000000') - d('5432000')); // 목표 40% × 1,358만 = 543.2만
      expect(reduce.fromBudget, isFalse);
      expect(reduce.reasons.join('\n'), allOf(contains('자동으로 팔지 않아요'), contains('평가 손익 +₩1,000,000(+20.0%)')));

      final cash = s.items.where((i) => i.kind == SuggestionKind.cash).single;
      expect(cash.amountKrw, d('160000')); // 유보 10만 + 내림 잔액 6만
      expect(cash.reasons.join('\n'), contains('내림 잔액'));

      expect(s.items.where((i) => i.kind == SuggestionKind.holdOff).single.assetId, 'nop');
      for (final i in s.items) {
        expect(i.reasons, isNotEmpty, reason: '${i.title}: 근거 없는 제안 없음');
      }
    });

    test('여러 예산에서도 제안 합계가 예산을 넘지 않는다', () {
      for (final b in ['0', '1', '59999', '100000', '333333', '1000000', '7777777']) {
        final r = alloc(budget: d(b));
        final s = buildSuggestions(r: r, risk: risk);
        expect(s.buyTotal + s.cashReserve, d(b), reason: b);
        expect(s.items.every((i) => i.amountKrw >= Decimal.zero), isTrue);
      }
    });

    test('목표 합계가 100%가 아니면(설정 오류) 제안을 만들지 않는다', () {
      final r = alloc(targets: AllocTargets(weights: {AllocGroup.krStock: d('0.5'), AllocGroup.cash: d('0.3')}));
      expect(r.ok, isFalse);
      final s = buildSuggestions(r: r, risk: risk, salary: d('4000000'));
      expect(s.items, isEmpty);
    });

    test('월급 미설정이면 비율 대신 "월급 미설정"으로 안내, 0원 월급도 비율을 만들지 않는다', () {
      expect(buildSuggestions(r: alloc(), risk: risk).context.first, contains('월급 미설정'));
      final zero = buildSuggestions(r: alloc(), risk: risk, salary: Decimal.zero).context.first;
      expect(zero, isNot(contains('월급 미설정')));
      expect(zero, isNot(contains('%')));
    });

    test('목표를 채운 보유 종목은 "유지"와 근거', () {
      final r = alloc(
        targets: AllocTargets(weights: {AllocGroup.krStock: d('0.45'), AllocGroup.globalStock: d('0.25'), AllocGroup.cash: d('0.3')}),
      );
      final s = buildSuggestions(r: r, risk: risk);
      final keep = s.items.where((i) => i.kind == SuggestionKind.maintain).map((i) => i.assetId).toList();
      expect(keep, contains('kr'));
      expect(s.items.where((i) => i.assetId == 'dep'), isEmpty, reason: '예금은 현금 자산군 → 현금 제안으로만');
    });
  });
}
