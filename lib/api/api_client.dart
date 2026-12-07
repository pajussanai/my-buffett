import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../auth/auth_service.dart';

/// Workers 응답 오류 분류(workers/src/errors.ts 의 코드와 대응)
enum ApiErrorKind {
  /// API 주소가 설정되지 않음(배포 전) — 요청을 보내지 않는다
  notConfigured,

  /// 로그인 상태가 아님 — 요청을 보내지 않는다
  signedOut,
  network,

  /// 401 missing/malformed/invalid_token, token_expired(갱신 후에도)
  unauthenticated,

  /// 401 session_revoked — 다시 로그인해야 함
  sessionRevoked,

  /// 403 not_allowed — 로그인은 됐지만 허용 UID 가 아님
  notAllowed,

  /// 403 account_unavailable — DB 에 등록되지 않았거나 비활성
  accountUnavailable,

  /// 400 invalid_input — 입력값 오류(field 에 어느 칸인지)
  invalidInput,

  /// 404 not_found — 없거나 다른 사용자의 데이터
  notFound,

  /// 409 conflict — 중복(duplicate), 사용 중(in_use), 시세 출처 없음(price_source_missing)
  conflict,

  /// 5xx(server_misconfigured, db_error, key_source_unavailable, db_unavailable)
  server,
  unexpected,
}

class ApiException implements Exception {
  const ApiException(this.kind, {this.status, this.code, this.field});
  final ApiErrorKind kind;
  final int? status;

  /// 서버가 돌려준 오류 코드(예: session_revoked). 비밀값을 담지 않는다.
  final String? code;

  /// invalid_input·conflict 의 필드·사유(예: quantity, in_use)
  final String? field;

  String get message => switch (kind) {
        ApiErrorKind.notConfigured => '서버 주소가 아직 설정되지 않았어요.',
        ApiErrorKind.signedOut => '로그인이 필요해요.',
        ApiErrorKind.network => '서버에 연결할 수 없어요.',
        ApiErrorKind.unauthenticated => '인증에 실패했어요. 다시 로그인해 주세요.',
        ApiErrorKind.sessionRevoked => '로그아웃된 세션이에요. 다시 로그인해 주세요.',
        ApiErrorKind.notAllowed => '이 계정은 데이터 접근이 허용되지 않았어요.',
        ApiErrorKind.accountUnavailable => '서버에 등록되지 않았거나 사용이 중지된 계정이에요.',
        ApiErrorKind.invalidInput => '입력값을 확인해 주세요${field == null ? '' : '(${fieldLabel(field!)})'}.',
        ApiErrorKind.notFound => '대상을 찾을 수 없어요(이미 삭제됐을 수 있어요).',
        ApiErrorKind.conflict => switch (field) {
            'duplicate' => '이미 같은 항목이 있어요.',
            'in_use' => '거래 기록이 있어 삭제할 수 없어요(삭제한 거래도 수정 이력으로 남아요). 계좌는 "사용 안 함"으로 바꿀 수 있고, 보유가 0인 자산은 분석·제안에 나오지 않아요.',
            'price_source_missing' => '수동 시세 입력은 서버 준비(마이그레이션 0006) 후에 쓸 수 있어요.',
            'insufficient_holdings' => '보유 수량보다 많이 매도한 기록이 생겨 저장하지 않았어요.',
            _ => '다른 데이터와 충돌했어요.',
          },
        ApiErrorKind.server => '서버 오류가 발생했어요. 잠시 후 다시 시도해 주세요.',
        ApiErrorKind.unexpected => '알 수 없는 응답이에요.',
      };

  /// 입력 필드 이름 → 화면 이름
  static String fieldLabel(String f) =>
      const {
        'name': '이름', 'institution': '금융기관', 'account_type': '계좌 유형', 'base_currency': '기준 통화',
        'symbol': '종목 코드', 'exchange': '거래 시장', 'currency': '통화', 'asset_class': '자산 유형', 'meta': '추가 정보',
        'account_id': '계좌', 'asset_id': '자산', 'txn_type': '거래 유형', 'trade_date': '거래일', 'settle_date': '결제일',
        'quantity': '수량', 'price': '단가', 'gross_amount': '금액', 'fee': '수수료', 'tax': '세금', 'fx_rate': '환율',
        'fx_rate_kind': '환율 종류', 'counter_currency': '바꾼 통화', 'counter_amount': '바꾼 금액', 'memo': '메모',
        'close': '가격', 'price_date': '가격 기준일', 'reference': '계좌·자산 연결', 'body': '요청 형식',
      }[f] ??
      f;

  @override
  String toString() => 'ApiException($kind, status: $status, code: $code, field: $field)';
}

