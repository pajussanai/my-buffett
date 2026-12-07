/// 대시보드 "데이터 기준일": 보유 자산에 실제로 쓰인 가격의 날짜 요약.
///
/// 규칙(성과 화면의 가격 기준일과 같은 의미)
/// 1. 대상은 보유 수량이 있는 자산 중 현금성(원금 평가)을 뺀 것.
/// 2. 각 자산의 날짜는 포트폴리오 평가에 쓰인 가격(computePortfolio → AssetHolding.priceDate)의 날짜다.
///    그 가격은 mergePriceQuotes·latestPriceQuotes 로 고른 값이라 같은 날이면 직접 입력이 우선이다.
/// 3. 기준일([today]) 뒤의 날짜는 쓰지 않는다(기준일 계산에서 빼고 따로 센다).
/// 4. 가격이 없거나 통화가 맞지 않아 평가하지 못한 자산은 날짜를 만들지 않고 "가격 없음"으로 센다.
/// 5. 오래됨은 [staleDaysForAsset](주식 7일·코인 2일 기본)을 넘은 것 — 성과 화면의 "가격 오래됨"과 같다.
library;

import 'package:decimal/decimal.dart';

import 'enums.dart';
import 'performance.dart';
import 'portfolio.dart';

class PriceAsOf {
  const PriceAsOf({this.latest, this.oldest, this.priced = 0, this.stale = 0, this.unpriced = 0, this.future = 0});

  /// 보유 자산 가격 중 가장 최근 날짜(없으면 null — 임의 날짜를 만들지 않는다)
  final DateTime? latest;

  /// 보유 자산 가격 중 가장 오래된 날짜
  final DateTime? oldest;
  final int priced;
  final int stale;
  final int unpriced;

  /// 기준일 뒤 날짜라 쓰지 않은 가격 수
  final int future;

  /// 시세로 평가하는 보유 자산이 하나도 없음(현금성만 있거나 보유 없음)
  bool get none => priced == 0 && unpriced == 0 && future == 0;
}

PriceAsOf priceAsOf(PortfolioReport report, DateTime today, {PerfOptions options = const PerfOptions()}) {
  final end = DateTime.utc(today.year, today.month, today.day);
  DateTime? latest;
  DateTime? oldest;
  var priced = 0, stale = 0, unpriced = 0, future = 0;
  for (final h in report.holdings) {
    if (h.quantity <= Decimal.zero || h.asset.assetClass == AssetClass.cashEquivalent) continue;
    final d = h.basis == ValueBasis.marketPrice ? h.priceDate : null;
    if (d == null) {
      unpriced++;
      continue;
    }
    final day = DateTime.utc(d.year, d.month, d.day);
    if (day.isAfter(end)) {
      future++;
      continue;
    }
    priced++;
    if (latest == null || day.isAfter(latest)) latest = day;
    if (oldest == null || day.isBefore(oldest)) oldest = day;
    if (end.difference(day).inDays > staleDaysForAsset(h.asset, options)) stale++;
  }
  return PriceAsOf(latest: latest, oldest: oldest, priced: priced, stale: stale, unpriced: unpriced, future: future);
}
