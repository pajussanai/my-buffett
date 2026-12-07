// 직접 입력 가격 + 자동 수집 시세 합치기(Phase 7-3.2): 최근 날짜 우선, 같은 날은 직접 입력, 통화 불일치 제외, 미래 가격 소급 없음
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:test/test.dart';

Decimal d(String s) => Decimal.parse(s);
DateTime day(int m, int dd) => DateTime.utc(2026, m, dd);

const acc = Account(id: 'acc', userId: 'u', name: '증권', institution: 't', type: AccountType.brokerage);
const sam = Asset(id: 'sam', userId: 'u', name: '삼성전자', currency: 'KRW', assetClass: AssetClass.krStock, instrumentId: 'KRX:005930');
const aapl = Asset(id: 'aapl', userId: 'u', name: 'AAPL', currency: 'USD', assetClass: AssetClass.globalStock, instrumentId: 'NASDAQ:AAPL');

PriceQuote manual(String asset, DateTime date, String p, {String cur = 'KRW', DateTime? at}) =>
    PriceQuote(assetId: asset, price: d(p), currency: cur, date: date, source: 'manual', fetchedAt: at);
PriceQuote auto(String asset, DateTime date, String p, {String cur = 'KRW', String src = 'datagokr', DateTime? at}) =>
    PriceQuote(assetId: asset, price: d(p), currency: cur, date: date, source: src, automatic: true, fetchedAt: at ?? date);

PriceQuote latest(List<PriceQuote> m, List<PriceQuote> a, [List<Asset> assets = const [sam, aapl]]) =>
    latestPriceQuotes(mergePriceQuotes(manual: m, automatic: a, assets: assets)).single;

void main() {
  test('수동 가격이 더 최신이면 수동', () {
    final q = latest([manual('sam', day(11, 30), '76000')], [auto('sam', day(11, 27), '75000')]);
    expect([q.price, q.automatic, q.date], [d('76000'), false, day(11, 30)]);
  });

  test('자동 시세가 더 최신이면 자동(오래된 수동 가격이 가리지 않음), 출처·수집 시각 확인 가능', () {
    final q = latest([manual('sam', day(11, 20), '70000')], [auto('sam', day(11, 28), '75500', at: DateTime.utc(2026, 11, 30, 5))]);
    expect([q.price, q.automatic, q.source, q.fetchedAt], [d('75500'), true, 'datagokr', DateTime.utc(2026, 11, 30, 5)]);
  });

  test('같은 날 수동이 있으면 수동, 수동이 여럿이면 가장 늦게 입력한 값', () {
    final q = latest(
      [manual('sam', day(11, 28), '75000', at: DateTime.utc(2026, 11, 28, 1)), manual('sam', day(11, 28), '75100', at: DateTime.utc(2026, 11, 28, 9))],
      [auto('sam', day(11, 28), '75500')],
    );
    expect([q.price, q.automatic], [d('75100'), false]);
  });

  test('같은 날 자동 시세만 있으면 자동, 출처가 여럿이면 가장 늦게 수집한 값', () {
    final q = latest(const [], [
      auto('sam', day(11, 28), '75500', src: 'krx', at: DateTime.utc(2026, 11, 29)),
      auto('sam', day(11, 28), '75400', src: 'datagokr', at: DateTime.utc(2026, 11, 30)),
    ]);
    expect([q.price, q.source], [d('75400'), 'datagokr']);
  });

  test('가격이 없으면 만들지 않는다(빈 목록 → 평가 미확인)', () {
    expect(mergePriceQuotes(manual: const [], automatic: const [], assets: const [sam]), isEmpty);
    final r = computePortfolio(accounts: [acc], assets: [sam], txns: [
      Txn(id: 't1', userId: 'u', accountId: 'acc', assetId: 'sam', type: TxnType.openingBalance, tradeDate: day(11, 1), quantity: d('10'), price: d('70000'), fee: Decimal.zero, tax: Decimal.zero, currency: 'KRW'),
    ], prices: latestPriceQuotes(mergePriceQuotes(manual: const [], automatic: const [], assets: const [sam])));
    expect(r.holdings.single.valueKrw, isNull);
    expect(r.issues.map((i) => i.kind), contains(IssueKind.missingPrice));
  });

  test('통화가 다른 자동 시세는 버린다(합산·평가하지 않음), 연결 안 된 자산의 자동 시세도 버린다', () {
    final merged = mergePriceQuotes(manual: const [], automatic: [auto('aapl', day(11, 28), '234', cur: 'KRW'), auto('zzz', day(11, 28), '1')], assets: const [sam, aapl]);
    expect(merged, isEmpty);
    final ok = latest(const [], [auto('aapl', day(11, 27), '233', cur: 'USD', src: 'tiingo'), auto('aapl', day(11, 28), '234', cur: 'KRW')]);
    expect([ok.price, ok.currency, ok.date], [d('233'), 'USD', day(11, 27)]); // 통화가 맞는 이전 값으로
  });

  test('오래된 자동 시세만 있으면 그 값을 쓰되 성과 분석은 기존 규칙대로 "오래됨·미확인"', () {
    final prices = mergePriceQuotes(manual: const [], automatic: [auto('sam', day(11, 1), '70000')], assets: const [sam]);
    final txns = [
      Txn(id: 't1', userId: 'u', accountId: 'acc', assetId: 'sam', type: TxnType.openingBalance, tradeDate: day(11, 1), quantity: d('10'), price: d('70000'), fee: Decimal.zero, tax: Decimal.zero, currency: 'KRW'),
    ];
    final p = computePerformance(accounts: [acc], assets: [sam], txns: txns, priceHistory: prices, asOf: day(12, 1));
    expect(p.priceFreshness.single.stale, isTrue);
    expect(p.daily.last.status, DayStatus.unknownPrice); // 0 으로 평가하지 않음
    expect(p.daily.first.valueKrw, d('700000'));
  });

  test('과거 평가에 미래 시세가 쓰이지 않는다(11-10 평가는 11-28 수집값을 모름)', () {
    final prices = mergePriceQuotes(
      manual: [manual('sam', day(11, 5), '71000')],
      automatic: [auto('sam', day(11, 28), '75500', at: DateTime.utc(2026, 11, 30))],
      assets: const [sam],
    );
    final txns = [
      Txn(id: 't1', userId: 'u', accountId: 'acc', assetId: 'sam', type: TxnType.openingBalance, tradeDate: day(11, 5), quantity: d('10'), price: d('70000'), fee: Decimal.zero, tax: Decimal.zero, currency: 'KRW'),
    ];
    final p = computePerformance(accounts: [acc], assets: [sam], txns: txns, priceHistory: prices, asOf: day(11, 28));
    final nov10 = p.daily.firstWhere((x) => x.date == day(11, 10));
    expect(nov10.valueKrw, d('710000')); // 11-05 수동 가격
    expect(p.daily.last.valueKrw, d('755000')); // 11-28 자동
    // 같은 목록으로 포트폴리오(최신)도 같은 값을 고른다
    final r = computePortfolio(accounts: [acc], assets: [sam], txns: txns, prices: latestPriceQuotes(prices));
    expect(r.holdings.single.valueKrw, d('755000'));
  });
}
