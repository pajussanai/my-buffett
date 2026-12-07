// 성과 분석 — 손으로 계산한 예제(설계 05 §5·§6·§9)
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);
DateTime day(int m, int dd, [int y = 2026]) => DateTime.utc(y, m, dd);

const acc = Account(id: 'acc-1', userId: 'u', name: '증권', institution: '테스트', type: AccountType.brokerage);
const stock = Asset(id: 'st-1', userId: 'u', name: '국내주식', symbol: '000001', currency: 'KRW', assetClass: AssetClass.krStock);
const aapl = Asset(id: 'us-1', userId: 'u', name: 'AAPL', symbol: 'AAPL', currency: 'USD', assetClass: AssetClass.globalStock);

var _seq = 0;
Txn t(TxnType type, DateTime date,
        {String? asset, String q = '', String p = '', String gross = '', String fee = '0', String tax = '0',
        String currency = 'KRW', String? fx, String? counterCurrency, String? counter, String? ratio}) =>
    Txn(
      id: 't${_seq++}',
      userId: 'u',
      accountId: acc.id!,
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
      counterCurrency: counterCurrency,
      counterAmount: counter == null ? null : d(counter),
      splitRatio: ratio == null ? null : d(ratio),
    );

PriceQuote px(String asset, DateTime date, String price, {String currency = 'KRW'}) =>
    PriceQuote(assetId: asset, price: d(price), currency: currency, date: date, source: 'manual');

