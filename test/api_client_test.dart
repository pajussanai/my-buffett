// Workers API 클라이언트: Bearer 토큰 전달, 토큰 갱신, 오류 분류, 미설정·로그아웃 시 요청 없음
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:my_buffet/api/api_client.dart';
import 'package:my_buffet/auth/auth_service.dart';

import 'support/fake_auth.dart';

void main() {
  late FakeAuth auth;
  late List<http.Request> requests;
  late List<http.Response Function(http.Request)> responses;

  ApiClient client({String base = 'https://api.example.test', Duration timeout = const Duration(seconds: 15)}) =>
      ApiClient(
        baseUrl: base,
        auth: auth,
        timeout: timeout,
        httpClient: MockClient((r) async {
          requests.add(r);
          final next = responses.length > 1 ? responses.removeAt(0) : responses.single;
          return next(r);
        }),
      );

  setUp(() {
    auth = FakeAuth(user: FakeAuth.userA);
    requests = [];
    responses = [(_) => http.Response('{"uid":"uid-A"}', 200)];
  });

  Future<ApiErrorKind?> kindOf(Future<Object?> f) async {
    try {
      await f;
      return null;
    } on ApiException catch (e) {
      return e.kind;
    }
  }

  test('주소 미설정·잘못된 주소(http 원격, 쿼리, 사용자 정보) → 미설정, 요청 0회', () async {
    for (final base in ['', '   ', 'http://api.example.test', 'ftp://x', 'https://api.example.test?x=1', 'https://u:p@api.example.test', 'not a url']) {
      final c = client(base: base);
      expect(c.isConfigured, isFalse, reason: base);
      expect(await kindOf(c.me()), ApiErrorKind.notConfigured, reason: base);
    }
    expect(requests, isEmpty);
    expect(auth.tokenCalls, 0);
    expect(client(base: 'http://127.0.0.1:8787').isConfigured, isTrue, reason: '로컬 개발은 http 허용');
    expect(client(base: 'http://localhost:8787/').isConfigured, isTrue);
  });

  test('로그아웃 상태 → signedOut, 요청 0회', () async {
    auth = FakeAuth();
    expect(await kindOf(client().me()), ApiErrorKind.signedOut);
    expect(requests, isEmpty);
  });

  test('GET /auth/me: Authorization: Bearer <ID 토큰>, 본문 없음, 경로 접두어 유지', () async {
    expect(await client().me(), 'uid-A');
    expect(requests.single.method, 'GET');
    expect(requests.single.url.toString(), 'https://api.example.test/auth/me');
    expect(requests.single.headers['authorization'], 'Bearer test-id-token-1');
    expect(requests.single.body, isEmpty);
    await client(base: 'https://gw.example.test/api/').me();
    expect(requests.last.url.toString(), 'https://gw.example.test/api/auth/me');
  });

  test('POST /auth/logout · /auth/revoke-others: 메서드·경로·revoked_after', () async {
    responses = [(_) => http.Response('{"revoked_after":1800000000}', 200)];
    expect(await client().logoutAllDevices(), 1800000000);
    expect(await client().revokeOtherSessions(), 1800000000);
    expect(requests.map((r) => '${r.method} ${r.url.path}'), ['POST /auth/logout', 'POST /auth/revoke-others']);
    expect(requests.every((r) => r.body.isEmpty), isTrue, reason: 'user_id 를 보내지 않음');
  });

  test('401 token_expired → 토큰 강제 갱신 후 1회 재시도 → 성공', () async {
    responses = [
      (_) => http.Response('{"error":"token_expired"}', 401),
      (_) => http.Response('{"uid":"uid-A"}', 200),
    ];
    expect(await client().me(), 'uid-A');
    expect(requests.map((r) => r.headers['authorization']), ['Bearer test-id-token-1', 'Bearer test-id-token-refreshed']);
    expect(auth.forceRefreshCalls, 1);
  });

  test('갱신 후에도 401 → unauthenticated(재시도는 한 번만)', () async {
    responses = [(_) => http.Response('{"error":"invalid_token"}', 401)];
    expect(await kindOf(client().me()), ApiErrorKind.unauthenticated);
    expect(requests, hasLength(2));
  });

  test('session_revoked 는 갱신으로 해결되지 않으므로 재시도 없이 sessionRevoked', () async {
    responses = [(_) => http.Response('{"error":"session_revoked"}', 401)];
    expect(await kindOf(client().me()), ApiErrorKind.sessionRevoked);
    expect(requests, hasLength(1));
    expect(auth.forceRefreshCalls, 0);
  });

  test('오류 코드 분류(workers/src/errors.ts 와 대응)', () async {
    final cases = <(int, String, ApiErrorKind)>[
      (401, 'missing_token', ApiErrorKind.unauthenticated),
      (401, 'malformed_token', ApiErrorKind.unauthenticated),
      (403, 'not_allowed', ApiErrorKind.notAllowed),
      (403, 'account_unavailable', ApiErrorKind.accountUnavailable),
      (500, 'server_misconfigured', ApiErrorKind.server),
      (500, 'db_error', ApiErrorKind.server),
      (503, 'key_source_unavailable', ApiErrorKind.server),
      (503, 'db_unavailable', ApiErrorKind.server),
      (404, 'not_found', ApiErrorKind.notFound),
      (400, 'invalid_input', ApiErrorKind.invalidInput),
      (409, 'conflict', ApiErrorKind.conflict),
    ];
    for (final (status, code, kind) in cases) {
      responses = [(_) => http.Response('{"error":"$code"}', status)];
      try {
        await client().me();
        fail('$code 성공하면 안 됨');
      } on ApiException catch (e) {
        expect([e.kind, e.status, e.code], [kind, status, code], reason: code);
        expect(e.toString(), isNot(contains('test-id-token')), reason: '예외 문자열에 토큰 없음');
      }
    }
  });

  test('네트워크 오류·시간 초과·JSON 아닌 응답', () async {
    responses = [(_) => throw http.ClientException('connection refused')];
    expect(await kindOf(client().me()), ApiErrorKind.network);
    final slow = ApiClient(
      baseUrl: 'https://api.example.test',
      auth: auth,
      timeout: const Duration(milliseconds: 20),
      httpClient: MockClient((_) => Future.delayed(const Duration(milliseconds: 200), () => http.Response('{}', 200))),
    );
    expect(await kindOf(slow.me()), ApiErrorKind.network);
    responses = [(_) => http.Response('<html>bad gateway</html>', 502)];
    expect(await kindOf(client().me()), ApiErrorKind.server);
  });

  test('로그인 사용자가 바뀌면 다음 요청부터 새 사용자의 토큰을 쓴다', () async {
    final c = client();
    await c.me();
    auth.emit(const AppUser(uid: 'uid-other', email: 'x@example.com'));
    auth.token = 'token-of-other-user';
    await c.me();
    expect(requests.map((r) => r.headers['authorization']), ['Bearer test-id-token-1', 'Bearer token-of-other-user']);
    auth.emit(null);
    expect(await kindOf(c.me()), ApiErrorKind.signedOut);
    expect(requests, hasLength(2));
  });
}
