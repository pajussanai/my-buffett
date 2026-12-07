// Phase 7-3.2 화면(가짜 서버): 자동 시세가 더 최신이면 평가에 반영·출처 표시, 공용 종목 검색·연결 요청, 연결은 선택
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

class _Server {
  _Server({required this.linked});
  bool linked;
  final List<http.Request> requests = [];
  static http.Response _json(Object b, [int s = 200]) => http.Response(jsonEncode(b), s, headers: {'content-type': 'application/json; charset=utf-8'});

  Map<String, Object?> get _portfolio => {
        'accounts': [
          {'id': _acc, 'name': '키움 일반', 'institution': '키움증권', 'account_type': 'brokerage', 'base_currency': 'KRW', 'fractional_allowed': false, 'is_active': true, 'memo': null},
        ],
        'assets': [
          {'id': _sam, 'name': '삼성전자', 'symbol': '005930', 'exchange': 'KRX', 'currency': 'KRW', 'asset_class': 'kr_stock', 'quantity_decimals': 0, 'is_manual_valuation': false, 'meta': {}, 'instrument_id': linked ? 'KRX:005930' : null},
        ],
        'txns': [
          {'id': 't1', 'account_id': _acc, 'asset_id': _sam, 'txn_type': 'opening_balance', 'trade_date': '2026-11-02', 'quantity': '10', 'price': '70000', 'currency': 'KRW', 'fee': '0', 'tax': '0', 'fx_rate_kind': 'none', 'created_at': '2026-11-02 01:00:00+00'},
        ],
        // 직접 입력은 11-28, 자동 수집은 12-01(더 최신) → 자동 시세로 평가
        'prices': [
          {'asset_id': _sam, 'price_date': '2026-11-28', 'close': '75000', 'currency': 'KRW', 'source_id': 'manual', 'fetched_at': '2026-11-28 01:00:00+00'},
        ],
        'auto_prices': [
          if (linked) {'asset_id': _sam, 'instrument_id': 'KRX:005930', 'price_date': '2026-12-01', 'close': '76000', 'currency': 'KRW', 'source_id': 'datagokr', 'fetched_at': '2026-12-02 05:01:00+00'},
        ],
        'fx': [],
        'txns_truncated': false,
      };

  late final client = MockClient((r) async {
    requests.add(r);
    final p = r.url.path;
    if (r.method == 'GET' && p == '/portfolio') return _json(_portfolio);
    if (r.method == 'GET' && p == '/instruments') {
      return _json({'items': [
        {'id': 'KRX:005930', 'name': '삼성전자', 'kind': 'stock', 'currency': 'KRW', 'source_id': 'datagokr', 'source_symbol': '005930', 'alt_symbols': {}, 'is_active': true},
        {'id': 'KRX:005935', 'name': '삼성전자우', 'kind': 'stock', 'currency': 'KRW', 'source_id': 'datagokr', 'source_symbol': '005935', 'alt_symbols': {}, 'is_active': true},
      ]});
    }
    if (p == '/assets/$_sam/instrument') {
      if (r.method == 'PUT') {
        linked = (jsonDecode(r.body) as Map)['instrument_id'] != null;
        return _json({'asset_id': _sam, 'instrument_id': linked ? 'KRX:005930' : null});
      }
      return _json({'asset_id': _sam, 'instrument_id': linked ? 'KRX:005930' : null, 'instrument': linked
          ? {'id': 'KRX:005930', 'name': '삼성전자', 'kind': 'stock', 'currency': 'KRW', 'source_id': 'datagokr', 'source_symbol': '005930', 'alt_symbols': {}, 'is_active': true}
          : null});
    }
    return _json({'error': 'not_found'}, 404);
  });
}

Future<_Server> _open(WidgetTester t, {required bool linked}) async {
  final s = _Server(linked: linked);
  final auth = FakeAuth(user: FakeAuth.userA);
  t.view.physicalSize = const Size(1280, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const config = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');
  await t.pumpWidget(MyBuffettApp(config: config, auth: auth, api: ApiClient(baseUrl: config.apiBaseUrl, auth: auth, httpClient: s.client)));
  await t.pumpAndSettle();
  return s;
}

Future<void> _openDetail(WidgetTester t) async {
  await t.tap(find.text('포트폴리오').first);
  await t.pumpAndSettle();
  await t.tap(find.byKey(const Key('holding-$_sam')));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('연결된 자산: 더 최신 자동 시세(12-01)로 평가, 출처·수집 시각 표시', (t) async {
    await _open(t, linked: true);
    // 대시보드 총자산 = 10 × 76,000(자동) — 11-28 직접 입력 75,000 이 아님
    expect(find.descendant(of: find.byKey(const Key('mTotal')), matching: find.text('₩760,000')), findsOneWidget);
    await _openDetail(t);
    expect(find.textContaining('자동 수집(공공데이터포털)'), findsOneWidget);
    expect(find.byKey(const Key('linkedInstrument')), findsOneWidget);
    expect(find.textContaining('거래소 KRX · KRW · 주식'), findsOneWidget);
    expect(find.byKey(const Key('unlinkInstrument')), findsOneWidget);
  });

  testWidgets('연결 안 된 자산: 직접 입력 가격 그대로, 검색(같은 통화)·종목 식별정보 표시 → 선택하면 연결 요청', (t) async {
    final s = await _open(t, linked: false);
    expect(find.descendant(of: find.byKey(const Key('mTotal')), matching: find.text('₩750,000')), findsOneWidget);
    await _openDetail(t);
    expect(find.byKey(const Key('notLinked')), findsOneWidget);
    expect(find.textContaining('직접 입력'), findsWidgets);
    await t.tap(find.byKey(const Key('linkInstrument')));
    await t.pumpAndSettle();
    final search = s.requests.lastWhere((r) => r.url.path == '/instruments');
    expect(search.url.queryParameters, {'q': '005930', 'currency': 'KRW'});
    expect(find.text('삼성전자우 · KRX:005935'), findsOneWidget); // 비슷한 이름도 id·거래소로 구분
    await t.tap(find.byKey(const Key('instrument-KRX:005930')));
    await t.pumpAndSettle();
    final put = s.requests.singleWhere((r) => r.method == 'PUT');
    expect(put.url.path, '/assets/$_sam/instrument');
    expect(jsonDecode(put.body), {'instrument_id': 'KRX:005930'});
    expect(find.byKey(const Key('linkedInstrument')), findsOneWidget);
    // 연결 뒤 다시 받은 자동 시세로 평가
    expect(find.textContaining('자동 수집(공공데이터포털)'), findsOneWidget);
  });
}
