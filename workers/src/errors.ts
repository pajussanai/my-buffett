/**
 * API 오류. 응답 본문에는 `code` 만 내보낸다(토큰·DB 메시지·내부 사유는 응답에 넣지 않는다).
 * `detail` 은 로그용 짧은 분류값(예: 'unknown_kid', SQLSTATE)이며 비밀값을 담지 않는다.
 */
export type ErrorCode =
  | 'missing_token'
  | 'malformed_token'
  | 'invalid_token'
  | 'token_expired'
  | 'not_allowed'
  | 'key_source_unavailable'
  | 'server_misconfigured'
  | 'session_revoked'
  | 'account_unavailable'
  | 'db_unavailable'
  | 'db_error'
  | 'not_found'
  | 'method_not_allowed'
  | 'invalid_input'
  | 'conflict';

const STATUS: Record<ErrorCode, number> = {
  missing_token: 401,
  malformed_token: 401,
  invalid_token: 401,
  token_expired: 401,
  session_revoked: 401,
  not_allowed: 403,
  account_unavailable: 403,
  invalid_input: 400,
  not_found: 404,
  conflict: 409,
  method_not_allowed: 405,
  server_misconfigured: 500,
  db_error: 500,
  key_source_unavailable: 503,
  db_unavailable: 503,
};

export class ApiError extends Error {
  /**
   * @param detail 로그용 분류값(비밀값 없음)
   * @param field invalid_input·conflict 일 때 응답에 함께 보내는 필드·사유 이름(예: 'quantity', 'in_use')
   */
  constructor(
    readonly code: ErrorCode,
    readonly detail?: string,
    readonly field?: string,
  ) {
    super(code);
    this.name = 'ApiError';
  }

  get status(): number {
    return STATUS[this.code];
  }
}
