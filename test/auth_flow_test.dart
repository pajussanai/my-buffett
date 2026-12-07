// 로그인 상태에 따른 화면 분기, 로그인·재설정·로그아웃, 서버 접근 상태 표시(가짜 Firebase·가짜 HTTP)
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:my_buffet/api/api_client.dart';
import 'package:my_buffet/app/app.dart';
import 'package:my_buffet/app/config.dart';
import 'package:my_buffet/auth/auth_service.dart';

import 'support/fake_auth.dart';

const _config = AppConfig(env: 'dev');
const _apiConfig = AppConfig(env: 'dev', apiBaseUrl: 'https://api.example.test');

Future<void> _pump(WidgetTester t, {required AuthService? auth, AppConfig config = _config, ApiClient? api}) async {
  t.view.physicalSize = const Size(1280, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MyBuffettApp(config: config, auth: auth, api: api));
  await t.pumpAndSettle();
}

/// 보호 화면(기존 앱 화면) 표시 여부
Finder get _shell => find.byType(NavigationRail);

class _Recorder {
  final List<http.Request> requests = [];
  http.Response Function(http.Request r) respond = (_) => http.Response('{"uid":"uid-A"}', 200);
  late final client = MockClient((r) async {
    requests.add(r);
    return respond(r);
  });
}

ApiClient _api(FakeAuth auth, _Recorder rec) =>
    ApiClient(baseUrl: _apiConfig.apiBaseUrl, auth: auth, httpClient: rec.client);

