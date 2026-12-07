// mb_api 역할 실제 연결 시험(Phase 5-1) — 승인 후에만 실행된다.
//
// 실행 조건: env/db.dev.env 에 MB_API_PASSWORD 가 있고(vitest.config 가 mb_api 주소를 만들어 MB_API_TEST_URL
// 로 넘김), `dart run mb_db:db roles --env dev` 로 mb_api 가 LOGIN 상태이며,
// `node scripts/mb-api-e2e-fixture.mjs setup --confirm` 으로 시험 사용자·데이터가 준비돼 있을 것.
// 조건이 없으면 전체를 건너뛴다. 끝난 뒤 `cleanup --confirm` 으로 정리한다.
//
// 쓰기 시험은 WebSocket Pool 의 상호작용 트랜잭션에서 하고 ROLLBACK 한다(남는 행 없음).
// 예외: 마지막 로그아웃 시험은 시험 사용자 A 의 폐기 시각을 바꾼다(정리 스크립트가 사용자째 지움).
import { env } from 'cloudflare:test';
import { neon, Pool } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import { mapDbError, neonDb, runAsUser } from '../src/db';
import { makeToken, NOW, req, testDeps } from './helpers';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=mb-api-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'mb-api-real');

const url = env.MB_API_TEST_URL;
const A = 'e2e-test-A';
const B = 'e2e-test-B';
const nowSec = () => Math.floor(Date.now() / 1000);

/** 실패해야 하는 질의의 SQLSTATE(성공하면 'OK') */
async function sqlstate(p: Promise<unknown>): Promise<string> {
  try {
    await p;
    return 'OK';
  } catch (e) {
    return String((e as { code?: string }).code ?? 'NOCODE');
  }
}

/** 상호작용 트랜잭션에서 실행하고 항상 ROLLBACK */
async function rolledBack<T>(body: (q: (text: string, params?: unknown[]) => Promise<Record<string, unknown>[]>) => Promise<T>): Promise<T> {
  const pool = new Pool({ connectionString: url });
  const client = await pool.connect();
  try {
    await client.query('begin');
    return await body(async (text, params) => (await client.query(text, params)).rows);
  } finally {
    await client.query('rollback').catch(() => undefined);
    client.release();
    await pool.end();
  }
}

/** 저장점으로 감싼 실패 예상 문장 */
async function failsIn(q: (t: string, p?: unknown[]) => Promise<unknown>, text: string, params?: unknown[]): Promise<string> {
  await q('savepoint s');
  const code = await sqlstate(q(text, params));
  await q(code === 'OK' ? 'release savepoint s' : 'rollback to savepoint s');
  return code;
}

