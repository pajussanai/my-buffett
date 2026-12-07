// 실제 입력 전 종합 점검(가짜 서버, 상태 유지): 자산 등록(가상자산) → 분석 반영, 거래가 있는 계좌 삭제 거부,
// 목표 비중(0% 허용·합계 100% 검증) 저장 → 재조회 → 투자 분석·월간 계획 같은 값, 계좌별 구성·보유 계좌, 반복 매수·매도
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
const _acc2 = '44444444-4444-4444-8444-444444444444';
const _sam = '22222222-2222-4222-8222-222222222222';

String _ym(int addMonths) {
  final n = DateTime.now();
  final d = DateTime(n.year, n.month + addMonths, 1);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-01';
}

String _daysAgo(int days) {
  final d = DateTime.now().subtract(Duration(days: days));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Map<String, Object?> _txn(String id, String type, int ago, {String? asset, String? q, String? p, String? g, String fee = '0', String tax = '0'}) => {
      'id': id, 'account_id': _acc, 'asset_id': asset, 'txn_type': type, 'trade_date': _daysAgo(ago), 'quantity': q, 'price': p, 'gross_amount': g,
      'currency': 'KRW', 'fee': fee, 'tax': tax, 'fx_rate_kind': 'none', 'created_at': '2026-11-0${(40 - ago) % 9 + 1} 01:00:00+00',
    };

class _Server {
  final List<http.Request> requests = [];
  final accounts = <Map<String, Object?>>[
    {'id': _acc, 'name': '키움 일반', 'institution': '키움증권', 'account_type': 'brokerage', 'base_currency': 'KRW', 'fractional_allowed': false, 'is_active': true, 'memo': null},
    {'id': _acc2, 'name': '업비트', 'institution': '업비트', 'account_type': 'crypto_exchange', 'base_currency': 'KRW', 'fractional_allowed': true, 'is_active': true, 'memo': null},
  ];
  final assets = <Map<String, Object?>>[
    {'id': _sam, 'name': '삼성전자', 'symbol': '005930', 'currency': 'KRW', 'asset_class': 'kr_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
  ];
  // 반복 매수·매도: 300만 입금 → 10주@100,000(1,000) → 10주@120,000(1,200) → 5주 매도@130,000(650·1,000) → 5주@110,000
  final txns = <Map<String, Object?>>[
    _txn('t1', 'deposit', 30, g: '3000000'),
    _txn('t2', 'buy', 29, asset: _sam, q: '10', p: '100000', fee: '1000'),
    _txn('t3', 'buy', 28, asset: _sam, q: '10', p: '120000', fee: '1200'),
    _txn('t4', 'sell', 27, asset: _sam, q: '5', p: '130000', fee: '650', tax: '1000'),
    _txn('t5', 'buy', 26, asset: _sam, q: '5', p: '110000'),
  ];
  final prices = <Map<String, Object?>>[
    {'asset_id': _sam, 'price_date': _daysAgo(1), 'close': '100000', 'currency': 'KRW', 'source_id': 'manual'},
  ];
  List<Map<String, Object?>> targets = [
    {'effective_month': _ym(0), 'asset_class': 'kr_stock', 'target_weight': '0.600000', 'max_weight': null},
    {'effective_month': _ym(0), 'asset_class': 'cash_equivalent', 'target_weight': '0.400000', 'max_weight': null},
  ];

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

  late final client = MockClient((r) async {
    requests.add(r);
    final path = r.url.path;
    final body = r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body) as Map<String, dynamic>;
    if (r.method == 'GET' && path == '/auth/me') return _json({'uid': 'uid-A', 'status': 'active'});
    if (r.method == 'GET' && path == '/portfolio') {
      return _json({'accounts': accounts, 'assets': assets, 'txns': txns, 'prices': prices, 'fx': [], 'txns_truncated': false});
    }
    if (r.method == 'GET' && path == '/settings') {
      return _json({
        'month': _ym(1),
        'budget': {'effective_month': _ym(0), 'monthly_salary': '4000000', 'monthly_budget': '1000000', 'currency': 'KRW'},
        'budget_history': [],
        'targets': targets,
        'risk': {'effective_month': _ym(0), 'min_cash_weight': '0.100000', 'max_cash_weight': '0.500000', 'max_single_asset_weight': '0.900000', 'stale_price_days': 7, 'cash_ratio_by_stance': {'default': '0.1'}},
      });
    }
    if (r.method == 'GET' && path == '/plans') return _json({'items': [], 'plan_items': []});
    if (r.method == 'POST' && path == '/assets') {
      final a = {...body, 'id': '55555555-5555-4555-8555-555555555555'};
      assets.add(a);
      return _json({'item': a}, 201);
    }
    if (r.method == 'DELETE' && path == '/accounts/$_acc') {
      // 실제 DB: 거래(삭제 표시 포함)가 있는 계좌는 on delete restrict → 409 in_use
      return _json({'error': 'conflict', 'field': 'in_use'}, 409);
    }
    if (r.method == 'PUT' && path == '/settings/targets') {
      targets = [
        for (final i in (body['items'] as List).cast<Map<String, dynamic>>())
          {'effective_month': '${body['effective_month']}-01', 'asset_class': i['asset_class'], 'target_weight': i['target_weight'], 'max_weight': i['max_weight']},
      ];
      return _json({'items': targets});
    }
    if (r.method == 'PUT' && path == '/settings/risk') return _json({'item': body});
    return _json({'error': 'not_found'}, 404);
  });

  List<http.Request> get writes => requests.where((r) => r.method != 'GET').toList();
}

Future<void> _go(WidgetTester t, String key, String label) async {
  if (t.view.physicalSize.width < 960) {
    await t.tap(find.byIcon(Icons.menu));
    await t.pumpAndSettle();
    await t.tap(find.byKey(Key('menu-$key')));
  } else {
    await t.tap(find.text(label).first);
  }
  await t.pumpAndSettle();
}

Future<_Server> _open(WidgetTester t, {Size size = const Size(1280, 3200)}) async {
  final server = _Server();
  final auth = FakeAuth(user: FakeAuth.userA);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const config = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');
  await t.pumpWidget(MyBuffettApp(config: config, auth: auth, api: ApiClient(baseUrl: config.apiBaseUrl, auth: auth, httpClient: server.client)));
  await t.pumpAndSettle();
  return server;
}

Finder _in(String key, String text) => find.descendant(of: find.byKey(Key(key)), matching: find.textContaining(text), matchRoot: true);

void main() {
  testWidgets('반복 매수·매도: 대시보드와 투자 분석이 같은 총자산·평가액, 평균 단가·실현 손익 구분, 계좌별 구성·보유 계좌', (t) async {
    final s = await _open(t);
    // 원가 2,201,650(20주, 평균 110,082.5), 평가 200만(−201,650), 현금 896,150, 실현 +97,800
    expect(_in('mTotal', '₩2,896,150'), findsOneWidget);
    expect(_in('mUnrealized', '−₩201,650'), findsOneWidget);
    await _go(t, 'analysis', '투자 분석');
    expect(_in('aTotal', '₩2,896,150'), findsOneWidget);
    expect(_in('aPnl', '−₩201,650'), findsOneWidget);
    expect(_in('holding-$_sam', '₩110,083'), findsOneWidget, reason: '평균 단가(원 단위 반올림 표시)');
    expect(_in('holding-$_sam', '키움 일반'), findsOneWidget, reason: '보유 계좌');
    expect(_in('acct-$_acc', '₩2,896,150'), findsOneWidget);
    expect(_in('acct-$_acc', '현금 ₩896,150'), findsOneWidget);
    expect(_in('acct-$_acc2', '보유 0개'), findsOneWidget);
    expect(s.writes, isEmpty);
  });

  testWidgets('자산 등록(가상자산): POST /assets 에 자산 유형·소수 자릿수, 사용자 식별자 없음, 시세 전에는 분석에 나오지 않음', (t) async {
    final s = await _open(t);
    await _go(t, 'portfolio', '포트폴리오');
    await t.tap(find.text('자산'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('addAsset')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('assetClass')));
    await t.pumpAndSettle();
    await t.tap(find.text('암호화폐').last);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('assetName')), '비트코인');
    await t.enterText(find.byKey(const Key('assetSymbol')), 'BTC');
    await t.tap(find.byKey(const Key('formSave')));
    await t.pumpAndSettle();
    final post = s.writes.single;
    expect('${post.method} ${post.url.path}', 'POST /assets');
    final b = jsonDecode(post.body) as Map<String, dynamic>;
    expect([b['asset_class'], b['quantity_decimals'], b['name'], b['symbol']], ['crypto', 8, '비트코인', 'BTC']);
    expect(b.containsKey('user_id') || b.containsKey('uid'), isFalse);
    expect(find.text('비트코인'), findsOneWidget, reason: '저장 후 다시 불러와 목록에 표시');
    await _go(t, 'analysis', '투자 분석');
    expect(find.byKey(const Key('holding-55555555-5555-4555-8555-555555555555')), findsNothing, reason: '보유 수량 0 → 자산별 성과에 없음');
  });

  testWidgets('거래가 있는 계좌 삭제: 서버가 거부(409 in_use) → 사유와 대안 안내, 데이터 그대로', (t) async {
    final s = await _open(t);
    await _go(t, 'portfolio', '포트폴리오');
    await t.tap(find.text('계좌'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('account-$_acc')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('formDelete')));
    await t.pumpAndSettle();
    expect(find.textContaining('삭제한 거래 포함'), findsOneWidget, reason: '삭제 전 확인 문구');
    await t.tap(find.byKey(const Key('confirmOk')));
    await t.pumpAndSettle();
    expect(s.writes.map((r) => '${r.method} ${r.url.path}'), ['DELETE /accounts/$_acc']);
    expect(find.textContaining('거래 기록이 있어 삭제할 수 없어요'), findsOneWidget);
    expect(find.textContaining('사용 안 함'), findsWidgets);
  });

  testWidgets('목표 비중: 합계 100% 아니면 저장 불가, 0% 허용, 저장 → 재조회 → 투자 분석·월간 계획에 같은 목표', (t) async {
    final s = await _open(t);
    await _go(t, 'plan', '월간 투자 계획');
    await t.tap(find.text('투자 설정'));
    await t.pumpAndSettle();
    // 국내 60 / 현금 40 에서 국내 50 으로 → 합계 90% → 저장 비활성 + 안내
    await t.enterText(find.byKey(const Key('target-kr_stock')), '50');
    await t.pumpAndSettle();
    expect(_in('targetsSum', '90.00%'), findsOneWidget);
    expect(find.textContaining('합이 100%가 아니에요'), findsWidgets);
    expect(t.widget<FilledButton>(find.byKey(const Key('saveTargets'))).onPressed, isNull);
    // ETF 10% 로 합계 100%, 나머지 0% 그대로 허용
    await t.enterText(find.byKey(const Key('target-etf')), '10');
    await t.pumpAndSettle();
    expect(_in('targetsSum', '100.00%'), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('saveTargets')));
    await t.tap(find.byKey(const Key('saveTargets')));
    await t.pumpAndSettle();
    expect(s.writes.map((r) => '${r.method} ${r.url.path}'), ['PUT /settings/targets', 'PUT /settings/risk']);
    final items = ((jsonDecode(s.writes.first.body) as Map)['items'] as List).cast<Map>();
    final byClass = {for (final i in items) i['asset_class']: i['target_weight']};
    expect([byClass['kr_stock'], byClass['kr_etf'], byClass['cash_equivalent'], byClass['bond']], ['0.5', '0.1', '0.4', '0']);
    expect(s.requests.where((r) => r.url.path == '/settings').length, greaterThanOrEqualTo(2), reason: '저장 후 다시 불러온다');

    await _go(t, 'analysis', '투자 분석');
    expect(_in('group-kr_stock', '목표 50.0%'), findsOneWidget);
    expect(_in('group-etf', '목표 10.0%'), findsOneWidget);
    expect(find.byKey(const Key('suggestList')), findsOneWidget);
  });

  testWidgets('모바일 폭(390): 투자 분석 계좌별 구성 포함 넘침 없음', (t) async {
    await _open(t, size: const Size(390, 5200));
    await _go(t, 'analysis', '투자 분석');
    expect(t.takeException(), isNull);
    expect(find.byKey(const Key('accountsCard')), findsOneWidget);
    expect(find.byKey(const Key('holdingsList')), findsOneWidget);
  });
}