Future<void> _openSettings(WidgetTester t) async {
  await t.tap(find.text('설정').first);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Firebase 설정 전(설정값 없음): 안내 화면만, 로그인·앱 화면 없음', (t) async {
    await _pump(t, auth: null);
    expect(find.byKey(const Key('firebaseSetup')), findsOneWidget);
    expect(find.byKey(const Key('loginScreen')), findsNothing);
    expect(_shell, findsNothing);
  });

  testWidgets('실행 환경 설정 오류(APP_ENV·API_BASE_URL): 설정 오류 화면만, 키 이름만 표시, 로그인 화면 없음', (t) async {
    await _pump(t, auth: FakeAuth(user: FakeAuth.userA), config: const AppConfig(env: 'staging', apiBaseUrl: 'http://evil.example'));
    expect(find.byKey(const Key('firebaseSetup')), findsOneWidget);
    expect(find.text('실행 환경 설정 오류'), findsOneWidget);
    final msg = t.widget<Text>(find.byKey(const Key('setupMessage'))).data!;
    expect(msg, contains('APP_ENV'));
    expect(msg, contains('API_BASE_URL'));
    expect(msg, isNot(contains('evil.example')));
    expect(find.byKey(const Key('loginScreen')), findsNothing);
    expect(_shell, findsNothing);
  });

  testWidgets('GitHub Pages 검증 빌드: "검증 환경" 표시, 설정에 배포 위치', (t) async {
    await _pump(t, auth: FakeAuth(user: FakeAuth.userA), config: const AppConfig(env: 'prod', deploy: 'github-pages'));
    expect(find.text('검증 환경'), findsWidgets);
    await _openSettings(t);
    expect(t.widget<Text>(find.byKey(const Key('deployLabel'))).data, 'GitHub Pages 검증');
    expect(t.widget<Text>(find.byKey(const Key('backendStatus'))).data, '연결 전');
  });

  testWidgets('로그인 상태 확인 중에는 대기 화면(보호 화면 없음)', (t) async {
    t.view.physicalSize = const Size(1280, 1000);
    addTearDown(t.view.reset);
    await t.pumpWidget(MyBuffettApp(config: _config, auth: FakeAuth(emitInitial: false)));
    await t.pump();
    expect(find.byKey(const Key('authSplash')), findsOneWidget);
    expect(_shell, findsNothing);
  });

  testWidgets('로그아웃 상태 → 로그인 화면, 회원가입 없음, 보호 화면 없음', (t) async {
    await _pump(t, auth: FakeAuth());
    expect(find.byKey(const Key('loginScreen')), findsOneWidget);
    expect(_shell, findsNothing);
    expect(find.textContaining('회원가입'), findsNothing);
    expect(find.textContaining('가입'), findsNothing);
  });

  testWidgets('빈 입력·잘못된 이메일 → 검증 메시지, 로그인 시도 안 함', (t) async {
    final auth = FakeAuth();
    await _pump(t, auth: auth);
    await t.tap(find.byKey(const Key('loginButton')));
    await t.pumpAndSettle();
    expect(find.text('이메일을 입력해 주세요.'), findsOneWidget);
    expect(find.text('비밀번호를 입력해 주세요.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('loginEmail')), 'not-an-email');
    await t.tap(find.byKey(const Key('loginButton')));
    await t.pumpAndSettle();
    expect(find.text('이메일 형식이 올바르지 않아요.'), findsOneWidget);
    expect(auth.signInCalls, 0);
  });

  testWidgets('틀린 비밀번호 → 오류 표시, 보호 화면에 들어가지 않음, 비밀번호 입력 지움', (t) async {
    final auth = FakeAuth();
    await _pump(t, auth: auth);
    await t.enterText(find.byKey(const Key('loginEmail')), 'me@example.com');
    await t.enterText(find.byKey(const Key('loginPassword')), 'wrong');
    await t.tap(find.byKey(const Key('loginButton')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('loginError')), findsOneWidget);
    expect(find.text('이메일 또는 비밀번호가 올바르지 않아요.'), findsOneWidget);
    expect(_shell, findsNothing);
    final pw = t.widget<EditableText>(find.descendant(of: find.byKey(const Key('loginPassword')), matching: find.byType(EditableText)));
    expect(pw.controller.text, isEmpty);
  });

  testWidgets('비밀번호 표시/숨김 전환', (t) async {
    await _pump(t, auth: FakeAuth());
    EditableText field() =>
        t.widget<EditableText>(find.descendant(of: find.byKey(const Key('loginPassword')), matching: find.byType(EditableText)));
    expect(field().obscureText, isTrue);
    await t.tap(find.byKey(const Key('togglePassword')));
    await t.pump();
    expect(field().obscureText, isFalse);
  });

  testWidgets('올바른 로그인 → 기존 앱 화면으로 진입', (t) async {
    final auth = FakeAuth();
    await _pump(t, auth: auth);
    await t.enterText(find.byKey(const Key('loginEmail')), 'me@example.com');
    await t.enterText(find.byKey(const Key('loginPassword')), 'right-password');
    await t.tap(find.byKey(const Key('loginButton')));
    await t.pumpAndSettle();
    expect(_shell, findsOneWidget);
    expect(find.byKey(const Key('loginScreen')), findsNothing);
  });

  testWidgets('비밀번호 재설정: 이메일 없으면 안내, 있으면 Firebase 재설정 메일 요청(계정 존재 여부를 드러내지 않는 문구)', (t) async {
    final auth = FakeAuth();
    await _pump(t, auth: auth);
    await t.tap(find.byKey(const Key('resetButton')));
    await t.pumpAndSettle();
    expect(find.textContaining('비밀번호 재설정: 이메일을 입력해 주세요.'), findsOneWidget);
    expect(auth.resetEmails, isEmpty);
    await t.enterText(find.byKey(const Key('loginEmail')), ' me@example.com ');
    await t.tap(find.byKey(const Key('resetButton')));
    await t.pumpAndSettle();
    expect(auth.resetEmails, ['me@example.com']);
    expect(find.textContaining('등록된 계정이면'), findsOneWidget);
  });

  testWidgets('설정 > 로그아웃(API 설정됨): POST /auth/logout(Bearer 토큰) → Firebase 로그아웃 → 로그인 화면, 1초 동안 로그인 버튼 비활성', (t) async {
    final auth = FakeAuth(user: FakeAuth.userA);
    final rec = _Recorder()
      ..respond = (r) => r.url.path == '/auth/logout'
          ? http.Response('{"revoked_after":1800000000}', 200)
          : http.Response('{"uid":"uid-A"}', 200);
    await _pump(t, auth: auth, config: _apiConfig, api: _api(auth, rec));
    await _openSettings(t);
    expect(find.byKey(const Key('accountEmail')), findsOneWidget);
    await t.tap(find.byKey(const Key('signOutButton')));
    await t.pump();
    await t.pump();
    final logout = rec.requests.where((r) => r.url.path == '/auth/logout').single;
    expect(logout.method, 'POST');
    expect(logout.headers['authorization'], 'Bearer test-id-token-1');
    expect(logout.body, isEmpty, reason: '본문에 user_id 를 보내지 않음');
    expect(auth.signOutCalls, 1);
    expect(find.byKey(const Key('loginScreen')), findsOneWidget);
    expect(_shell, findsNothing);
    expect(t.widget<FilledButton>(find.byKey(const Key('loginButton'))).onPressed, isNull, reason: '로그아웃 직후 1초');
    await t.pump(const Duration(milliseconds: 1100));
    expect(t.widget<FilledButton>(find.byKey(const Key('loginButton'))).onPressed, isNotNull);
  });

  testWidgets('로그아웃 중 서버 폐기 실패 → 이 기기에서는 로그아웃하고 안내 표시', (t) async {
    final auth = FakeAuth(user: FakeAuth.userA);
    final rec = _Recorder()
      ..respond = (r) => r.url.path == '/auth/logout'
          ? http.Response('{"error":"db_unavailable"}', 503)
          : http.Response('{"uid":"uid-A"}', 200);
    await _pump(t, auth: auth, config: _apiConfig, api: _api(auth, rec));
    await _openSettings(t);
    await t.tap(find.byKey(const Key('signOutButton')));
    await t.pumpAndSettle();
    expect(auth.signOutCalls, 1);
    expect(find.byKey(const Key('loginInfo')), findsOneWidget);
    expect(find.textContaining('서버의 세션 폐기는 실패했어요'), findsOneWidget);
  });

  testWidgets('API 미설정이면 서버를 호출하지 않고 "연결 전", 로그아웃은 Firebase 만', (t) async {
    final auth = FakeAuth(user: FakeAuth.userA);
    final rec = _Recorder();
    await _pump(t, auth: auth, api: ApiClient(baseUrl: '', auth: auth, httpClient: rec.client));
    await _openSettings(t);
    expect(find.descendant(of: find.byKey(const Key('serverAccessStatus')), matching: find.text('연결 전'), matchRoot: true), findsOneWidget);
    expect(find.byKey(const Key('revokeOthersButton')), findsNothing);
    await t.tap(find.byKey(const Key('signOutButton')));
    await t.pumpAndSettle();
    expect(rec.requests, isEmpty);
    expect(auth.signOutCalls, 1);
    expect(find.byKey(const Key('loginScreen')), findsOneWidget);
  });

  for (final (name, status, body, label) in [
    ('허용', 200, {'uid': 'uid-A'}, '허용됨'),
    ('허용 목록 밖 UID', 403, {'error': 'not_allowed'}, '허용 안 됨'),
    ('DB 미등록', 403, {'error': 'account_unavailable'}, '미등록'),
    ('세션 폐기', 401, {'error': 'session_revoked'}, '세션 만료'),
    ('서버 오류', 500, {'error': 'server_misconfigured'}, '서버 오류'),
  ]) {
    testWidgets('설정 > 데이터 접근 상태: $name → "$label"(GET /auth/me 에 Bearer 토큰)', (t) async {
      final auth = FakeAuth(user: FakeAuth.userA);
      final rec = _Recorder()..respond = (_) => http.Response(jsonEncode(body), status);
      await _pump(t, auth: auth, config: _apiConfig, api: _api(auth, rec));
      await _openSettings(t);
      expect(find.descendant(of: find.byKey(const Key('serverAccessStatus')), matching: find.text(label), matchRoot: true), findsOneWidget);
      final me = rec.requests.firstWhere((r) => r.url.path == '/auth/me');
      expect(me.method, 'GET');
      expect(me.headers['authorization'], 'Bearer test-id-token-1');
    });
  }

  testWidgets('다른 기기 로그아웃: POST /auth/revoke-others, 결과 안내', (t) async {
    final auth = FakeAuth(user: FakeAuth.userA);
    final rec = _Recorder()
      ..respond = (r) => r.url.path == '/auth/revoke-others'
          ? http.Response('{"revoked_after":1799999999}', 200)
          : http.Response('{"uid":"uid-A"}', 200);
    await _pump(t, auth: auth, config: _apiConfig, api: _api(auth, rec));
    await _openSettings(t);
    await t.tap(find.byKey(const Key('revokeOthersButton')));
    await t.pumpAndSettle();
    expect(rec.requests.where((r) => r.url.path == '/auth/revoke-others' && r.method == 'POST'), hasLength(1));
    expect(find.text('다른 기기의 세션을 모두 끊었어요.'), findsOneWidget);
    expect(auth.signOutCalls, 0);
  });

  testWidgets('UID 확인(개발): 현재 사용자 uid 를 가려서 표시, 전체 값은 화면에 없음, 복사 버튼은 전체 값을 클립보드로', (t) async {
    const uid = 'AbCdEf0123456789ghijKLMNwxyz'; // 시험용 28자
    final auth = FakeAuth(user: const AppUser(uid: uid, email: 'me@example.com'));
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _pump(t, auth: auth);
    await _openSettings(t);
    expect(find.text('AbCdEf…wxyz (28자)'), findsOneWidget);
    expect(find.textContaining(uid), findsNothing, reason: '전체 UID 는 화면에 표시하지 않음');
    await t.tap(find.byKey(const Key('copyUid')));
    await t.pump();
    expect(copied, uid);
  });

  testWidgets('UID 확인 줄은 운영 환경에서는 표시하지 않음', (t) async {
    await _pump(t, auth: FakeAuth(user: FakeAuth.userA), config: const AppConfig(env: 'prod'));
    await _openSettings(t);
    expect(find.byKey(const Key('uidTile')), findsNothing);
  });

  testWidgets('외부에서 로그아웃되면(인증 상태 변경) 즉시 로그인 화면으로', (t) async {
    final auth = FakeAuth(user: FakeAuth.userA);
    await _pump(t, auth: auth);
    expect(_shell, findsOneWidget);
    auth.emit(null);
    await t.pumpAndSettle();
    expect(_shell, findsNothing);
    expect(find.byKey(const Key('loginScreen')), findsOneWidget);
  });
}