describe.skipIf(!ON || !url)('mb_api 실제 연결(개발 DB)', () => {
  it('준비 상태: mb_api 로 접속, 시험 사용자 A 활성(ok)·B 비활성', async () => {
    const sql = neon(url);
    const [st] = await sql.transaction([sql.query('select mb_begin_request($1, $2, false) as a, mb_begin_request($3, $2, false) as b', [A, nowSec(), B])]);
    expect(st![0], 'fixture setup --confirm 이 필요합니다').toEqual({ a: 'ok', b: 'disabled' });
  });

  it('current_user = session_user = mb_api, SUPERUSER·BYPASSRLS·CREATEROLE·CREATEDB·REPLICATION 없음, 다른 역할 구성원 아님', async () => {
    const sql = neon(url);
    const [r] = await sql.transaction([
      sql.query(`select current_user as cu, session_user as su, r.rolsuper, r.rolbypassrls, r.rolcreaterole, r.rolcreatedb, r.rolreplication,
                 (select count(*)::int from pg_auth_members m where m.member = r.oid) as member_of
                 from pg_roles r where r.rolname = current_user`),
    ]);
    expect(r![0]).toEqual({
      cu: 'mb_api', su: 'mb_api', rolsuper: false, rolbypassrls: false, rolcreaterole: false, rolcreatedb: false,
      rolreplication: false, member_of: 0,
    });
  });

  it('컨텍스트 없음(인증 안 된 요청): 사용자 표 0행, 삽입 거부', async () => {
    const sql = neon(url);
    const [acc, set] = await sql.transaction([
      sql.query('select count(*)::int as n from account'),
      sql.query('select count(*)::int as n from settings_history'),
    ]);
    expect([acc![0]!.n, set![0]!.n]).toEqual([0, 0]);
    const code = await rolledBack((q) => failsIn(q, "insert into account (name, institution, account_type) values ('x', 'y', 'bank')"));
    expect(['42501', '23502']).toContain(code);
  });

  it('사용자 A 컨텍스트: A 의 행만 보이고 B 의 행은 ID 를 알아도 0행', async () => {
    const sql = neon(url);
    const [, own, others, me] = await sql.transaction([
      sql.query('select mb_begin_request($1, $2, true)', [A, nowSec()]),
      sql.query('select string_agg(distinct user_id, \',\') as owners, count(*)::int as n from account'),
      sql.query('select count(*)::int as n from account where user_id <> $1', [A]),
      sql.query('select mb_current_user() as u'),
    ]);
    expect(own![0]).toEqual({ owners: A, n: 1 });
    expect(others![0]!.n).toBe(0);
    expect(me![0]!.u).toBe(A);
  });

  it('사용자 A 가 B 의 데이터 수정·삭제·소유권 변경·B 명의 삽입 불가(쓰기는 모두 ROLLBACK)', async () => {
    const r = await rolledBack(async (q) => {
      await q('select mb_begin_request($1, $2, true)', [A, nowSec()]);
      const upd = await q("update account set name = 'hacked' where user_id = $1 returning 1", [B]);
      const del = await q('delete from asset where user_id = $1 returning 1', [B]);
      const moveToB = await failsIn(q, 'update account set user_id = $1', [B]);
      const forge = await failsIn(q, "insert into account (user_id, name, institution, account_type) values ($1, 'f', 'f', 'bank')", [B]);
      const ownInsert = await q("insert into account (name, institution, account_type) values ('own', 'e2e', 'bank') returning user_id");
      return { upd: upd.length, del: del.length, moveToB, forge, ownOwner: ownInsert[0]!.user_id };
    });
    expect(r).toEqual({ upd: 0, del: 0, moveToB: '42501', forge: '42501', ownOwner: A });
  });

  it('컨텍스트는 트랜잭션이 끝나면 사라진다(다음 요청은 0행)', async () => {
    const sql = neon(url);
    const [, inside] = await sql.transaction([
      sql.query('select mb_begin_request($1, $2, true)', [A, nowSec()]),
      sql.query('select count(*)::int as n from account'),
    ]);
    expect(inside![0]!.n).toBe(1);
    const after = await sql.query('select mb_current_user() as u, (select count(*)::int from account) as n');
    expect(after[0]).toEqual({ u: null, n: 0 });
  });

  it('비활성 사용자 B·미등록 UID·직접 set_config 위조는 컨텍스트를 얻지 못함', async () => {
    const sql = neon(url);
    const e = await sql.transaction([sql.query('select mb_begin_request($1, $2, true)', [B, nowSec()])]).catch((x: unknown) => x);
    expect((e as { code?: string }).code).toBe('28000');
    expect(mapDbError(e).code).toBe('account_unavailable');
    const [st, forged] = await sql.transaction([
      sql.query('select mb_begin_request($1, $2, false) as s', ['e2e-test-unregistered', nowSec()]),
      sql.query("select set_config('mb.user_id', $1, true), set_config('mb.ctx_sig', repeat('0', 64), true), (select count(*)::int from account) as n", [A]),
    ]);
    expect(st![0]!.s).toBe('unknown');
    expect(forged![0]!.n).toBe(0);
  });

  it('내부 표·함수 접근 불가: mb_private(app_user·ctx_key·ctx_sig·rotate_uid), schema_migrations, ingest_log, 공용 표 쓰기, 거래 삭제', async () => {
    const r = await rolledBack(async (q) => ({
      appUser: await failsIn(q, 'select * from mb_private.app_user'),
      ctxKey: await failsIn(q, 'select * from mb_private.ctx_key'),
      ctxSig: await failsIn(q, "select mb_private.ctx_sig('x')"),
      rotate: await failsIn(q, "select mb_private.rotate_uid('a', 'b')"),
      migrations: await failsIn(q, 'select * from schema_migrations'),
      ingestLog: await failsIn(q, 'select * from ingest_log'),
      writeDataSource: await failsIn(q, "insert into data_source (id, name, kind) values ('x', 'x', 'price')"),
      txnDelete: await failsIn(q, 'delete from txn'),
      createTable: await failsIn(q, 'create table public.e2e_should_fail (x int)'),
      setRole: await failsIn(q, 'set role neondb_owner'),
    }));
    expect(r).toEqual({
      appUser: '42501', ctxKey: '42501', ctxSig: '42501', rotate: '42501', migrations: '42501', ingestLog: '42501',
      writeDataSource: '42501', txnDelete: '42501', createTable: '42501', setRole: '42501',
    });
  });

  it('Workers 전체 경로(mb_api): 인증 안 됨 401·DB 0회 / 허용 UID A → 200 / 허용 목록 밖 403', async () => {
    const t = testDeps({ dbFor: (u) => neonDb(u) });
    t.deps.config = { ...t.deps.config!, allowedUids: new Set([A]), databaseUrl: url };
    t.deps.nowSec = nowSec;
    const handler = createHandler(t.deps);
    const now = nowSec();
    const token = (sub: string) =>
      makeToken({ claims: { sub, user_id: sub, iat: now - 10, exp: now + 3000, auth_time: now - 60 } });
    expect((await handler(req('/auth/me'))).status).toBe(401);
    const ok = await handler(req('/auth/me', { token: await token(A) }));
    expect(ok.status).toBe(200);
    expect(await ok.json()).toEqual({ uid: A });
    expect((await handler(req('/auth/me', { token: await token(B) }))).status).toBe(403);
    expect(t.log.lines.join()).not.toContain('mb_api:');
    void NOW;
  });

  it('(마지막) 로그아웃: 같은 토큰은 401 session_revoked, 폐기 시각 이후 로그인 토큰은 200', async () => {
    const t = testDeps({ dbFor: (u) => neonDb(u) });
    t.deps.config = { ...t.deps.config!, allowedUids: new Set([A]), databaseUrl: url };
    t.deps.nowSec = nowSec;
    const handler = createHandler(t.deps);
    const now = nowSec();
    const old = await makeToken({ claims: { sub: A, iat: now - 10, exp: now + 3000, auth_time: now - 60 } });
    const out = await handler(req('/auth/logout', { method: 'POST', token: old }));
    expect(out.status).toBe(200);
    const { revoked_after: rev } = (await out.json()) as { revoked_after: number };
    const again = await handler(req('/auth/me', { token: old }));
    expect([again.status, await again.json()]).toEqual([401, { error: 'session_revoked' }]);
    const fresh = await makeToken({ claims: { sub: A, iat: rev + 1, exp: rev + 3000, auth_time: rev + 1 } });
    t.deps.nowSec = () => Math.max(nowSec(), rev + 2);
    expect((await handler(req('/auth/me', { token: fresh }))).status).toBe(200);
    // DB 쪽에서도 같은 결과
    const e = await runAsUser(neonDb(url), { uid: A, authTime: now - 60 }, []).catch((x: unknown) => x);
    expect((e as { code?: string }).code).toBe('session_revoked');
  });
});