void main() {
  group('XIRR', () {
    test('1년 뒤 10% → 0.1', () {
      final r = solveXirr([CashFlow(day(1, 1, 2025), -1000), CashFlow(day(1, 1, 2026), 1100)]);
      expect(r.status, XirrStatus.ok);
      expect(r.rate, closeTo(0.1, 1e-9));
      expect(r.shortPeriod, isFalse);
    });

    test('불규칙 흐름(Excel XIRR 문서 예제 0.373362535)', () {
      final r = solveXirr([
        CashFlow(DateTime.utc(2008, 1, 1), -10000),
        CashFlow(DateTime.utc(2008, 3, 1), 2750),
        CashFlow(DateTime.utc(2008, 10, 30), 4250),
        CashFlow(DateTime.utc(2009, 2, 15), 3250),
        CashFlow(DateTime.utc(2009, 4, 1), 2750),
      ]);
      expect(r.status, XirrStatus.ok);
      expect(r.rate, closeTo(0.373362535, 1e-8));
    });

    test('흐름 부족·해 없음은 수익률을 만들지 않는다', () {
      final one = solveXirr([CashFlow(day(1, 1), -1000)]);
      expect(one.status, XirrStatus.insufficientFlows);
      expect(one.rate, isNull);
      final allIn = solveXirr([CashFlow(day(1, 1), -1000), CashFlow(day(2, 1), -500)]);
      expect(allIn.status, XirrStatus.insufficientFlows);
    });
  });

  group('TWR', () {
    // 같은 가격 경로(10,000 → 11,000 → 12,100), 입금 시점만 다르다(05 §9.3)
    final prices = [px('st-1', day(3, 1), '10000'), px('st-1', day(3, 2), '11000'), px('st-1', day(3, 3), '12100')];
    PerformanceReport run(List<Txn> txns) =>
        computePerformance(accounts: [acc], assets: [stock], txns: txns, priceHistory: prices, asOf: day(3, 3));

    test('외부 현금흐름을 제거한다: TWR 같음, XIRR 다름', () {
      final a = run([
        t(TxnType.deposit, day(3, 1), gross: '1000000'),
        t(TxnType.buy, day(3, 1), asset: 'st-1', q: '100', p: '10000'),
      ]);
      final b = run([
        t(TxnType.deposit, day(3, 1), gross: '1000000'),
        t(TxnType.buy, day(3, 1), asset: 'st-1', q: '100', p: '10000'),
        t(TxnType.deposit, day(3, 2), gross: '1100000'),
        t(TxnType.buy, day(3, 2), asset: 'st-1', q: '100', p: '11000'),
      ]);
      expect(a.twr.complete, isTrue);
      expect(a.twr.cumulative, closeTo(0.21, 1e-12));
      expect(b.twr.cumulative, closeTo(0.21, 1e-12));
      expect(b.twr.segments.single.start, day(3, 1));
      expect(a.xirr.status, XirrStatus.ok);
      expect(b.xirr.status, XirrStatus.ok);
      expect(a.xirr.shortPeriod, isTrue);
      expect((a.xirr.rate! - b.xirr.rate!).abs(), greaterThan(1));
      expect(b.daily.last.valueKrw, d('2420000'));
      expect(b.daily.last.investedKrw, d('2100000'));
    });

    test('이력이 없는 날은 만들지 않는다: 구간을 끊고 전체 TWR·XIRR 미산출', () {
      final r = computePerformance(
        accounts: [acc],
        assets: [stock],
        txns: [
          t(TxnType.deposit, day(4, 1), gross: '1000000'),
          t(TxnType.buy, day(4, 1), asset: 'st-1', q: '100', p: '10000'),
        ],
        priceHistory: [px('st-1', day(4, 1), '10000'), px('st-1', day(4, 3), '10500'), px('st-1', day(4, 20), '11000'), px('st-1', day(4, 21), '11550')],
        asOf: day(4, 21),
      );
      // 4/3 가격은 4/10 까지 유효, 4/11~4/19 미확인
      expect(r.gaps.single, (day(4, 11), day(4, 19), DayStatus.unknownPrice));
      expect(r.twr.complete, isFalse);
      expect(r.twr.cumulative, isNull);
      expect(r.twr.segments.length, 2);
      expect(r.twr.segments.first.returnRate, closeTo(0.05, 1e-12));
      expect(r.twr.latest!.start, day(4, 20));
      expect(r.twr.latest!.returnRate, closeTo(0.05, 1e-12));
      expect(r.monthly.single.twr, isNull);
      expect(r.monthly.single.endValueKrw, d('1155000'));
      // 마지막 날 평가가 되므로 XIRR 은 계산(외부 흐름만 쓴다)
      expect(r.xirr.status, XirrStatus.ok);
    });

    test('기준일 평가가 미확인이면 XIRR 도 미산출', () {
      final r = computePerformance(
        accounts: [acc],
        assets: [stock],
        txns: [
          t(TxnType.deposit, day(4, 1), gross: '1000000'),
          t(TxnType.buy, day(4, 1), asset: 'st-1', q: '100', p: '10000'),
        ],
        priceHistory: [px('st-1', day(4, 1), '10000')],
        asOf: day(4, 30),
      );
      expect(r.xirr.status, XirrStatus.incompleteValuation);
      expect(r.xirr.rate, isNull);
      expect(r.daily.last.valueKrw, isNull);
      expect(r.priceFreshness.single.stale, isTrue);
    });
  });

  test('월별: 시작·말 평가액, 순입금, 금액 손익, 월 TWR, 배당, 원금 변화', () {
    final r = computePerformance(
      accounts: [acc],
      assets: [stock],
      txns: [
        t(TxnType.deposit, day(1, 30), gross: '1000000'),
        t(TxnType.buy, day(1, 30), asset: 'st-1', q: '100', p: '10000'),
        t(TxnType.dividend, day(2, 10), asset: 'st-1', gross: '5000'),
      ],
      priceHistory: [px('st-1', day(1, 30), '10000'), px('st-1', day(1, 31), '10500'), px('st-1', day(2, 1), '11000'), px('st-1', day(2, 8), '11000')],
      asOf: day(2, 10),
    );
    final [jan, feb] = r.monthly;
    expect(jan.startValueKrw, Decimal.zero);
    expect(jan.endValueKrw, d('1050000'));
    expect(jan.netFlowKrw, d('1000000'));
    expect(jan.moneyPnlKrw, d('50000'));
    expect(jan.twr, closeTo(0.05, 1e-12));
    expect(jan.investedChangeKrw, d('1000000'));
    expect(feb.startValueKrw, d('1050000'));
    expect(feb.endValueKrw, d('1105000')); // 100 × 11,000 + 배당 현금 5,000
    expect(feb.netFlowKrw, Decimal.zero);
    expect(feb.incomeKrw, d('5000'));
    expect(feb.moneyPnlKrw, d('55000'));
    expect(feb.twr, closeTo(1105000 / 1050000 - 1, 1e-12));
    expect(feb.investedChangeKrw, Decimal.zero);
    // 월 TWR 의 곱 = 전체 TWR
    expect((1 + jan.twr!) * (1 + feb.twr!) - 1, closeTo(r.twr.cumulative!, 1e-12));
  });

  group('외화 손익', () {
    final txns = [
      t(TxnType.deposit, day(2, 1), gross: '1300000'),
      t(TxnType.fxExchange, day(2, 2), gross: '1300000', counterCurrency: 'USD', counter: '1000'),
      t(TxnType.buy, day(2, 3), asset: 'us-1', q: '5', p: '200', currency: 'USD', fx: '1300'),
    ];

    test('가격 효과 + 환율 효과 = 원화 미실현손익', () {
      final r = computePerformance(
        accounts: [acc],
        assets: [aapl],
        txns: txns,
        priceHistory: [px('us-1', day(2, 10), '220', currency: 'USD')],
        fxHistory: [FxQuote(currency: 'USD', rateToKrw: d('1400'), date: day(2, 10))],
        asOf: day(2, 10),
      );
      final usd = r.fx.single;
      expect(usd.status, FxRateStatus.current);
      expect(usd.rate, d('1400'));
      final a = usd.assets.single;
      expect(a.avgFx, d('1300'));
      expect(a.priceEffectKrw, d('130000')); // (1,100 − 1,000) × 1,300
      expect(a.fxEffectKrw, d('110000')); // 1,100 × (1,400 − 1,300)
      expect(a.unrealizedKrw, d('240000'));
      expect(a.priceEffectKrw! + a.fxEffectKrw!, a.unrealizedKrw);
      expect(usd.totalKrw, d('240000'));
      expect(usd.valueLocal, d('1100'));
    });

    test('기준 환율이 없으면 거래 환율로 "추정"', () {
      final r = computePerformance(
        accounts: [acc],
        assets: [aapl],
        txns: txns,
        priceHistory: [px('us-1', day(2, 10), '220', currency: 'USD')],
        asOf: day(2, 10),
      );
      final usd = r.fx.single;
      expect(usd.status, FxRateStatus.estimated);
      expect(usd.assets.single.fxEffectKrw, Decimal.zero);
      expect(r.daily.last.fxEstimated, isTrue);
      expect(r.fxFreshness.single.estimated, isTrue);
    });

    test('환율이 전혀 없으면 원화 환산·분해를 하지 않는다(0 이 아니라 null)', () {
      final r = computePerformance(
        accounts: [acc],
        assets: [aapl],
        txns: [t(TxnType.openingBalance, day(2, 3), asset: 'us-1', q: '5', p: '200', currency: 'USD')],
        priceHistory: [px('us-1', day(2, 10), '220', currency: 'USD')],
        asOf: day(2, 10),
      );
      final usd = r.fx.single;
      expect(usd.status, FxRateStatus.missing);
      expect(usd.priceEffectKrw, isNull);
      expect(usd.fxEffectKrw, isNull);
      expect(usd.totalKrw, isNull);
      expect(usd.valueLocal, d('1100')); // 현지 통화 평가는 가능
      expect(r.daily.last.status, DayStatus.unknownFx);
      expect(r.xirr.status, XirrStatus.missingFx);
      expect(r.fxFreshness.single.missing, isTrue);
    });
  });

  test('배당: 입금 기록이 없으면 거래 기준 XIRR, 배당이 수입에 들어간다', () {
    final r = computePerformance(
      accounts: [acc],
      assets: [stock],
      txns: [
        t(TxnType.buy, day(1, 1, 2025), asset: 'st-1', q: '100', p: '10000'),
        t(TxnType.dividend, day(7, 1, 2025), asset: 'st-1', gross: '50000'),
      ],
      priceHistory: [px('st-1', day(1, 1, 2025), '10000'), px('st-1', day(1, 1), '10500')],
      asOf: day(1, 1),
    );
    expect(r.xirr.mode, XirrMode.tradeBased);
    expect(r.xirr.status, XirrStatus.ok);
    // −1,000,000(2025-01-01) +50,000(2025-07-01) +1,050,000(2026-01-01) → 약 10.25%(손계산 NPV(0.10252)≈0)
    expect(r.xirr.rate, closeTo(0.10252, 0.00005));
    expect(r.monthly.firstWhere((m) => m.month == 7).incomeKrw, d('50000'));
  });

  test('Phase 6 엔진과 일치: 마지막 날 총자산 = computePortfolio', () {
    final txns = [
      t(TxnType.deposit, day(1, 2), gross: '1000000'),
      t(TxnType.buy, day(1, 3), asset: 'st-1', q: '10', p: '10000', fee: '100'),
      t(TxnType.buy, day(1, 4), asset: 'st-1', q: '10', p: '12000', fee: '120'),
      t(TxnType.sell, day(1, 5), asset: 'st-1', q: '5', p: '13000', fee: '130', tax: '150'),
      t(TxnType.dividend, day(1, 6), asset: 'st-1', gross: '1500'),
      t(TxnType.split, day(1, 7), asset: 'st-1', ratio: '2'),
      t(TxnType.fee, day(1, 8), gross: '1000'),
    ];
    final prices = [px('st-1', day(1, 9), '6000')];
    final p6 = computePortfolio(accounts: [acc], assets: [stock], txns: txns, prices: prices);
    final r = computePerformance(accounts: [acc], assets: [stock], txns: txns, priceHistory: prices, asOf: day(1, 9));
    expect(p6.totalAssetsKrw, d('1025000'));
    expect(r.daily.last.valueKrw, p6.totalAssetsKrw);
    expect(r.daily.last.investedKrw, p6.netContributionKrw);
    // 1/3~1/8 은 가격이 없어 미확인 → 연결 TWR 없음
    expect(r.twr.cumulative, isNull);
    expect(r.gaps.single, (day(1, 3), day(1, 8), DayStatus.unknownPrice));
  });

  // 실제 DB(numeric(38,18)) 값은 소수 18자리로 온다. 곱하면 내부 정수가 2^53 을 넘어 decimal 의 toDouble 이 웹에서 실패했다
  // (Chrome 실측: FormatException: Invalid double). 웹에서도 돌리려면: dart test -p chrome test/performance_test.dart
  test('DB 형식(소수 18자리) 값: decimalToDouble 정확, 성과 계산 완료', () {
    final big = d('70000.000000000000000000') * d('10.000000000000000000');
    // Chrome 실측 실패 문자열 '1.5e+21e-18' 의 값(웹에서 Decimal.toDouble() 은 FormatException — dart test -p chrome 로 재현 확인)
    expect(decimalToDouble(d('1500.000000000000000000')), 1500.0);
    // 유효 숫자가 2^53 을 넘는 값(빠른 경로가 아니라 문자열 경로를 탄다)
    expect(decimalToDouble(d('1234567.123456789012345678')), closeTo(1234567.123456789, 1e-6));
    expect(decimalToDouble(big), 700000.0);
    expect(decimalToDouble(-big), -700000.0);
    expect(decimalToDouble(d('0.000000000000000001')), 1e-18);
    final r = computePerformance(
      accounts: [acc],
      assets: [stock],
      txns: [
        t(TxnType.deposit, day(5, 1), gross: '1000000.000000000000000000'),
        t(TxnType.buy, day(5, 1), asset: 'st-1', q: '10.000000000000000000', p: '70000.000000000000000000'),
      ],
      priceHistory: [px('st-1', day(5, 1), '70000.000000000000000000'), px('st-1', day(5, 2), '75000.000000000000000000')],
      asOf: day(5, 2),
    );
    expect(r.daily.last.valueKrw, d('1050000'));
    expect(r.twr.cumulative, closeTo(0.05, 1e-12));
    expect(r.xirr.status, XirrStatus.ok);
  });
}
