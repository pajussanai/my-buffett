// 실제 입력 전 종합 점검 — 포트폴리오 상황별(반복 매수·매도, 여러 자산군, 가상자산, 미확인, 계좌별 구성) 손 계산 예제
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);
DateTime day(int m, int dd) => DateTime.utc(2026, m, dd);

const acc1 = Account(id: 'a1', userId: 'u', name: '증권', institution: '테스트', type: AccountType.brokerage);
const acc2 = Account(id: 'a2', userId: 'u', name: '외화', institution: '테스트', type: AccountType.brokerage);
const kr = Asset(id: 'kr', userId: 'u', name: '국내A', currency: 'KRW', assetClass: AssetClass.krStock);
const kr2 = Asset(id: 'kr2', userId: 'u', name: '국내후보', currency: 'KRW', assetClass: AssetClass.krStock);
const us = Asset(id: 'us', userId: 'u', name: '해외B', currency: 'USD', assetClass: AssetClass.globalStock);
const etf = Asset(id: 'etf', userId: 'u', name: 'ETF-C', currency: 'KRW', assetClass: AssetClass.krEtf);
const bond = Asset(id: 'bond', userId: 'u', name: '채권D', currency: 'KRW', assetClass: AssetClass.bond);
const btc = Asset(id: 'btc', userId: 'u', name: 'BTC', currency: 'KRW', assetClass: AssetClass.crypto, quantityDecimals: 8);

var _seq = 0;
Txn t(TxnType type, DateTime date,
        {String acc = 'a1', String? asset, String q = '', String p = '', String gross = '', String fee = '0', String tax = '0', String currency = 'KRW', String? fx}) =>
    Txn(
      id: 't${_seq++}',
      userId: 'u',
      accountId: acc,
      assetId: asset,
      type: type,
      tradeDate: date,
      quantity: q.isEmpty ? null : d(q),
      price: p.isEmpty ? null : d(p),
      grossAmount: gross.isEmpty ? null : d(gross),
      fee: d(fee),
      tax: d(tax),
      currency: currency,
      fxRate: fx == null ? null : d(fx),
      fxRateKind: fx == null ? FxRateKind.none : FxRateKind.actual,
    );

PriceQuote px(String id, String p, {String cur = 'KRW', DateTime? on}) => PriceQuote(assetId: id, price: d(p), currency: cur, date: on ?? day(12, 4));

// 반복 매수·매도(수수료·세금 포함)
// 입금 300만 → 10주@100,000(수수료 1,000) → 10주@120,000(1,200) → 5주 매도@130,000(수수료 650·세금 1,000) → 5주@110,000
// 원가: 1,001,000 + 1,201,200 = 2,202,200(20주, 평균 110,110) → 매도분 원가 550,550, 남은 원가 1,651,650(15주)
// 매도 대금 650,000 − 650 − 1,000 = 648,350 → 실현 손익 97,800 → 추가 매수 후 원가 2,201,650(20주, 평균 110,082.5)
// 현금: 300만 − 1,001,000 − 1,201,200 + 648,350 − 550,000 = 896,150. 현재가 100,000 → 평가 200만, 평가 손익 −201,650
final repeated = [
  t(TxnType.deposit, day(11, 1), gross: '3000000'),
  t(TxnType.buy, day(11, 2), asset: 'kr', q: '10', p: '100000', fee: '1000'),
  t(TxnType.buy, day(11, 3), asset: 'kr', q: '10', p: '120000', fee: '1200'),
  t(TxnType.sell, day(11, 4), asset: 'kr', q: '5', p: '130000', fee: '650', tax: '1000'),
  t(TxnType.buy, day(11, 5), asset: 'kr', q: '5', p: '110000'),
];