/// Cloudflare Workers API 클라이언트. 요청마다 현재 Firebase 사용자의 ID 토큰을 붙인다.
///
/// · 토큰은 [AuthService.idToken] 에서 받는다(만료 전이면 캐시). 401 token_expired/invalid_token 이면
///   한 번만 강제 갱신해 다시 보낸다.
/// · 로그인 사용자가 바뀌면 다음 요청부터 새 사용자의 토큰이 붙는다(클라이언트에 사용자 상태를 두지 않음).
/// · 요청 본문에 user_id 를 넣지 않는다(서버는 토큰의 uid 만 쓴다). 토큰은 로그에 남기지 않는다.
class ApiClient {
  ApiClient({required String baseUrl, required this.auth, http.Client? httpClient, this.timeout = const Duration(seconds: 15)})
      : _base = _normalize(baseUrl),
        _http = httpClient ?? http.Client();

  final AuthService auth;
  final Duration timeout;
  final Uri? _base;
  final http.Client _http;

  bool get isConfigured => _base != null;

  /// https 만 허용(개발용 localhost·127.0.0.1 은 http 허용). 잘못된 주소는 "미설정"으로 본다.
  static Uri? _normalize(String raw) {
    final s = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (s.isEmpty) return null;
    final u = Uri.tryParse(s);
    if (u == null || u.host.isEmpty || u.hasQuery || u.hasFragment || u.userInfo.isNotEmpty) return null;
    final local = u.host == 'localhost' || u.host == '127.0.0.1';
    if (u.scheme != 'https' && !(local && u.scheme == 'http')) return null;
    return u;
  }

  /// GET /auth/me → 서버가 확인한 uid
  Future<String?> me() async => (await _send('GET', '/auth/me'))['uid'] as String?;

  /// POST /auth/logout → 모든 기기 세션 폐기. 폐기 시각(초)
  Future<int?> logoutAllDevices() async => _int((await _send('POST', '/auth/logout'))['revoked_after']);

  /// POST /auth/revoke-others → 현재 세션만 유지(비밀번호 변경 뒤). 폐기 시각(초)
  Future<int?> revokeOtherSessions() async => _int((await _send('POST', '/auth/revoke-others'))['revoked_after']);

  static int? _int(Object? v) => v is num ? v.toInt() : null;

  /// 데이터 API(GET). [query] 는 URL 쿼리.
  Future<Map<String, dynamic>> getJson(String path, {Map<String, String>? query}) => _send('GET', path, query: query);

  /// 데이터 API(POST·PUT·DELETE). 본문은 JSON 객체(user_id 는 넣지 않는다 — 서버가 무시하고 토큰의 uid 를 쓴다).
  Future<Map<String, dynamic>> sendJson(String method, String path, [Map<String, Object?>? body]) =>
      _send(method, path, body: body);

  Future<Map<String, dynamic>> _send(String method, String path,
      {Map<String, Object?>? body, Map<String, String>? query}) async {
    final base = _base;
    if (base == null) throw const ApiException(ApiErrorKind.notConfigured);
    var token = await auth.idToken();
    if (token == null) throw const ApiException(ApiErrorKind.signedOut);
    final uri = base.replace(
        path: '${base.path}$path', queryParameters: (query == null || query.isEmpty) ? null : query);

    var res = await _request(method, uri, token, body);
    var decoded = _decode(res.body);
    if (res.statusCode == 401 && (decoded['error'] == 'token_expired' || decoded['error'] == 'invalid_token')) {
      token = await auth.idToken(forceRefresh: true);
      if (token == null) throw const ApiException(ApiErrorKind.signedOut);
      res = await _request(method, uri, token, body);
      decoded = _decode(res.body);
    }
    if (res.statusCode == 200 || res.statusCode == 201) return decoded;
    final code = decoded['error'] is String ? decoded['error'] as String : null;
    final field = decoded['field'] is String ? decoded['field'] as String : null;
    throw ApiException(_kind(res.statusCode, code), status: res.statusCode, code: code, field: field);
  }

  Future<http.Response> _request(String method, Uri uri, String token, [Map<String, Object?>? body]) async {
    final req = http.Request(method, uri)
      ..headers['authorization'] = 'Bearer $token'
      ..headers['accept'] = 'application/json';
    if (body != null) {
      req.headers['content-type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    try {
      return await http.Response.fromStream(await _http.send(req).timeout(timeout));
    } on TimeoutException {
      throw const ApiException(ApiErrorKind.network);
    } on http.ClientException {
      throw const ApiException(ApiErrorKind.network);
    }
  }

  static Map<String, dynamic> _decode(String text) {
    try {
      final v = jsonDecode(text);
      return v is Map<String, dynamic> ? v : const {};
    } on FormatException {
      return const {};
    }
  }

  static ApiErrorKind _kind(int status, String? code) => switch ((status, code)) {
        (401, 'session_revoked') => ApiErrorKind.sessionRevoked,
        (401, _) => ApiErrorKind.unauthenticated,
        (403, 'not_allowed') => ApiErrorKind.notAllowed,
        (403, 'account_unavailable') => ApiErrorKind.accountUnavailable,
        (400, _) => ApiErrorKind.invalidInput,
        (404, _) => ApiErrorKind.notFound,
        (409, _) => ApiErrorKind.conflict,
        (>= 500, _) => ApiErrorKind.server,
        _ => ApiErrorKind.unexpected,
      };

  void close() => _http.close();
}
