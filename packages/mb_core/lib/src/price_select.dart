/// 직접 입력 가격과 자동 수집 시세 합치기(Phase 7-3). 포트폴리오(최신 평가)와 성과 분석(날짜별 이력)이
/// 같은 규칙으로 가격을 고르도록 이 함수 하나만 쓴다.
///
/// 규칙
/// 1. (자산, 날짜)마다 하나만 남긴다. 같은 날 직접 입력이 있으면 직접 입력이 이긴다.
/// 2. 같은 날 직접 입력이 여럿이면 입력 시각(fetchedAt)이 가장 늦은 것, 자동 시세가 여럿(출처 여러 개)이면 수집 시각이 가장 늦은 것.
/// 3. 자동 시세는 통화가 자산 통화와 같을 때만 쓴다(다르면 버린다 — 합산하지 않음). 연결이 풀린 자산(목록에 없음)도 버린다.
///    직접 입력 가격은 지금처럼 그대로 넘긴다(통화가 다르면 Phase 6 엔진이 "통화 불일치"로 알린다).
/// 4. 날짜가 다른 값 사이의 선택은 하지 않는다. 최신 평가는 [latestPriceQuotes](가장 최근 날짜), 과거 평가는 성과 엔진이
///    그날 이전 가장 가까운 값을 고른다 → 더 최근 날짜가 이기고, 미래 가격이 과거에 쓰이지 않는다.
/// 5. 값을 만들지 않는다. 가격이 없으면 없는 대로 둔다(미확인 처리는 기존 엔진 규칙).
library;

import 'models.dart';
import 'portfolio.dart';

List<PriceQuote> mergePriceQuotes({
  required List<PriceQuote> manual,
  required List<PriceQuote> automatic,
  required List<Asset> assets,
}) {
  final currency = {for (final a in assets) a.id: a.currency};
  final out = <(String, DateTime), PriceQuote>{};
  bool newer(PriceQuote a, PriceQuote b) =>
      (a.fetchedAt ?? DateTime.fromMillisecondsSinceEpoch(0)).isAfter(b.fetchedAt ?? DateTime.fromMillisecondsSinceEpoch(0));
  for (final q in automatic) {
    if (currency[q.assetId] == null || currency[q.assetId] != q.currency) continue;
    final k = (q.assetId, _day(q.date));
    final prev = out[k];
    if (prev == null || newer(q, prev)) out[k] = q;
  }
  final manualPicked = <(String, DateTime), PriceQuote>{};
  for (final q in manual) {
    final k = (q.assetId, _day(q.date));
    final prev = manualPicked[k];
    if (prev == null || newer(q, prev)) manualPicked[k] = q;
  }
  out.addAll(manualPicked); // 같은 날이면 직접 입력이 덮는다
  final list = out.values.toList()
    ..sort((a, b) {
      final c = a.assetId.compareTo(b.assetId);
      return c != 0 ? c : a.date.compareTo(b.date);
    });
  return list;
}

/// 자산마다 가장 최근 날짜의 값(합친 뒤). 같은 날은 [mergePriceQuotes] 가 이미 하나로 정했다.
List<PriceQuote> latestPriceQuotes(List<PriceQuote> merged) {
  final best = <String, PriceQuote>{};
  for (final q in merged) {
    final prev = best[q.assetId];
    if (prev == null || q.date.isAfter(prev.date)) best[q.assetId] = q;
  }
  return best.values.toList();
}

DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
