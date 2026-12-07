import { neon } from '@neondatabase/serverless';
import { ApiError } from './errors';
import type { Identity } from './firebase';

/** 매개변수 질의 하나($1, $2 …). 값은 문자열에 끼워 넣지 않는다. */
export interface Statement {
  text: string;
  params: unknown[];
}
export type Rows = Record<string, unknown>[];

export interface Db {
  /** 한 HTTP 요청으로 보내는 비대화형 트랜잭션. 하나라도 실패하면 전부 되돌린다. */
  transaction(statements: Statement[]): Promise<Rows[]>;
}

export interface NeonDbOptions {
  /** 시험용: READ ONLY 트랜잭션으로 강제(쓰기 시도 시 DB 가 거부). */
  readOnly?: boolean;
}

/**
 * Neon HTTP 드라이버(@neondatabase/serverless 1.2.1)의 transaction().
 * 개발 DB 재현(2026-11-26): 배열 안의 질의는 같은 백엔드·같은 트랜잭션에서 실행되고
 * set_config(…, true) 가 다음 질의까지 유지되며, 중간 실패 시 전부 되돌려진다.
 */
export function neonDb(connectionString: string, opts: NeonDbOptions = {}): Db {
  const sql = neon(connectionString);
  return {
    transaction: (statements) =>
      sql.transaction(
        statements.map((s) => sql.query(s.text, s.params)),
        { isolationLevel: 'ReadCommitted', readOnly: opts.readOnly ?? false },
      ) as Promise<Rows[]>,
  };
}

/** 요청의 첫 SQL. 엄격 모드: 폐기·비활성·미등록이면 28000 으로 트랜잭션 전체가 중단된다. */
export function beginStatement(id: Pick<Identity, 'uid' | 'authTime'>): Statement {
  return { text: 'select mb_begin_request($1, $2, true) as status', params: [id.uid, id.authTime] };
}

/**
 * 사용자 컨텍스트로 업무 SQL 실행: [mb_begin_request, ...업무] 를 한 트랜잭션으로 보낸다.
 * 업무 SQL 의 결과만 돌려준다. user_id 는 업무 SQL 에 넣지 않는다(DB 기본값과 RLS 가 채우고 검사한다).
 */
export async function runAsUser(
  db: Db,
  id: Pick<Identity, 'uid' | 'authTime'>,
  business: Statement[],
  mode: DbMode = 'read',
): Promise<Rows[]> {
  try {
    const results = await db.transaction([beginStatement(id), ...business]);
    return results.slice(1);
  } catch (e) {
    throw mapDbError(e, mode);
  }
}

/** 오류 해석에 쓰는 작업 종류: 삭제 중 외래키 위반은 "사용 중", 쓰기 중이면 "잘못된 참조" */
export type DbMode = 'read' | 'write' | 'delete';

const INPUT_SQLSTATES = new Set(['23502', '23514', '22P02', '22003', '22007', '22008', '22023', '22001']);

/**
 * 드라이버 오류 → API 오류. NeonDbError 는 code(SQLSTATE)가 있으면 서버 오류, 없으면 연결·네트워크 오류다.
 * DB 메시지는 응답에 넣지 않는다.
 */
export function mapDbError(e: unknown, mode: DbMode = 'read'): ApiError {
  if (e instanceof ApiError) return e;
  const code = (e as { code?: unknown } | null)?.code;
  const message = (e as { message?: unknown } | null)?.message;
  const constraint = (e as { constraint?: unknown } | null)?.constraint;
  const cname = typeof constraint === 'string' ? constraint : '';
  if (code === '28000') {
    const reason = typeof message === 'string' ? /mb_auth:([a-z_]+)/.exec(message)?.[1] : undefined;
    return reason === 'revoked'
      ? new ApiError('session_revoked')
      : new ApiError('account_unavailable', reason ?? 'unknown');
  }
  if (code === '23505') return new ApiError('conflict', code, 'duplicate');
  // 23001: ON DELETE RESTRICT 외래키(거래 → 계좌·자산)는 23503 이 아니라 restrict_violation 으로 온다(실제 DB 확인)
  if (code === '23001') return new ApiError('conflict', code, 'in_use');
  if (code === '23503') {
    if (mode === 'delete') return new ApiError('conflict', code, 'in_use'); // 거래가 참조 중인 계좌·자산
    if (cname.includes('source_id')) return new ApiError('conflict', code, 'price_source_missing'); // 0006 미적용
    return new ApiError('invalid_input', code, 'reference'); // 없는(또는 다른 사용자의) 계좌·자산 참조
  }
  if (typeof code === 'string' && INPUT_SQLSTATES.has(code) && mode !== 'read') {
    return new ApiError('invalid_input', code, cname || 'value');
  }
  if (typeof code === 'string' && /^[0-9A-Z]{5}$/.test(code)) return new ApiError('db_error', code);
  return new ApiError('db_unavailable');
}
