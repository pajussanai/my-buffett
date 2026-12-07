// 성과 분석 화면(가짜 서버): 요약 지표·추이·월별·외화 분해·신뢰성, 미확인 값은 0 이 아니라 상태 문구
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:my_buffet/api/api_client.dart';
import 'package:my_buffet/app/app.dart';
import 'package:my_buffet/app/config.dart';

import 'support/fake_auth.dart';

const _acc = '11111111-1111-4111-8111-111111111111';
const _sam = '22222222-2222-4222-8222-222222222222';
const _aapl = '44444444-4444-4444-8444-444444444444';

String _d(int daysAgo) {
  final n = DateTime.now();
  final d = DateTime.utc(n.year, n.month, n.day).subtract(Duration(days: daysAgo));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Map<String, Object?> _bundle({required bool priced}) => {
      'accounts': [
        {'id': _acc, 'name': '키움 일반', 'institution': '키움증권', 'account_type': 'brokerage', 'base_currency': 'KRW', 'fractional_allowed': false, 'is_active': true, 'memo': null},
      ],
      'assets': [
        {'id': _sam, 'name': '삼성전자', 'symbol': '005930', 'currency': 'KRW', 'asset_class': 'kr_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
        {'id': _aapl, 'name': 'Apple', 'symbol': 'AAPL', 'currency': 'USD', 'asset_class': 'global_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
      ],
      'txns': [
        {'id': 't1', 'account_id': _acc, 'txn_type': 'deposit', 'trade_date': _d(5), 'currency': 'KRW', 'gross_amount': '1000000', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-01-01 01:00:00+00'},
        {'id': 't2', 'account_id': _acc, 'asset_id': _sam, 'txn_type': 'buy', 'trade_date': _d(5), 'quantity': '10', 'price': '70000', 'currency': 'KRW', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-01-01 02:00:00+00'},
        {'id': 't3', 'account_id': _acc, 'asset_id': _aapl, 'txn_type': 'opening_balance', 'trade_date': _d(5), 'quantity': '1', 'price': '200', 'currency': 'USD', 'fee': '0', 'tax': '0', 'fx_rate': '1300', 'fx_rate_kind': 'actual', 'created_at': '2026-01-01 03:00:00+00'},
      ],
      // 실제 서버처럼 최근값은 이력과 같은 표(price_daily·fx_daily)에서 온다
      'prices': [for (final p in _history(priced: priced)['prices'] as List) if ((p as Map)['price_date'] == _d(0)) p],
      'fx': _history(priced: priced)['fx'],
      'txns_truncated': false,
    };

Map<String, Object?> _history({required bool priced}) => {
      'from': _d(15),
      'to': _d(0),
      'prices': [
        {'asset_id': _sam, 'price_date': _d(5), 'close': '70000', 'currency': 'KRW', 'source_id': 'manual'},
        {'asset_id': _sam, 'price_date': _d(0), 'close': '75000', 'currency': 'KRW', 'source_id': 'manual'},
        if (priced) ...[
          {'asset_id': _aapl, 'price_date': _d(5), 'close': '200', 'currency': 'USD', 'source_id': 'manual'},
          {'asset_id': _aapl, 'price_date': _d(0), 'close': '220', 'currency': 'USD', 'source_id': 'manual'},
        ],
      ],
      'fx': [
        if (priced) {'base': 'USD', 'rate_date': _d(0), 'rate': '1400', 'source_id': 'manual'},
      ],
      'sources': [
        {'id': 'manual', 'name': '직접 입력', 'kind': 'price', 'url': null, 'terms_note': null},
      ],
      'prices_truncated': false,
      'fx_truncated': false,
    };

Future<List<http.Request>> _open(WidgetTester t, {required bool priced, Size size = const Size(1280, 2400), bool brokenHistory = false}) async {
  final requests = <http.Request>[];
  http.Response json(Object b) => http.Response(jsonEncode(b), 200, headers: {'content-type': 'application/json; charset=utf-8'});
  final client = MockClient((r) async {
    requests.add(r);
    return switch (r.url.path) {
      '/portfolio' => json(_bundle(priced: priced)),
      '/history' => brokenHistory ? json({..._history(priced: priced), 'prices': [{'asset_id': _sam, 'price_date': _d(0), 'close': 'not-a-number', 'currency': 'KRW'}]}) : json(_history(priced: priced)),
      _ => http.Response('{"error":"not_found"}', 404),
    };
  });
  final auth = FakeAuth(user: FakeAuth.userA);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const config = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');
  await t.pumpWidget(MyBuffettApp(config: config, auth: auth, api: ApiClient(baseUrl: config.apiBaseUrl, auth: auth, httpClient: client)));
  await t.pumpAndSettle();
  if (size.width < 960) {
    await t.tap(find.byIcon(Icons.menu));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('menu-performance')));
  } else {
    await t.tap(find.text('성과 분석').first);
  }
  await t.pumpAndSettle();
  return requests;
}

Finder _in(String key, String text) => find.descendant(of: find.byKey(Key(key)), matching: find.textContaining(text), matchRoot: true);

void main() {
  testWidgets('평가 완료: TWR·외화 가격/환율 효과·월별·차트·신뢰성(GET /history 1회)', (t) async {
    final reqs = await _open(t, priced: true);
    final h = reqs.where((r) => r.url.path == '/history').toList();
    expect(h, hasLength(1));
    expect(h.single.url.queryParameters['to'], _d(0));
    // 1,000,000 + 260,000(기초 잔고) → 750,000 + 300,000 현금 + 220 × 1,400 = 1,358,000
    expect(_in('pTotal', '₩1,358,000'), findsOneWidget);
    expect(_in('pTwr', '+7.78%'), findsOneWidget);
    expect(_in('pXirr', '1년 미만'), findsOneWidget); // 짧은 기간은 연환산하지 않는다
    expect(_in('fx-USD', '+₩26,000'), findsWidgets); // 가격 효과 (220−200)×1,300
    expect(_in('fx-USD', '+₩22,000'), findsWidgets); // 환율 효과 220×(1,400−1,300)
    expect(_in('fx-USD', '+₩48,000'), findsWidgets); // 원화 평가 손익
    expect(find.byKey(const Key('monthlyTable')), findsOneWidget);
    expect(find.byKey(const Key('valueChart')), findsOneWidget);
    expect(_in('reliability', '없음 — 시작일부터'), findsOneWidget);
    // 차트 탭 → 그날 값 표시
    await t.tapAt(t.getBottomRight(find.byKey(const Key('valueChart'))) - const Offset(80, 40));
    await t.pump();
    expect(find.byKey(const Key('chartTooltip')), findsOneWidget);
  });

  testWidgets('시세·환율 없음: TWR·XIRR·외화 분해를 0 이 아니라 "계산 불가/미확인"으로', (t) async {
    await _open(t, priced: false);
    expect(_in('pTwr', '계산 불가'), findsOneWidget);
    expect(_in('pXirr', '미확인'), findsOneWidget);
    expect(_in('pTwr', '0.00%'), findsNothing);
    expect(_in('fx-USD', '시세 미확인'), findsOneWidget);
    expect(_in('fx-USD', '계산 불가'), findsWidgets);
    expect(_in('reliability', '가격 없음'), findsOneWidget);
    expect(_in('reliability', '시세 미확인'), findsOneWidget);
  });

  testWidgets('휴대폰 폭(390)에서도 넘침 없이 표시', (t) async {
    await _open(t, priced: true, size: const Size(390, 5000));
    expect(_in('pTwr', '+7.78%'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('API 오류가 아닌 실패(응답 해석·계산 예외)도 무한 로딩 대신 오류 카드 + 다시 시도', (t) async {
    final reqs = await _open(t, priced: true, brokenHistory: true);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('historyError')), findsOneWidget);
    expect(find.text('성과 계산 오류'), findsOneWidget);
    await t.tap(find.text('다시 시도'));
    await t.pumpAndSettle();
    expect(reqs.where((r) => r.url.path == '/history'), hasLength(2));
  });
}
