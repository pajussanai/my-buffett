// 포트폴리오 화면 흐름(가짜 서버): 대시보드 계산값, 계좌 등록 요청, 거래 입력 검증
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

Map<String, Object?> _bundle({bool withUnpriced = false}) => {
      'accounts': [
        {'id': _acc, 'name': '키움 일반', 'institution': '키움증권', 'account_type': 'brokerage', 'base_currency': 'KRW', 'fractional_allowed': false, 'is_active': true, 'memo': null},
      ],
      'assets': [
        {'id': _sam, 'name': '삼성전자', 'symbol': '005930', 'exchange': 'KRX', 'currency': 'KRW', 'asset_class': 'kr_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {'country': 'KR'}},
        if (withUnpriced)
          {'id': _aapl, 'name': 'Apple', 'symbol': 'AAPL', 'exchange': 'NASDAQ', 'currency': 'USD', 'asset_class': 'global_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}},
      ],
      'txns': [
        {'id': 't1', 'account_id': _acc, 'asset_id': null, 'txn_type': 'deposit', 'trade_date': '2026-11-02', 'currency': 'KRW', 'gross_amount': '1000000', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-02 01:00:00+00'},
        {'id': 't2', 'account_id': _acc, 'asset_id': _sam, 'txn_type': 'buy', 'trade_date': '2026-11-03', 'quantity': '10', 'price': '70000', 'currency': 'KRW', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-03 01:00:00+00'},
        if (withUnpriced)
          {'id': 't3', 'account_id': _acc, 'asset_id': _aapl, 'txn_type': 'opening_balance', 'trade_date': '2026-11-01', 'quantity': '1', 'price': '200', 'currency': 'USD', 'fee': '0', 'tax': '0', 'fx_rate': '1300', 'fx_rate_kind': 'actual', 'created_at': '2026-11-01 01:00:00+00'},
      ],
      'prices': [
        {'asset_id': _sam, 'price_date': '2026-11-28', 'close': '75000', 'currency': 'KRW', 'source_id': 'manual'},
      ],
      'fx': [],
      'txns_truncated': false,
    };

class _Server {
  _Server({this.withUnpriced = false});
  final bool withUnpriced;
  final List<http.Request> requests = [];
  // 실제 Workers 처럼 UTF-8 JSON 으로 응답(한글 포함)
  static http.Response _json(Object body, int status) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

  late final client = MockClient((r) async {
    requests.add(r);
    if (r.method == 'GET' && r.url.path == '/portfolio') return _json(_bundle(withUnpriced: withUnpriced), 200);
    if (r.method == 'GET' && r.url.path == '/auth/me') return _json({'uid': 'uid-A'}, 200);
    if (r.method == 'POST') return _json({'item': {'id': 'new'}}, 201);
    return _json({'error': 'not_found'}, 404);
  });
}

Future<_Server> _pump(WidgetTester t, {bool withUnpriced = false, Size size = const Size(1280, 1000)}) async {
  final server = _Server(withUnpriced: withUnpriced);
  final auth = FakeAuth(user: FakeAuth.userA);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const config = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');
  await t.pumpWidget(MyBuffettApp(
    config: config,
    auth: auth,
    api: ApiClient(baseUrl: config.apiBaseUrl, auth: auth, httpClient: server.client),
  ));
  await t.pumpAndSettle();
  return server;
}

void main() {
  testWidgets('대시보드: 총자산·총투자금·평가손익·누적 수익률·비중을 계산해 표시(GET /portfolio 1회)', (t) async {
    final s = await _pump(t);
    expect(s.requests.where((r) => r.url.path == '/portfolio'), hasLength(1));
    expect(find.descendant(of: find.byKey(const Key('mTotal')), matching: find.text('₩1,050,000')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('mInvested')), matching: find.text('₩1,000,000')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('mUnrealized')), matching: find.text('+₩50,000')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('mReturn')), matching: find.text('+5.00%')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('allocation')), matching: find.text('국내 주식')), findsOneWidget);
    expect(find.text('삼성전자'), findsWidgets);
    // 데이터 기준일: 고정 문구가 아니라 보유 자산 평가에 쓰인 가격 날짜(직접 입력 11-28)
    expect(find.textContaining('데이터 기준일 2026.11.28(보유 자산 최신 시세)'), findsOneWidget);
    expect(find.textContaining('아직 수집한 데이터가 없어요'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('시세가 없는 자산은 평가액을 만들지 않음: "시세 미확인", 누적 수익률 "계산 불가", 확인 필요 항목 표시', (t) async {
    await _pump(t, withUnpriced: true);
    expect(find.descendant(of: find.byKey(const Key('mReturn')), matching: find.text('계산 불가')), findsOneWidget);
    expect(find.byKey(const Key('issues')), findsOneWidget);
    expect(find.text('시세 미확인'), findsOneWidget);
    // 가격 없는 자산은 날짜를 만들지 않고 따로 센다(기준일은 가격이 있는 삼성전자 것만)
    expect(find.textContaining('데이터 기준일 2026.11.28(보유 자산 최신 시세)'), findsOneWidget);
    expect(find.textContaining('시세 미확인 1개(평가 제외)'), findsOneWidget);
  });

  testWidgets('포트폴리오 > 계좌 등록: POST /accounts 본문에 user_id 없음, 저장 후 다시 불러옴', (t) async {
    final s = await _pump(t);
    await t.tap(find.text('포트폴리오').first);
    await t.pumpAndSettle();
    await t.tap(find.text('계좌'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('addAccount')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('formSave')));
    await t.pumpAndSettle();
    expect(find.text('입력해 주세요'), findsWidgets, reason: '빈 이름·기관은 저장하지 않음');
    expect(s.requests.where((r) => r.method == 'POST'), isEmpty);
    await t.enterText(find.byKey(const Key('accountName')), 'ISA');
    await t.enterText(find.byKey(const Key('accountInstitution')), '미래에셋');
    await t.tap(find.byKey(const Key('formSave')));
    await t.pumpAndSettle();
    final post = s.requests.singleWhere((r) => r.method == 'POST');
    expect(post.url.path, '/accounts');
    final body = jsonDecode(post.body) as Map<String, dynamic>;
    expect(body['name'], 'ISA');
    expect(body['institution'], '미래에셋');
    expect(body.containsKey('user_id'), isFalse);
    expect(post.headers['authorization'], 'Bearer test-id-token-1');
    expect(s.requests.where((r) => r.url.path == '/portfolio'), hasLength(2), reason: '저장 후 다시 불러옴');
  });

  testWidgets('거래 입력: 보유보다 많이 매도하면 저장하지 않음, 외화는 환율 필수, 정상 매수는 POST /txns', (t) async {
    final s = await _pump(t);
    await t.tap(find.text('투자 내역').first);
    await t.pumpAndSettle();
    expect(find.text('매수 · 삼성전자'), findsOneWidget);
    await t.tap(find.byKey(const Key('addTxn')));
    await t.pumpAndSettle();
    // 유형: 매도
    await t.tap(find.byKey(const Key('txnType')));
    await t.pumpAndSettle();
    await t.tap(find.text('매도').last);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('txnAsset')));
    await t.pumpAndSettle();
    await t.tap(find.text('삼성전자 (005930)').last);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('txnQty')), '20');
    await t.enterText(find.byKey(const Key('txnPrice')), '80000');
    await t.tap(find.byKey(const Key('txnSave')));
    await t.pumpAndSettle();
    expect(find.text('보유 수량(10)보다 많아요'), findsOneWidget);
    expect(s.requests.where((r) => r.method == 'POST'), isEmpty);
    // 외화로 바꾸면 환율 칸이 필수
    await t.enterText(find.byKey(const Key('txnQty')), '5');
    await t.tap(find.byKey(const Key('txnCurrency')));
    await t.pumpAndSettle();
    await t.tap(find.text('USD').last);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('txnFx')), findsOneWidget);
    await t.tap(find.byKey(const Key('txnSave')));
    await t.pumpAndSettle();
    expect(s.requests.where((r) => r.method == 'POST'), isEmpty, reason: '환율 없으면 저장 안 함');
    // 원화로 되돌려 정상 매도 5주 저장
    await t.tap(find.byKey(const Key('txnCurrency')));
    await t.pumpAndSettle();
    await t.tap(find.text('KRW').last);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('txnSave')));
    await t.pumpAndSettle();
    final post = s.requests.singleWhere((r) => r.method == 'POST');
    expect(post.url.path, '/txns');
    final body = jsonDecode(post.body) as Map<String, dynamic>;
    expect(body['txn_type'], 'sell');
    expect(body['quantity'], '5');
    expect(body['price'], '80000');
    expect(body['asset_id'], _sam);
    expect(body['account_id'], _acc);
    expect(body['fx_rate'], isNull);
    expect(body.containsKey('user_id'), isFalse);
  });

  testWidgets('휴대폰 폭: 대시보드·포트폴리오가 넘침 없이 표시', (t) async {
    await _pump(t, size: const Size(390, 844));
    expect(find.byKey(const Key('mTotal')), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