void main() {
  group('거래 계산(반복 매수·매도)', () {
    final r = computePortfolio(accounts: [acc1], assets: [kr], txns: repeated, prices: [px('kr', '100000')]);
    final a = analyzePortfolio(report: r, fx: const [], today: day(12, 7));

    test('보유 수량·평균 단가·현금·실현/평가 손익 구분', () {
      final h = a.holdings.single;
      expect(h.quantity, d('20'));
      expect(h.avgPriceLocal, d('110082.5'));
      expect(h.costKrw, d('2201650'));
      expect(h.valueKrw, d('2000000'));
      expect(h.pnlKrw, d('-201650'));
      expect(r.realizedKrw, d('97800'), reason: '실현 손익은 평가 손익과 따로');
      expect(r.cashKrw, d('896150'));
      expect(a.knownTotalKrw, d('2896150'));
      expect(r.unrealizedKrw, h.pnlKrw);
    });

    test('계좌별 구성: 현금 + 평가액 = 계좌 합계, 대시보드 총액과 같다', () {
      final row = a.accounts.single;
      expect([row.cashKrw, row.positionsValueKrw, row.totalKrw, row.holdingCount, row.unknownCount], [d('896150'), d('2000000'), d('2896150'), 1, 0]);
      expect(row.weight, Decimal.one);
      expect(a.holdings.single.accountIds, ['a1']);
    });

    test('평가 손실 자산의 감축 검토: 손실 확정(실현) 안내와 추정 금액', () {
      final risk = RiskSettings(minCash: d('0.1'), maxCash: d('0.8'), cashReserveRatio: Decimal.zero, maxSingleAsset: d('0.9'));
      final alloc = computeAllocation(
        budget: Decimal.zero,
        cashKrw: r.cashKrw,
        assets: [AllocAssetInput(asset: kr, held: true, valueKrw: d('2000000'), unitPriceKrw: d('100000'))],
        targets: AllocTargets(weights: {AllocGroup.krStock: d('0.3'), AllocGroup.cash: d('0.7')}),
        risk: risk,
      );
      final s = buildSuggestions(r: alloc, risk: risk, analysis: a);
      final reduce = s.items.singleWhere((i) => i.kind == SuggestionKind.reduce);
      // 목표 30% × 2,896,150 = 868,845 → 감축 검토 1,131,155, 실현 추정 = 1,131,155 × (−201,650 ÷ 2,000,000) = −114,048.7 → ₩114,049
      expect(reduce.amountKrw, d('1131155'));
      final text = reduce.reasons.join('\n');
      expect(text, contains('손실이 확정(실현)'));
      expect(text, contains('₩114,049'));
      expect(text, contains('자동으로 팔지 않아요'));
      expect(s.buyTotal + s.cashReserve, Decimal.zero, reason: '예산 0이면 매수·현금 제안 0');
    });
  });

  group('여러 자산군(국내·해외·ETF·채권·가상자산) + 제약', () {
    // 계좌1: 입금 1,000만 → 국내A 60주@50,000(300만) · ETF 100주@10,000(100만) · BTC 0.01@50,000,000(50만)
    // 계좌2: USD 입금 1,000(환율 1,300) → 해외B 5주@USD 200(130만)
    final txns = [
      t(TxnType.deposit, day(11, 1), gross: '10000000'),
      t(TxnType.buy, day(11, 2), asset: 'kr', q: '60', p: '50000'),
      t(TxnType.buy, day(11, 2), asset: 'etf', q: '100', p: '10000'),
      t(TxnType.buy, day(11, 2), asset: 'btc', q: '0.01', p: '50000000'),
      t(TxnType.deposit, day(11, 1), acc: 'a2', gross: '1000', currency: 'USD', fx: '1300'),
      t(TxnType.buy, day(11, 3), acc: 'a2', asset: 'us', q: '5', p: '200', currency: 'USD', fx: '1300'),
    ];
    final prices = [px('kr', '50000'), px('etf', '10000'), px('btc', '60000000', on: day(12, 6)), px('us', '220', cur: 'USD')];
    final fx = [FxQuote(currency: 'USD', rateToKrw: d('1400'), date: day(12, 4))];
    final r = computePortfolio(accounts: [acc1, acc2], assets: [kr, us, etf, bond, btc], txns: txns, prices: prices, fx: fx);
    final a = analyzePortfolio(report: r, fx: fx, today: day(12, 7));

    test('자산군별 평가액·계좌별 합계·외화 현금 환산', () {
      GroupRow g(AllocGroup x) => a.groups.firstWhere((e) => e.group == x);
      expect(g(AllocGroup.krStock).valueKrw, d('3000000'));
      expect(g(AllocGroup.globalStock).valueKrw, d('1540000')); // 5 × 220 × 1,400
      expect(g(AllocGroup.etf).valueKrw, d('1000000'));
      expect(g(AllocGroup.crypto).valueKrw, d('600000')); // 0.01 × 6,000만
      expect(g(AllocGroup.cash).valueKrw, d('5500000')); // 원화 550만 + USD 0
      expect(a.knownTotalKrw, d('11640000'));
      expect(a.knownTotalKrw, r.totalAssetsKrw);
      final sumAcc = a.accounts.fold(Decimal.zero, (s, x) => s + x.totalKrw!);
      expect(sumAcc, a.knownTotalKrw, reason: '계좌 합계의 합 = 총액(중복 없음)');
      expect(a.holdings.firstWhere((h) => h.asset.id == 'us').accountIds, ['a2']);
      expect(a.priceAsOf.stale, 0, reason: 'BTC 12-06(2일 기준 안), 주식 12-04(7일 기준 안)');
    });

    final risk = RiskSettings(minCash: d('0.05'), maxCash: d('0.5'), cashReserveRatio: d('0.1'), maxSingleAsset: d('0.3'));
    final targets = AllocTargets(weights: {
      AllocGroup.krStock: d('0.3'),
      AllocGroup.globalStock: d('0.25'),
      AllocGroup.etf: d('0.15'),
      AllocGroup.bond: d('0.1'),
      AllocGroup.cash: d('0.15'),
      AllocGroup.crypto: d('0.05'),
    });
    List<AllocAssetInput> inputs() => [
          AllocAssetInput(asset: kr, held: true, valueKrw: d('3000000'), unitPriceKrw: d('50000')),
          AllocAssetInput(asset: us, held: true, valueKrw: d('1540000'), unitPriceKrw: d('308000')),
          AllocAssetInput(asset: etf, held: true, valueKrw: d('1000000'), unitPriceKrw: d('10000')),
          AllocAssetInput(asset: bond, held: false, unitPriceKrw: d('100000')),
          AllocAssetInput(asset: btc, held: true, valueKrw: d('600000'), unitPriceKrw: d('60000000')),
          AllocAssetInput(asset: kr2, held: false, unitPriceKrw: d('20000')),
        ];

    for (final budget in ['500000', '2000000', '3333333']) {
      test('예산 $budget: Σ매수 + 현금 = 예산, 정수 주식·코인 단위, 종목 상한, 신규 매수·관망', () {
        final alloc = computeAllocation(
          budget: d(budget),
          cashKrw: r.cashKrw,
          assets: inputs(),
          targets: targets,
          risk: risk,
          manualTargets: {'bond': d('0.1'), 'kr2': Decimal.zero},
        );
        expect(alloc.ok, isTrue);
        final s = buildSuggestions(r: alloc, risk: risk, salary: d('5000000'), analysis: a);
        expect(s.buyTotal + s.cashReserve, d(budget));
        for (final x in alloc.assets.where((x) => x.buyKrw > Decimal.zero)) {
          final step = x.asset.quantityDecimals == 0 ? Decimal.one : d('0.00000001');
          expect(x.units! % step, Decimal.zero, reason: '${x.asset.name} 매수 단위');
          expect(x.buyKrw, (x.units! * x.input.unitPriceKrw!).floor());
          expect(x.postWeight! <= risk.maxSingleAsset + d('0.000001'), isTrue, reason: '${x.asset.name} 종목 상한');
        }
        expect(s.items.where((i) => i.kind == SuggestionKind.watch).map((i) => i.assetId), contains('kr2'), reason: '목표 0% 신규 후보는 관망');
        final bondItem = s.items.where((i) => i.assetId == 'bond');
        expect(bondItem.single.kind, anyOf(SuggestionKind.buy, SuggestionKind.watch));
        for (final i in s.items) {
          expect(i.reasons, isNotEmpty);
        }
      });
    }

    test('최소 현금: 예산으로도 채울 수 없으면 예산 전부를 현금으로(매수 0) + 안내', () {
      final tight = RiskSettings(minCash: d('0.5'), maxCash: d('0.9'), cashReserveRatio: d('0.1'), maxSingleAsset: d('0.9'));
      final alloc = computeAllocation(
        budget: d('100000'),
        cashKrw: Decimal.zero,
        assets: inputs(),
        targets: AllocTargets(weights: {AllocGroup.krStock: d('0.5'), AllocGroup.cash: d('0.5')}),
        risk: tight,
      );
      final s = buildSuggestions(r: alloc, risk: tight, analysis: a);
      expect(s.buyTotal, Decimal.zero);
      expect(s.cashReserve, d('100000'));
      expect(s.items.firstWhere((i) => i.kind == SuggestionKind.cash).reasons.join(), contains('최소 현금 비중'));
    });
  });

  group('미확인 데이터', () {
    test('외화 현금 환율 없음: 계좌 합계·비중은 만들지 않는다(임의 환율 없음)', () {
      final r = computePortfolio(accounts: [acc2], assets: const [], txns: [t(TxnType.deposit, day(11, 1), acc: 'a2', gross: '1000', currency: 'USD')]);
      final a = analyzePortfolio(report: r, fx: const [], today: day(12, 7));
      final row = a.accounts.single;
      expect([row.cashKrw, row.totalKrw, row.weight], [null, null, null]);
      expect(a.fx.single.missing, isTrue);
    });

    test('가격 미확인 보유 → 제안은 "보류", 관망·매수로 만들지 않는다', () {
      final risk = RiskSettings(minCash: d('0.1'), maxCash: d('0.5'), cashReserveRatio: d('0.1'), maxSingleAsset: d('0.9'));
      final alloc = computeAllocation(
        budget: d('1000000'),
        cashKrw: d('1000000'),
        assets: [const AllocAssetInput(asset: kr, held: true), const AllocAssetInput(asset: kr2, held: false)],
        targets: AllocTargets(weights: {AllocGroup.krStock: d('0.6'), AllocGroup.cash: d('0.4')}),
        risk: risk,
      );
      final s = buildSuggestions(r: alloc, risk: risk);
      expect(s.items.where((i) => i.assetId == 'kr').single.kind, SuggestionKind.holdOff);
      expect(s.items.where((i) => i.assetId == 'kr2').single.kind, SuggestionKind.holdOff);
      expect(s.items.where((i) => i.assetId == 'kr2').single.reasons.first, contains('가격·환율 미확인'), reason: '미보유 종목도 원인을 가격으로만 단정하지 않는다');
      expect(s.buyTotal, Decimal.zero);
      expect(s.buyTotal + s.cashReserve, d('1000000'));
    });

    test('현금만 있는 경우: 보유 자산 없음, 현금 100%', () {
      final r = computePortfolio(accounts: [acc1], assets: const [], txns: [t(TxnType.deposit, day(11, 1), gross: '500000')]);
      final a = analyzePortfolio(report: r, fx: const [], today: day(12, 7));
      expect(a.hasData, isTrue);
      expect(a.holdings, isEmpty);
      expect(a.groups.firstWhere((g) => g.group == AllocGroup.cash).weight, Decimal.one);
      expect(a.accounts.single.totalKrw, d('500000'));
    });

    test('계좌가 없는 경우: 데이터 없음, 계좌 구성 빈 목록', () {
      final r = computePortfolio(accounts: const [], assets: const [], txns: const []);
      final a = analyzePortfolio(report: r, fx: const [], today: day(12, 7));
      expect(a.hasData, isFalse);
      expect(a.accounts, isEmpty);
    });
  });
}
