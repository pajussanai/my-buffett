// 투자 분석·설정 화면 월급/예산(가짜 서버): 설정 화면 미설정·0원·저장·실패, 월간 계획과 같은 값,
// 투자 분석 정상·빈 포트폴리오·시세 미확인·환율 미확인·설정 미입력·예산 초과 없음, 모바일 폭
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
const _aapl = '33333333-3333-4333-8333-333333333333';

String _ym(int addMonths) {
  final n = DateTime.now();
  final d = DateTime(n.year, n.month + addMonths, 1);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-01';
}

String _daysAgo(int days) {
  final d = DateTime.now().subtract(Duration(days: days));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

enum _Pf { normal, empty, noPrice, noFx }

Map<String, Object?> _portfolio(_Pf kind) {
  final account = {'id': _acc, 'name': '키움 일반', 'institution': '키움증권', 'account_type': 'brokerage', 'base_currency': 'KRW', 'fractional_allowed': false, 'is_active': true, 'memo': null};
  if (kind == _Pf.empty) return {'accounts': [account], 'assets': [], 'txns': [], 'prices': [], 'fx': [], 'txns_truncated': false};
  return {
    'accounts': [account],
    'assets': [
      {'id': _sam, 'name': '삼성전자', 'symbol': '005930', 'currency': 'KRW', 'asset_class': 'kr_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
      if (kind == _Pf.noFx) {'id': _aapl, 'name': 'Apple', 'symbol': 'AAPL', 'currency': 'USD', 'asset_class': 'global_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
    ],
    'txns': [
      {'id': 't1', 'account_id': _acc, 'txn_type': 'deposit', 'trade_date': _daysAgo(30), 'currency': 'KRW', 'gross_amount': '1000000', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-02 01:00:00+00'},
      {'id': 't2', 'account_id': _acc, 'asset_id': _sam, 'txn_type': 'buy', 'trade_date': _daysAgo(29), 'quantity': '10', 'price': '70000', 'currency': 'KRW', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-03 01:00:00+00'},
      if (kind == _Pf.noFx)
        {'id': 't3', 'account_id': _acc, 'asset_id': _aapl, 'txn_type': 'buy', 'trade_date': _daysAgo(28), 'quantity': '1', 'price': '100', 'currency': 'USD', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-04 01:00:00+00'},
    ],
    'prices': [
      if (kind != _Pf.noPrice) {'asset_id': _sam, 'price_date': _daysAgo(1), 'close': '75000', 'currency': 'KRW', 'source_id': 'manual'},
      if (kind == _Pf.noFx) {'asset_id': _aapl, 'price_date': _daysAgo(1), 'close': '120', 'currency': 'USD', 'source_id': 'manual'},
    ],
    'fx': [],
    'txns_truncated': false,
  };
}

class _Server {
  _Server({required this.configured, this.salary = '4000000', this.pf = _Pf.normal, this.failSave = false});
  final bool configured;
  String? salary;
  String? budget = '1000000';
  final _Pf pf;
  final bool failSave;
  final List<http.Request> requests = [];
  bool budgetSaved = false;

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

  Map<String, Object?> get _settings => {
        'month': _ym(1),
        'budget': configured || budgetSaved ? {'effective_month': _ym(0), 'monthly_salary': salary, 'monthly_budget': budget, 'currency': 'KRW'} : null,
        'budget_history': [],
        'targets': configured
            ? [
                {'effective_month': _ym(0), 'asset_class': 'kr_stock', 'target_weight': '0.600000', 'max_weight': null},
                {'effective_month': _ym(0), 'asset_class': 'cash_equivalent', 'target_weight': '0.400000', 'max_weight': null},
              ]
            : [],
        'risk': configured
            ? {
                'effective_month': _ym(0),
                'min_cash_weight': '0.100000',
                'max_cash_weight': '0.500000',
                'max_single_asset_weight': '0.900000',
                'max_crypto_weight': null,
                'stale_price_days': 7,
                'cash_ratio_by_stance': {'default': '0.1'},
              }
            : null,
      };

  late final client = MockClient((r) async {
    requests.add(r);
    final path = r.url.path;
    if (r.method == 'GET' && path == '/auth/me') return _json({'uid': 'uid-A', 'status': 'active'});
    if (r.method == 'GET' && path == '/portfolio') return _json(_portfolio(pf));
    if (r.method == 'GET' && path == '/settings') return _json(_settings);
    if (r.method == 'GET' && path == '/plans') return _json({'items': [], 'plan_items': []});
    if (r.method == 'PUT' && path == '/settings/budget') {
      if (failSave) return _json({'error': 'db_unavailable'}, 503);
      final b = jsonDecode(r.body) as Map<String, dynamic>;
      salary = b['monthly_salary'] as String?;
      budget = b['monthly_budget'] as String?;
      budgetSaved = true;
      return _json({'item': b});
    }
    return _json({'error': 'not_found'}, 404);
  });

  List<http.Request> get writes => requests.where((r) => r.method != 'GET').toList();
}

Future<void> _go(WidgetTester t, String menuKey, String label) async {
  if (t.view.physicalSize.width < 960) {
    await t.tap(find.byIcon(Icons.menu));
    await t.pumpAndSettle();
    await t.tap(find.byKey(Key('menu-$menuKey')));
  } else {
    await t.tap(find.text(label).first);
  }
  await t.pumpAndSettle();
}

Future<_Server> _open(WidgetTester t, _Server server, {required String menu, required String label, Size size = const Size(1280, 3000)}) async {
  final auth = FakeAuth(user: FakeAuth.userA);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const config = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');
  await t.pumpWidget(MyBuffettApp(config: config, auth: auth, api: ApiClient(baseUrl: config.apiBaseUrl, auth: auth, httpClient: server.client)));
  await t.pumpAndSettle();
  await _go(t, menu, label);
  return server;
}

Finder _in(String key, String text) => find.descendant(of: find.byKey(Key(key)), matching: find.textContaining(text), matchRoot: true);

void main() {
  group('설정 화면 월급·월 투자 예산', () {
    testWidgets('저장된 값이 없으면 "미설정", 투자 비율은 "계산 불가"', (t) async {
      await _open(t, _Server(configured: false), menu: 'settings', label: '설정');
      expect(_in('sumSalary', '미설정'), findsOneWidget);
      expect(_in('sumBudget', '미설정'), findsOneWidget);
      expect(_in('sumRatio', '계산 불가'), findsOneWidget);
    });

    testWidgets('저장된 값 표시(월급·예산·비율) — 월간 투자 계획과 같은 /settings 값', (t) async {
      final s = await _open(t, _Server(configured: true), menu: 'settings', label: '설정');
      expect(_in('sumSalary', '₩4,000,000'), findsOneWidget);
      expect(_in('sumBudget', '₩1,000,000'), findsOneWidget);
      expect(_in('sumRatio', '25.0%'), findsOneWidget);
      expect(s.requests.where((r) => r.url.path == '/settings'), hasLength(1));
      expect(s.writes, isEmpty, reason: '불러오기만으로 설정을 바꾸지 않는다');
    });

    testWidgets('실제 0원 월급은 ₩0(미설정과 구분), 비율은 계산하지 않는다', (t) async {
      await _open(t, _Server(configured: true, salary: '0'), menu: 'settings', label: '설정');
      expect(_in('sumSalary', '₩0'), findsOneWidget);
      expect(_in('sumSalary', '미설정'), findsNothing);
      expect(_in('sumRatio', '계산 불가'), findsOneWidget);
      expect(_in('sumRatio', '0원'), findsOneWidget);
    });

    testWidgets('수정·저장 → 기존 API(PUT /settings/budget) 한 번, 설정 화면과 월간 계획에 같은 값', (t) async {
      final s = await _open(t, _Server(configured: true), menu: 'settings', label: '설정');
      await t.tap(find.byKey(const Key('editBudget')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('budgetField')), '1200000');
      await t.tap(find.byKey(const Key('saveBudget')));
      await t.pumpAndSettle();
      final puts = s.writes;
      expect(puts.map((r) => '${r.method} ${r.url.path}'), ['PUT /settings/budget']);
      final body = jsonDecode(puts.single.body) as Map<String, dynamic>;
      expect([body['monthly_salary'], body['monthly_budget'], body['salary_mode']], ['4000000', '1200000', 'fixed']);
      expect(body.containsKey('user_id') || body.containsKey('uid'), isFalse, reason: '본문에 사용자 식별자를 보내지 않는다');
      expect(find.text('월급·월 투자 예산을 저장했어요.'), findsOneWidget);
      expect(_in('sumBudget', '₩1,200,000'), findsOneWidget);
      expect(_in('sumRatio', '30.0%'), findsOneWidget);
      expect(find.byKey(const Key('budgetField')), findsNothing, reason: '저장 후 편집 칸을 닫는다');

      await _go(t, 'plan', '월간 투자 계획');
      expect(find.textContaining('월 예산 ₩1,200,000'), findsWidgets);
      await t.tap(find.text('투자 설정'));
      await t.pumpAndSettle();
      expect(find.textContaining('월급 ₩4,000,000 · 월 예산 ₩1,200,000'), findsOneWidget);
    });

    testWidgets('월급을 비우고 저장하면 미설정(null)로 저장, 0원과 다르다', (t) async {
      final s = await _open(t, _Server(configured: true), menu: 'settings', label: '설정');
      await t.tap(find.byKey(const Key('editBudget')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('salaryField')), '');
      await t.tap(find.byKey(const Key('saveBudget')));
      await t.pumpAndSettle();
      final body = jsonDecode(s.writes.single.body) as Map<String, dynamic>;
      expect(body['monthly_salary'], isNull);
      expect(_in('sumSalary', '미설정'), findsOneWidget);
    });

    testWidgets('예산을 비우면 저장하지 않는다(필수), 숫자가 아니면 오류', (t) async {
      final s = await _open(t, _Server(configured: true), menu: 'settings', label: '설정');
      await t.tap(find.byKey(const Key('editBudget')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('budgetField')), '');
      await t.tap(find.byKey(const Key('saveBudget')));
      await t.pumpAndSettle();
      expect(find.text('입력해 주세요'), findsOneWidget);
      await t.enterText(find.byKey(const Key('budgetField')), '12만');
      await t.tap(find.byKey(const Key('saveBudget')));
      await t.pumpAndSettle();
      expect(find.text('원 단위 숫자만 입력해 주세요'), findsOneWidget);
      expect(s.writes, isEmpty);
    });

    testWidgets('저장 실패는 오류 안내, 화면 값은 그대로', (t) async {
      await _open(t, _Server(configured: true, failSave: true), menu: 'settings', label: '설정');
      await t.tap(find.byKey(const Key('editBudget')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('budgetField')), '1500000');
      await t.tap(find.byKey(const Key('saveBudget')));
      await t.pumpAndSettle();
      expect(find.text('월급·월 투자 예산을 저장했어요.'), findsNothing);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(_in('sumBudget', '₩1,000,000'), findsOneWidget);
      expect(find.byKey(const Key('budgetField')), findsOneWidget, reason: '실패하면 편집 칸을 열어 둔다');
    });
  });

  group('투자 분석', () {
    testWidgets('정상: 전체 자산·배분·자산별 성과·다음 달 제안(Σ매수 + 현금 = 월 예산), 쓰기 요청 없음', (t) async {
      final s = await _open(t, _Server(configured: true), menu: 'analysis', label: '투자 분석');
      expect(find.text('아직 준비 중인 메뉴예요'), findsNothing);
      // 입금 100만 · 삼성 10주@70,000 → 평가 75만(+5만) · 현금 30만 → 총 105만
      expect(_in('aTotal', '₩1,050,000'), findsOneWidget);
      expect(_in('aInvested', '₩1,000,000'), findsOneWidget);
      expect(_in('aPnl', '+₩50,000'), findsOneWidget);
      expect(_in('aReturn', '+5.00%'), findsOneWidget);
      expect(_in('aCash', '예수금 ₩300,000 + 예금·현금성 ₩0'), findsOneWidget);
      expect(find.textContaining('시세 기준일'), findsWidgets);

      expect(_in('group-kr_stock', '71.4%'), findsOneWidget); // 75만 ÷ 105만
      expect(_in('group-kr_stock', '목표 60.0%'), findsOneWidget);
      expect(_in('group-cash', '28.6%'), findsOneWidget);
      expect(_in('groupSum', '100.0%'), findsOneWidget);

      expect(_in('holding-$_sam', '₩750,000'), findsOneWidget);
      expect(_in('holding-$_sam', '₩70,000'), findsOneWidget); // 평균 매입 단가
      expect(_in('holding-$_sam', '+7.14%'), findsOneWidget);

      // 투자 후 총액 205만 → 국내 목표 60% = 123만, 부족 48만 → 1주 75,000 × 6 = 45만. 현금 = 100만 − 45만
      expect(_in('sBudget', '₩1,000,000'), findsOneWidget);
      expect(_in('sBuy', '₩450,000'), findsOneWidget);
      expect(_in('sCash', '₩550,000'), findsOneWidget);
      expect(find.byKey(const Key('suggest-buy-$_sam')), findsOneWidget);
      expect(_in('suggest-buy-$_sam', '자산군 현재'), findsOneWidget);
      expect(find.byKey(const Key('suggest-cash-cash')), findsOneWidget);
      expect(find.textContaining('월급 ₩4,000,000의 25.0%'), findsOneWidget);
      expect(find.byKey(const Key('suggestDisclaimer')), findsOneWidget);
      expect(s.writes, isEmpty, reason: '분석·제안은 저장·거래를 만들지 않는다');
    });

    testWidgets('빈 포트폴리오는 정상 안내 화면', (t) async {
      await _open(t, _Server(configured: true, pf: _Pf.empty), menu: 'analysis', label: '투자 분석');
      expect(find.byKey(const Key('analysisEmpty')), findsOneWidget);
      expect(find.byKey(const Key('suggestList')), findsNothing);
    });

    testWidgets('시세 미확인: 평가 제외 표시, 임의 현재가 없음, 누적 수익률 계산 불가', (t) async {
      await _open(t, _Server(configured: true, pf: _Pf.noPrice), menu: 'analysis', label: '투자 분석');
      expect(_in('holding-$_sam', '시세 미확인'), findsOneWidget);
      expect(_in('holding-$_sam', '₩750,000'), findsNothing);
      expect(_in('aReturn', '계산 불가'), findsOneWidget);
      expect(_in('analysisDataNotice', '평가액·비중 계산에서 제외'), findsOneWidget);
      expect(_in('groupExcluded', '국내 주식 1개'), findsOneWidget);
      expect(find.byKey(const Key('suggest-holdOff-$_sam')), findsOneWidget);
    });

    testWidgets('환율 미확인: 외화 자산은 "환율 미확인", 원화 평가에 넣지 않는다', (t) async {
      await _open(t, _Server(configured: true, pf: _Pf.noFx), menu: 'analysis', label: '투자 분석');
      expect(_in('holding-$_aapl', '환율 미확인'), findsOneWidget);
      expect(find.textContaining('USD 환율 미확인'), findsWidgets);
      expect(_in('aReturn', '계산 불가'), findsOneWidget);
    });

    testWidgets('설정 미입력: 제안을 만들지 않고 부족한 설정을 안내(값 가정 없음)', (t) async {
      final s = await _open(t, _Server(configured: false), menu: 'analysis', label: '투자 분석');
      expect(find.byKey(const Key('suggestMissing')), findsOneWidget);
      expect(_in('suggestMissing', '월 투자 예산'), findsOneWidget);
      expect(find.byKey(const Key('suggestList')), findsNothing);
      expect(find.byKey(const Key('noTargets')), findsOneWidget);
      expect(s.writes, isEmpty);
    });

    testWidgets('모바일 폭(390): 카드 목록으로 표시, 넘침 없음', (t) async {
      await _open(t, _Server(configured: true), menu: 'analysis', label: '투자 분석', size: const Size(390, 4000));
      expect(t.takeException(), isNull);
      expect(find.byKey(const Key('holdingsList')), findsOneWidget);
      expect(find.byKey(const Key('holdingsTable')), findsNothing);
      expect(_in('holding-$_sam', '₩750,000'), findsOneWidget);
      expect(find.byKey(const Key('suggest-buy-$_sam')), findsOneWidget);
    });

    testWidgets('모바일 폭(390) 설정 화면: 월급·예산 카드와 편집 칸 넘침 없음', (t) async {
      await _open(t, _Server(configured: true), menu: 'settings', label: '설정', size: const Size(390, 3000));
      await t.tap(find.byKey(const Key('editBudget')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byKey(const Key('budgetField')), findsOneWidget);
    });
  });
}
