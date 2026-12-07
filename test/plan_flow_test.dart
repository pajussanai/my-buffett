// 월간 투자 계획 화면(가짜 서버): 미설정 안내, 배분 계산 표시, 초안 생성 요청, 승인, 승인 후 수정 불가, 모바일 폭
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

String _ym(int addMonths) {
  final n = DateTime.now();
  final d = DateTime(n.year, n.month + addMonths, 1);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-01';
}

Map<String, Object?> _portfolio() => {
      'accounts': [
        {'id': _acc, 'name': '키움 일반', 'institution': '키움증권', 'account_type': 'brokerage', 'base_currency': 'KRW', 'fractional_allowed': false, 'is_active': true, 'memo': null},
      ],
      'assets': [
        {'id': _sam, 'name': '삼성전자', 'symbol': '005930', 'currency': 'KRW', 'asset_class': 'kr_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
      ],
      'txns': [
        {'id': 't1', 'account_id': _acc, 'txn_type': 'deposit', 'trade_date': '2026-11-02', 'currency': 'KRW', 'gross_amount': '1000000', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-02 01:00:00+00'},
        {'id': 't2', 'account_id': _acc, 'asset_id': _sam, 'txn_type': 'buy', 'trade_date': '2026-11-03', 'quantity': '10', 'price': '70000', 'currency': 'KRW', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-03 01:00:00+00'},
      ],
      'prices': [
        {'asset_id': _sam, 'price_date': '2026-11-28', 'close': '75000.000000000000000000', 'currency': 'KRW', 'source_id': 'manual'},
      ],
      'fx': [],
      'txns_truncated': false,
    };

class _Server {
  _Server({required this.configured});
  final bool configured;
  final List<http.Request> requests = [];
  final List<Map<String, dynamic>> plans = [];
  final List<Map<String, dynamic>> items = [];

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

  Map<String, Object?> get _settings => configured
      ? {
          'month': _ym(1),
          'budget': {'effective_month': _ym(0), 'monthly_salary': '4000000', 'monthly_budget': '1000000', 'currency': 'KRW'},
          'budget_history': [],
          'targets': [
            {'effective_month': _ym(0), 'asset_class': 'kr_stock', 'target_weight': '0.600000', 'max_weight': null},
            {'effective_month': _ym(0), 'asset_class': 'cash_equivalent', 'target_weight': '0.400000', 'max_weight': null},
          ],
          'risk': {
            'effective_month': _ym(0),
            'min_cash_weight': '0.100000',
            'max_cash_weight': '0.500000',
            'max_single_asset_weight': '0.900000',
            'max_crypto_weight': null,
            'stale_price_days': 7,
            'cash_ratio_by_stance': {'default': '0.1'},
          },
        }
      : {'month': _ym(1), 'budget': null, 'budget_history': [], 'targets': [], 'risk': null};

  late final client = MockClient((r) async {
    requests.add(r);
    final path = r.url.path;
    if (r.method == 'GET' && path == '/portfolio') return _json(_portfolio());
    if (r.method == 'GET' && path == '/settings') return _json(_settings);
    if (r.method == 'GET' && path == '/plans') return _json({'items': plans, 'plan_items': items});
    if (r.method == 'POST' && path == '/plans') {
      final b = jsonDecode(r.body) as Map<String, dynamic>;
      plans.add({'id': 'p1', 'plan_month': b['plan_month'] + '-01', 'budget': b['budget'], 'status': 'draft', 'params': b['params'], 'cash_reserve': b['cash_reserve'], 'created_at': '2026-12-01 01:00:00+00', 'approved_at': null});
      for (final i in (b['items'] as List).cast<Map<String, dynamic>>()) {
        items.add({...i, 'plan_id': 'p1', 'approved_amount': null});
      }
      return _json({'item': plans.last}, 201);
    }
    if (r.method == 'POST' && path == '/plans/p1/approve') {
      plans.first['status'] = 'approved';
      plans.first['approved_at'] = '2026-12-01 02:00:00+00';
      return _json({'item': plans.first});
    }
    return _json({'error': 'not_found'}, 404);
  });
}

Future<_Server> _open(WidgetTester t, {required bool configured, Size size = const Size(1280, 2400)}) async {
  final server = _Server(configured: configured);
  final auth = FakeAuth(user: FakeAuth.userA);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const config = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');
  await t.pumpWidget(MyBuffettApp(config: config, auth: auth, api: ApiClient(baseUrl: config.apiBaseUrl, auth: auth, httpClient: server.client)));
  await t.pumpAndSettle();
  if (size.width < 960) {
    await t.tap(find.byIcon(Icons.menu));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('menu-plan')));
  } else {
    await t.tap(find.text('월간 투자 계획').first);
  }
  await t.pumpAndSettle();
  return server;
}

Finder _in(String key, String text) => find.descendant(of: find.byKey(Key(key)), matching: find.textContaining(text), matchRoot: true);

void main() {
  testWidgets('설정이 없으면 "미설정" 안내, 투자 설정에는 기본값(미저장)과 합계 100%', (t) async {
    await _open(t, configured: false);
    expect(find.byKey(const Key('settingsMissing')), findsOneWidget);
    expect(find.byKey(const Key('createPlan')), findsNothing);
    await t.tap(find.text('투자 설정').first);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('defaultsNotice')), findsOneWidget);
    expect(_in('targetsSum', '100.00%'), findsOneWidget);
    // 합계를 깨면 저장 버튼이 막히고 이유가 보인다
    await t.enterText(find.byKey(const Key('target-kr_stock')), '30');
    await t.pumpAndSettle();
    expect(_in('targetsSum', '105.00%'), findsOneWidget);
    expect(find.textContaining('합이 100%가 아니에요'), findsOneWidget);
    expect(t.widget<FilledButton>(find.byKey(const Key('saveTargets'))).onPressed, isNull);
  });

  testWidgets('배분 계산 → 초안 생성(합계 = 예산) → 승인 → 승인 후 수정 버튼 없음', (t) async {
    final s = await _open(t, configured: true);
    expect(_in('pBudget', '₩1,000,000'), findsOneWidget);
    expect(_in('pBuy', '₩450,000'), findsOneWidget); // 부족 480,000 → 6주 × 75,000
    expect(_in('pReserve', '₩550,000'), findsOneWidget); // 10% 확보 + 내림·남은 돈
    expect(find.byKey(const Key('groupTable')), findsOneWidget);
    expect(_in('allocAssets', '추가 매수 제안'), findsOneWidget);
    // 승인 전에는 서버에 쓰기 요청이 없다
    expect(s.requests.where((r) => r.method != 'GET'), isEmpty);

    await t.tap(find.byKey(const Key('createPlan')));
    await t.pumpAndSettle();
    final post = s.requests.singleWhere((r) => r.method == 'POST' && r.url.path == '/plans');
    final body = jsonDecode(post.body) as Map<String, dynamic>;
    expect([body['plan_month'], body['budget'], body['cash_reserve'], body['engine_version']], [_ym(1).substring(0, 7), '1000000', '550000', 'alloc-1']);
    final item = (body['items'] as List).single as Map<String, dynamic>;
    expect([item['asset_id'], item['action'], item['recommended_amount']], [_sam, 'increase', '450000']);
    expect(body.containsKey('user_id'), isFalse);
    expect(find.byKey(const Key('status-draft')), findsOneWidget);
    expect(find.byKey(const Key('approvePlan')), findsOneWidget);

    await t.tap(find.byKey(const Key('approvePlan')));
    await t.pumpAndSettle();
    await t.tap(find.text('승인').last); // 확인 대화상자
    await t.pumpAndSettle();
    expect(s.requests.where((r) => r.url.path == '/plans/p1/approve'), hasLength(1));
    expect(find.byKey(const Key('status-approved')), findsOneWidget);
    expect(find.byKey(const Key('editPlan')), findsNothing);
    expect(find.byKey(const Key('approvePlan')), findsNothing);
    expect(find.byKey(const Key('recordExecution')), findsOneWidget);
    // 거래 API 는 한 번도 호출하지 않는다(실행 기록과 거래는 분리)
    expect(s.requests.where((r) => r.url.path.startsWith('/txns')), isEmpty);
  });

  testWidgets('휴대폰 폭(390)에서 계획·설정·지난 계획 넘침 없음', (t) async {
    await _open(t, configured: true, size: const Size(390, 3000));
    expect(_in('pBuy', '₩450,000'), findsOneWidget);
    await t.tap(find.text('투자 설정').first);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('targetsForm')), findsOneWidget);
    await t.tap(find.text('지난 계획').first);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('noPlans')), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
