// 포트폴리오 계산 — 손으로 계산한 예제(설계 05 §9.1·§9.2)
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);
DateTime day(int m, int dd) => DateTime.utc(2026, m, dd);

const acc = Account(id: 'acc-1', userId: 'u', name: '증권', institution: '테스트', type: AccountType.brokerage);
const stock = Asset(id: 'st-1', userId: 'u', name: '국내주식', symbol: '000001', currency: 'KRW', assetClass: AssetClass.krStock);
const aapl = Asset(id: 'us-1', userId: 'u', name: 'AAPL', symbol: 'AAPL', currency: 'USD', assetClass: AssetClass.globalStock);
const deposit = Asset(id: 'dp-1', userId: 'u', name: '정기예금', currency: 'KRW', assetClass: AssetClass.cashEquivalent);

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

void main() {
  test('원화 주식: 매수 2회 → 일부 매도 → 배당 → 분할 → 별도 수수료, 검산식', () {
    final r = computePortfolio(
      accounts: [acc],
      assets: [stock],
      txns: [
        t(TxnType.deposit, day(1, 2), gross: '1000000'),
        t(TxnType.buy, day(1, 3), asset: 'st-1', q: '10', p: '10000', fee: '100'),
        t(TxnType.buy, day(1, 4), asset: 'st-1', q: '10', p: '12000', fee: '120'),
        t(TxnType.sell, day(1, 5), asset: 'st-1', q: '5', p: '13000', fee: '130', tax: '150'),
        t(TxnType.dividend, day(1, 6), asset: 'st-1', gross: '1500'),
        t(TxnType.split, day(1, 7), asset: 'st-1', ratio: '2'),
        t(TxnType.fee, day(1, 8), gross: '1000'),
      ],
      prices: [PriceQuote(assetId: 'st-1', price: d('6000'), currency: 'KRW', date: day(1, 9))],
    );
    final h = r.holdings.single;
    expect(h.quantity, d('30')); // (20 − 5) × 2
    expect(h.costKrw, d('165165')); // 220,220 − 55,055
    expect(h.avgPriceLocal, d('5505.5'));
    expect(h.realizedKrw, d('9665')); // 64,720 − 55,055
    expect(h.incomeKrw, d('1500'));
    expect(h.valueKrw, d('180000'));
    expect(h.unrealizedKrw, d('14835'));
    expect(r.cashKrw, d('845000'));
    expect(r.totalAssetsKrw, d('1025000'));
    expect(r.netContributionKrw, d('1000000'));
    expect(r.expensesKrw, d('1000'));
    expect(r.complete, isTrue);
    expect(r.cumulativePnlKrw, d('25000'));
    expect(r.cumulativeReturn, d('0.025'));
    // 검산: 누적 손익 = 미실현 + 실현 + 배당·이자 − 별도 수수료·세금
    expect(r.unrealizedKrw + r.realizedKrw + r.incomeKrw - r.expensesKrw, r.cumulativePnlKrw);
    expect(r.issues, isEmpty);
  });

  test('외화: 환전 → 매수(거래 환율) → 기준 환율·시세로 평가, 외화 현금 환율 효과 포함', () {
    final r = computePortfolio(
      accounts: [acc],
      assets: [aapl],
      txns: [
        t(TxnType.deposit, day(2, 1), gross: '1300000'),
        t(TxnType.fxExchange, day(2, 2), gross: '1300000', counterCurrency: 'USD', counter: '1000'),
        t(TxnType.buy, day(2, 3), asset: 'us-1', q: '5', p: '150', fee: '1', currency: 'USD', fx: '1300'),
      ],
      prices: [PriceQuote(assetId: 'us-1', price: d('160'), currency: 'USD', date: day(2, 4))],
      fx: [FxQuote(currency: 'USD', rateToKrw: d('1400'), date: day(2, 4))],
    );
    final h = r.holdings.single;
    expect(h.costLocal, d('751'));
    expect(h.costKrw, d('976300'));
    expect(h.valueLocal, d('800'));
    expect(h.valueKrw, d('1120000'));
    expect(h.unrealizedKrw, d('143700'));
    expect(r.cashByCurrency, {'USD': d('249')});
    expect(r.cashKrw, d('348600'));
    expect(r.totalAssetsKrw, d('1468600'));
    expect(r.cumulativePnlKrw, d('168600')); // 미실현 143,700 + 외화 현금 환율 효과 249 × 100
    expect(h.fxEstimated, isFalse);
  });

  test('기준 환율이 없으면 마지막 거래 환율로 추정하고 표시', () {
    final r = computePortfolio(
      accounts: [acc],
      assets: [aapl],
      txns: [t(TxnType.buy, day(3, 1), asset: 'us-1', q: '2', p: '100', currency: 'USD', fx: '1350')],
      prices: [PriceQuote(assetId: 'us-1', price: d('110'), currency: 'USD', date: day(3, 2))],
    );
    expect(r.holdings.single.valueKrw, d('297000'));
    expect(r.holdings.single.fxEstimated, isTrue);
    expect(r.issues.map((i) => i.kind), contains(IssueKind.fxEstimated));
  });

  test('시세가 없으면 평가액을 만들지 않고 미확인, 총자산·수익률은 미완성으로 표시', () {
    final r = computePortfolio(
      accounts: [acc],
      assets: [stock],
      txns: [
        t(TxnType.deposit, day(4, 1), gross: '100000'),
        t(TxnType.buy, day(4, 2), asset: 'st-1', q: '1', p: '50000'),
      ],
    );
    final h = r.holdings.single;
    expect(h.basis, ValueBasis.unknown);
    expect(h.valueKrw, isNull);
    expect(h.unrealizedKrw, isNull);
    expect(r.unknownValueCount, 1);
    expect(r.complete, isFalse);
    expect(r.cumulativeReturn, isNull);
    expect(r.totalAssetsKrw, d('50000'), reason: '확인된 현금만');
    expect(r.issues.map((i) => i.kind), contains(IssueKind.missingPrice));
  });

  test('예금·현금성은 원금 기준(1단위 = 1통화), 기초 잔고는 순투자원금에 포함', () {
    final r = computePortfolio(
      accounts: [acc],
      assets: [deposit, stock],
      txns: [
        t(TxnType.openingBalance, day(5, 1), asset: 'dp-1', q: '3000000', p: '1'),
        t(TxnType.openingBalance, day(5, 1), asset: 'st-1', q: '10', p: '7000'),
      ],
      prices: [PriceQuote(assetId: 'st-1', price: d('8000'), currency: 'KRW', date: day(5, 2))],
    );
    final dep = r.holdings.firstWhere((h) => h.asset.id == 'dp-1');
    expect(dep.basis, ValueBasis.principal);
    expect(dep.valueKrw, d('3000000'));
    expect(r.netContributionKrw, d('3070000'));
    expect(r.totalAssetsKrw, d('3080000'));
    expect(r.cumulativePnlKrw, d('10000'));
    expect(r.allocation.map((a) => a.key).toSet(), {'cash_equivalent', 'kr_stock'});
    expect(r.allocation.fold(Decimal.zero, (s, a) => s + a.weight).toDouble(), closeTo(1, 1e-9));
  });

  test('보유보다 많이 매도하면 경고, 수량은 0 아래로 내려가지 않음 / 입금 기록이 없으면 총투자금은 보유 원가', () {
    final r = computePortfolio(
      accounts: [acc],
      assets: [stock],
      txns: [
        t(TxnType.buy, day(6, 1), asset: 'st-1', q: '3', p: '1000'),
        t(TxnType.sell, day(6, 2), asset: 'st-1', q: '5', p: '1200'),
        t(TxnType.buy, day(6, 3), asset: 'st-1', q: '2', p: '1000'),
      ],
    );
    expect(r.issues.map((i) => i.kind), contains(IssueKind.oversell));
    expect(r.holdings.single.quantity, d('2'));
    expect(r.investedFromCostBasis, isTrue);
    expect(r.investedKrw, d('2000'));
  });

  test('계좌별 현황: 현금·보유 평가액·합계', () {
    const acc2 = Account(id: 'acc-2', userId: 'u', name: '은행', institution: '테스트', type: AccountType.bank);
    final r = computePortfolio(
      accounts: [acc, acc2],
      assets: [stock],
      txns: [
        t(TxnType.deposit, day(7, 1), gross: '10000'),
        t(TxnType.buy, day(7, 2), asset: 'st-1', q: '1', p: '4000'),
        Txn(id: 'x', userId: 'u', accountId: 'acc-2', type: TxnType.deposit, tradeDate: day(7, 1), currency: 'KRW', grossAmount: d('500')),
      ],
      prices: [PriceQuote(assetId: 'st-1', price: d('5000'), currency: 'KRW', date: day(7, 3))],
    );
    final a1 = r.accounts.firstWhere((a) => a.account.id == 'acc-1');
    final a2 = r.accounts.firstWhere((a) => a.account.id == 'acc-2');
    expect([a1.cashKrw, a1.positionsValueKrw, a1.totalKrw], [d('6000'), d('5000'), d('11000')]);
    expect([a2.cashKrw, a2.totalKrw], [d('500'), d('500')]);
  });
}
