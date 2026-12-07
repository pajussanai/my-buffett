// API 미들웨어: 인증 순서, DB 호출 여부, 오류 처리, 본문 user_id 무시, 설정 누락, 로그 노출
import { SELF } from 'cloudflare:test';
import { SignJWT } from 'jose';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { createHandler, type Env, loadConfig, parseOrigins } from '../src/app';
import { FIREBASE_CERTS_URL } from '../src/keystore';
import { evilKey, k1Cert, k2Cert } from './fixtures/keys';
import { basePayload, FakeDb, makeToken, NOW, req, testDeps, unsignedToken } from './helpers';

async function call(r: Request, t = testDeps()) {
  const res = await createHandler(t.deps)(r);
  const body = (await res.json()) as Record<string, unknown>;
  return { res, body, ...t };
}

describe('인증 성공', () => {
  it('GET /auth/me: 200, DB 트랜잭션 1회, 첫 SQL 은 mb_begin_request(토큰 uid, auth_time, 엄격)', async () => {
    const { res, body, db, dbUrls } = await call(req('/auth/me', { token: await makeToken() }));
    expect(res.status).toBe(200);
    expect(body).toEqual({ uid: 'uid-A' });
    expect(db.calls).toHaveLength(1);
    const [first, second] = db.calls[0]!;
    expect(first).toEqual({ text: 'select mb_begin_request($1, $2, true) as status', params: ['uid-A', NOW - 100] });
    expect(second?.text).toBe('select mb_current_user() as uid');
    expect(dbUrls).toEqual(['postgresql://mb_api:secret-pw@db.example/neondb']);
    expect(res.headers.get('cache-control')).toBe('no-store');
  });

  it('POST /auth/logout: mb_revoke_sessions(all, iat) / POST /auth/revoke-others: (others, null, auth_time)', async () => {
    const t = await makeToken();
    const a = await call(req('/auth/logout', { method: 'POST', token: t }));
    expect(a.res.status).toBe(200);
    expect(a.body).toEqual({ revoked_after: 1799999999 });
    expect(a.db.calls[0]![1]).toEqual({ text: "select mb_revoke_sessions('all', $1) as revoked_after", params: [NOW - 10] });
    const b = await call(req('/auth/revoke-others', { method: 'POST', token: t }));
    expect(b.db.calls[0]![1]).toEqual({ text: "select mb_revoke_sessions('others', null, $1) as revoked_after", params: [NOW - 100] });
  });
});

describe('인증 실패 → DB 호출 0회', () => {
  it('Authorization 없음·형식 오류·Bearer 아님 → 401, 인증서 조회도 없음(형식 단계)', async () => {
    for (const [headers, code] of [
      [{}, 'missing_token'],
      [{ authorization: 'Basic dXNlcjpwYXNz' }, 'malformed_token'],
      [{ authorization: 'Bearer' }, 'malformed_token'],
      [{ authorization: 'Bearer a b' }, 'malformed_token'],
      [{ authorization: 'bearer abc.def.ghi' }, 'malformed_token'],
    ] as const) {
      const { res, body, db, certs } = await call(req('/auth/me', { headers }));
      expect(res.status, JSON.stringify(headers)).toBe(401);
      expect(body).toEqual({ error: code });
      expect(res.headers.get('www-authenticate')).toBe('Bearer');
      expect(db.calls).toHaveLength(0);
      expect(certs.calls).toBe(0);
    }
  });

  it('공격·오류 토큰 13종 → 401, DB 0회', async () => {
    const valid = await makeToken();
    const [h, , s] = valid.split('.');
    const attacks: Record<string, string> = {
      서명변조: `${h}.${unsignedToken({}, { ...basePayload(), sub: 'uid-B' }).split('.')[1]}.${s}`,
      다른키: await makeToken({ key: evilKey }),
      algNone: unsignedToken({ alg: 'none', kid: 'kid-1' }, basePayload(), 'x'),
      HS256혼동: await new SignJWT(basePayload()).setProtectedHeader({ alg: 'HS256', kid: 'kid-1' }).sign(new TextEncoder().encode(k1Cert)),
      만료: await makeToken({ claims: { exp: NOW - 60 } }),
      미래iat: await makeToken({ claims: { iat: NOW + 600 } }),
      미래auth_time: await makeToken({ claims: { auth_time: NOW + 600 } }),
      잘못된iss: await makeToken({ claims: { iss: 'https://securetoken.google.com/other' } }),
      잘못된aud: await makeToken({ claims: { aud: 'other' } }),
      sub누락: await makeToken({ omit: ['sub'] }),
      빈sub: await makeToken({ claims: { sub: '' } }),
      auth_time누락: await makeToken({ omit: ['auth_time'] }),
      모르는kid: await makeToken({ kid: 'kid-zzz' }),
    };
    for (const [name, token] of Object.entries(attacks)) {
      const { res, db } = await call(req('/auth/me', { token }));
      expect(res.status, name).toBe(401);
      expect(db.calls, name).toHaveLength(0);
    }
  });

  it('허용 목록 밖 UID(서명은 정상) → 403 not_allowed, DB 0회', async () => {
    const { res, body, db } = await call(req('/auth/me', { token: await makeToken({ claims: { sub: 'uid-B' } }) }));
    expect(res.status).toBe(403);
    expect(body).toEqual({ error: 'not_allowed' });
    expect(db.calls).toHaveLength(0);
  });

  it('인증서 조회 실패 → 503 key_source_unavailable, DB 0회', async () => {
    const t = testDeps();
    t.certs.fail = true;
    const { res, body, db } = await call(req('/auth/me', { token: await makeToken() }), t);
    expect(res.status).toBe(503);
    expect(body).toEqual({ error: 'key_source_unavailable' });
    expect(db.calls).toHaveLength(0);
  });
});

describe('DB 단계 오류', () => {
  const dbError = (message: string, code?: string) => Object.assign(new Error(message), code ? { code } : {});

  it('세션 폐기(28000 mb_auth:revoked) → 401 session_revoked / 비활성·미등록 → 403 account_unavailable', async () => {
    for (const [msg, status, code] of [
      ['mb_auth:revoked', 401, 'session_revoked'],
      ['mb_auth:disabled', 403, 'account_unavailable'],
      ['mb_auth:deleted', 403, 'account_unavailable'],
      ['mb_auth:unknown', 403, 'account_unavailable'],
    ] as const) {
      const t = testDeps();
      t.db.next = async () => {
        throw dbError(msg, '28000');
      };
      const { res, body } = await call(req('/auth/me', { token: await makeToken() }), t);
      expect(res.status, msg).toBe(status);
      expect(body).toEqual({ error: code });
    }
  });

  it('Neon 트랜잭션 오류(SQLSTATE) → 500 db_error, DB 메시지는 응답에 없음', async () => {
    const t = testDeps();
    t.db.next = async () => {
      throw dbError('permission denied for table secret_table', '42501');
    };
    const { res, body, log } = await call(req('/auth/me', { token: await makeToken() }), t);
    expect(res.status).toBe(500);
    expect(body).toEqual({ error: 'db_error' });
    expect(log.lines.join()).toContain('"detail":"42501"');
    expect(log.lines.join()).not.toContain('secret_table');
  });

  it('DB 연결 실패(코드 없는 오류) → 503 db_unavailable', async () => {
    const t = testDeps();
    t.db.next = async () => {
      throw dbError('Error connecting to database: fetch failed');
    };
    const { res, body } = await call(req('/auth/me', { token: await makeToken() }), t);
    expect(res.status).toBe(503);
    expect(body).toEqual({ error: 'db_unavailable' });
  });
});

describe('요청 본문·헤더의 user_id 무시', () => {
  it('본문 user_id/uid, X-User-Id 헤더, 쿼리 문자열로 다른 UID 를 넣어도 DB 에는 토큰 uid 만 간다', async () => {
    const { res, db } = await call(
      req('/auth/logout?user_id=uid-B', {
        method: 'POST',
        token: await makeToken(),
        headers: { 'content-type': 'application/json', 'x-user-id': 'uid-B' },
        body: JSON.stringify({ user_id: 'uid-B', uid: 'uid-B', sub: 'uid-B' }),
      }),
    );
    expect(res.status).toBe(200);
    expect(JSON.stringify(db.calls)).not.toContain('uid-B');
    expect(db.calls[0]![0]!.params[0]).toBe('uid-A');
  });
});

describe('설정 누락 → 안전하게 실패', () => {
  const good: Env = { FIREBASE_PROJECT_ID: 'mb-test-project', ALLOWED_UIDS: 'uid-A', DATABASE_URL_API: 'postgresql://u:p@h/db' };

  it('loadConfig: 프로젝트 ID·허용 UID·DB 주소 중 하나라도 없거나 틀리면 null', () => {
    expect(loadConfig(good)).not.toBeNull();
    for (const bad of [
      { ...good, FIREBASE_PROJECT_ID: undefined },
      { ...good, FIREBASE_PROJECT_ID: '' },
      { ...good, FIREBASE_PROJECT_ID: 'Bad Project!' },
      { ...good, ALLOWED_UIDS: undefined },
      { ...good, ALLOWED_UIDS: ' , ,' },
      { ...good, DATABASE_URL_API: undefined },
      { ...good, DATABASE_URL_API: 'https://x' },
    ]) {
      expect(loadConfig(bad), JSON.stringify(Object.keys(bad))).toBeNull();
    }
    expect(loadConfig({ ...good, ALLOWED_UIDS: ' uid-A , uid-C ' })?.allowedUids).toEqual(new Set(['uid-A', 'uid-C']));
  });

  it('설정 없음 → 인증 API 500 server_misconfigured, 인증서 조회·DB 0회. /health 는 200', async () => {
    const t = testDeps({ config: null });
    const { res, body, db, certs } = await call(req('/auth/me', { token: await makeToken() }), t);
    expect(res.status).toBe(500);
    expect(body).toEqual({ error: 'server_misconfigured' });
    expect(db.calls).toHaveLength(0);
    expect(certs.calls).toBe(0);
    const health = await call(req('/health'), testDeps({ config: null }));
    expect(health.res.status).toBe(200);
  });
});

describe('라우팅', () => {
  it('/health 200(인증·DB 없음), 없는 경로 404, 잘못된 메서드 405(+Allow)', async () => {
    const h = await call(req('/health'));
    expect([h.res.status, h.body, h.db.calls.length, h.certs.calls]).toEqual([200, { status: 'ok' }, 0, 0]);
    const nf = await call(req('/nope'));
    expect([nf.res.status, nf.body]).toEqual([404, { error: 'not_found' }]);
    const m = await call(req('/auth/logout', { method: 'GET', token: await makeToken() }));
    expect([m.res.status, m.res.headers.get('allow'), m.db.calls.length]).toEqual([405, 'POST, OPTIONS', 0]);
  });
});

describe('민감 정보 로그', () => {
  afterEach(() => vi.restoreAllMocks());

  it('성공·실패 요청 전체에서 로그에 토큰·Authorization·Bearer·연결 문자열·비밀번호·UID 가 없다', async () => {
    const t = testDeps();
    const handler = createHandler(t.deps);
    const token = await makeToken();
    const sig = token.split('.')[2]!;
    const reqs = [
      req('/auth/me', { token }),
      req('/auth/logout', { method: 'POST', token }),
      req('/auth/me', { token: `${token}x` }),
      req('/auth/me', { token: await makeToken({ claims: { sub: 'uid-B' } }) }),
      req('/auth/me', { headers: { authorization: 'Basic c2VjcmV0' } }),
    ];
    for (const r of reqs) await handler(r);
    t.db.next = async () => {
      throw Object.assign(new Error('connection to postgresql://mb_api:secret-pw@db.example failed'), {});
    };
    await handler(req('/auth/me', { token }));
    const all = t.log.lines.join('\n');
    expect(t.log.lines.length).toBe(6);
    for (const needle of [token, sig, 'Bearer', 'authorization', 'Basic', 'secret-pw', 'postgresql://', 'db.example', 'uid-A', 'uid-B']) {
      expect(all, needle.slice(0, 20)).not.toContain(needle);
    }
  });

  it('기본 Worker(SELF, workerd): console 출력에도 토큰·헤더가 없다', async () => {
    const out: string[] = [];
    for (const m of ['log', 'info', 'warn', 'error', 'debug'] as const) {
      vi.spyOn(console, m).mockImplementation((...a: unknown[]) => void out.push(a.map(String).join(' ')));
    }
    // 외부 네트워크 없이: 기본 Worker 의 인증서 조회(Google)를 가짜 응답으로 바꾼다(kid-1 없음, 다른 kid 하나)
    const certFetch = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = input instanceof Request ? input.url : String(input);
      if (url !== FIREBASE_CERTS_URL) throw new TypeError('예상하지 않은 외부 호출');
      return new Response(JSON.stringify({ 'kid-google-fake': k2Cert }), { headers: { 'content-type': 'application/json', 'cache-control': 'public, max-age=60' } });
    });
    const token = await makeToken();
    const res = await SELF.fetch('https://api.test/auth/me', { headers: { authorization: `Bearer ${token}` } });
    expect(res.status).toBe(401); // 인증서에 kid-1 이 없음 → 거부(DB 호출 없음)
    expect(certFetch).toHaveBeenCalled();
    await SELF.fetch('https://api.test/auth/me');
    const all = out.join('\n');
    expect(out.length).toBeGreaterThan(0);
    for (const needle of [token, 'Bearer', 'not-a-real-password', 'postgresql://']) expect(all).not.toContain(needle);
  });
});

describe('기본 Worker(SELF)', () => {
  it('/health 200 + 보안 헤더, 토큰 없는 /auth/me 401', async () => {
    const h = await SELF.fetch('https://api.test/health');
    expect(h.status).toBe(200);
    expect(await h.json()).toEqual({ status: 'ok' });
    expect(h.headers.get('x-content-type-options')).toBe('nosniff');
    const me = await SELF.fetch('https://api.test/auth/me');
    expect(me.status).toBe(401);
  });
});

describe('CORS(Flutter 웹 앱)', () => {
  const origins = parseOrigins(' https://app.example.test , http://localhost:5180, bad-origin, https://x.test/path ');
  const withOrigins = () => testDeps({ allowedOrigins: origins });

  it('parseOrigins: 정확한 출처만(경로·형식 오류 제외, 소문자)', () => {
    expect([...origins].sort()).toEqual(['http://localhost:5180', 'https://app.example.test']);
    expect(parseOrigins(undefined).size).toBe(0);
  });

  it('허용 출처의 사전 요청(OPTIONS) → 204, 허용 메서드·Authorization 헤더, 인증·인증서 조회·DB 없음', async () => {
    const t = withOrigins();
    const res = await createHandler(t.deps)(
      req('/auth/me', { method: 'OPTIONS', headers: { origin: 'https://app.example.test', 'access-control-request-method': 'GET', 'access-control-request-headers': 'authorization' } }),
    );
    expect(res.status).toBe(204);
    expect(res.headers.get('access-control-allow-origin')).toBe('https://app.example.test');
    expect(res.headers.get('access-control-allow-methods')).toBe('GET, OPTIONS');
    expect(res.headers.get('access-control-allow-headers')).toContain('authorization');
    expect(res.headers.get('access-control-allow-credentials')).toBeNull();
    expect(res.headers.get('vary')).toBe('Origin');
    expect([t.db.calls.length, t.certs.calls]).toEqual([0, 0]);
  });

  it('허용되지 않은 출처의 사전 요청 → 허용 헤더 없음(브라우저가 차단)', async () => {
    const t = withOrigins();
    const res = await createHandler(t.deps)(req('/auth/logout', { method: 'OPTIONS', headers: { origin: 'https://evil.example' } }));
    expect(res.status).toBe(204);
    expect(res.headers.get('access-control-allow-origin')).toBeNull();
    expect(res.headers.get('access-control-allow-methods')).toBeNull();
  });

  it('실제 요청: 허용 출처면 성공·오류(401·403) 응답 모두에 Allow-Origin → 웹 앱이 오류 코드를 읽을 수 있음', async () => {
    const t = withOrigins();
    const h = createHandler(t.deps);
    const origin = { origin: 'http://localhost:5180' };
    const ok = await h(req('/auth/me', { token: await makeToken(), headers: origin }));
    const unauth = await h(req('/auth/me', { headers: origin }));
    const denied = await h(req('/auth/me', { token: await makeToken({ claims: { sub: 'uid-B' } }), headers: origin }));
    for (const r of [ok, unauth, denied]) expect(r.headers.get('access-control-allow-origin')).toBe('http://localhost:5180');
    expect([ok.status, unauth.status, denied.status]).toEqual([200, 401, 403]);
  });

  it('허용 출처 설정이 없으면 CORS 헤더를 전혀 붙이지 않는다(기본값)', async () => {
    const t = testDeps();
    const res = await createHandler(t.deps)(req('/health', { headers: { origin: 'https://app.example.test' } }));
    expect(res.headers.get('access-control-allow-origin')).toBeNull();
    expect(res.headers.get('vary')).toBeNull();
    const pre = await createHandler(t.deps)(req('/auth/me', { method: 'OPTIONS', headers: { origin: 'https://app.example.test' } }));
    expect([pre.status, pre.headers.get('access-control-allow-origin')]).toEqual([204, null]);
  });

  it('없는 경로의 사전 요청 → 404', async () => {
    const res = await createHandler(withOrigins().deps)(req('/nope', { method: 'OPTIONS', headers: { origin: 'https://app.example.test' } }));
    expect(res.status).toBe(404);
  });
});

describe('Firebase 프로젝트 my-buffett-dev 기준 검증', () => {
  const env: Env = { FIREBASE_PROJECT_ID: 'my-buffett-dev', ALLOWED_UIDS: 'uid-A', DATABASE_URL_API: 'postgresql://u:p@h/db' };

  it('aud=my-buffett-dev, iss=https://securetoken.google.com/my-buffett-dev 토큰만 통과, 다른 프로젝트 토큰은 401', async () => {
    const config = loadConfig(env)!;
    expect(config.projectId).toBe('my-buffett-dev');
    const t = testDeps({ config });
    const h = createHandler(t.deps);
    const good = await makeToken({ claims: { aud: 'my-buffett-dev', iss: 'https://securetoken.google.com/my-buffett-dev' } });
    const otherProject = await makeToken(); // aud·iss = mb-test-project
    const audOnly = await makeToken({ claims: { aud: 'my-buffett-dev' } });
    expect((await h(req('/auth/me', { token: good }))).status).toBe(200);
    expect((await h(req('/auth/me', { token: otherProject }))).status).toBe(401);
    expect((await h(req('/auth/me', { token: audOnly }))).status).toBe(401);
  });
});

// 운영 설정(배포 전 준비, 2026-12-07). 실제 운영 UID 는 코드에 두지 않고 같은 형식(영숫자 28자)의 가상 UID 를 쓴다.
describe('Firebase 프로젝트 my-buffett-prod 기준 검증(운영 준비)', () => {
  const PROD = 'my-buffett-prod';
  const PROD_ISS = `https://securetoken.google.com/${PROD}`;
  const UID = 'Pr0dUidAbCdEfGhIjKlMnOpQrStU'; // 28자 가상 UID
  const env: Env = { FIREBASE_PROJECT_ID: PROD, ALLOWED_UIDS: UID, DATABASE_URL_API: 'postgresql://mb_api:pw@h/db' };
  const prodToken = (claims: Record<string, unknown> = {}) => makeToken({ claims: { aud: PROD, iss: PROD_ISS, sub: UID, user_id: UID, ...claims } });

  it('운영 설정: 프로젝트 my-buffett-prod, 허용 UID 1개(가상 UID 형식 28자)', () => {
    expect(UID).toMatch(/^[A-Za-z0-9]{28}$/);
    const c = loadConfig(env)!;
    expect(c.projectId).toBe(PROD);
    expect([...c.allowedUids]).toEqual([UID]);
  });

  it('운영 토큰만 통과. 개발(my-buffett-dev)·시험 프로젝트 토큰, iss·aud 한쪽만 운영인 토큰은 401', async () => {
    const t = testDeps({ config: loadConfig(env)! });
    const h = createHandler(t.deps);
    const devIss = 'https://securetoken.google.com/my-buffett-dev';
    expect((await h(req('/auth/me', { token: await prodToken() }))).status).toBe(200);
    expect((await h(req('/auth/me', { token: await prodToken({ aud: 'my-buffett-dev', iss: devIss }) }))).status).toBe(401);
    expect((await h(req('/auth/me', { token: await prodToken({ aud: 'my-buffett-dev' }) }))).status).toBe(401);
    expect((await h(req('/auth/me', { token: await prodToken({ iss: devIss }) }))).status).toBe(401);
    expect((await h(req('/auth/me', { token: await makeToken({ claims: { sub: UID } }) }))).status).toBe(401); // mb-test-project
    expect(t.db.calls).toHaveLength(1); // 통과한 1건만 DB 호출
    expect(t.db.calls[0]![0]!.params).toEqual([UID, NOW - 100]); // 토큰 uid·auth_time 그대로
  });

  it('UID 정확 비교: 대소문자·앞뒤 공백·한 글자·앞부분만 같은 UID 는 403 not_allowed, 빈 sub 는 401, DB 0회', async () => {
    const t = testDeps({ config: loadConfig(env)! });
    const h = createHandler(t.deps);
    for (const sub of [UID.toLowerCase(), UID.toUpperCase(), ` ${UID}`, `${UID} `, `${UID.slice(0, -1)}X`, UID.slice(0, 20), 'Zz9Zz9Zz9Zz9Zz9Zz9Zz9Zz9Zz9Z']) {
      const res = await h(req('/auth/me', { token: await prodToken({ sub, user_id: sub }) }));
      expect(res.status, JSON.stringify(sub)).toBe(403);
      expect(await res.json()).toEqual({ error: 'not_allowed' });
    }
    expect((await h(req('/auth/me', { token: await prodToken({ sub: '' }) }))).status).toBe(401);
    expect(t.db.calls).toHaveLength(0);
  });

  it('만료된 운영 토큰 → 401 token_expired, DB 0회', async () => {
    const t = testDeps({ config: loadConfig(env)! });
    const res = await createHandler(t.deps)(req('/auth/me', { token: await prodToken({ exp: NOW - 31, iat: NOW - 3700 }) }));
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ error: 'token_expired' });
    expect(t.db.calls).toHaveLength(0);
  });

  it('허용 UID 비어 있음·공백·쉼표만·128자 초과 → 설정 거부(null), 인증 API 500', async () => {
    for (const ALLOWED_UIDS of [undefined, '', '  ', ',', ' , ', 'x'.repeat(129)]) {
      expect(loadConfig({ ...env, ALLOWED_UIDS }), String(ALLOWED_UIDS)).toBeNull();
    }
    expect(loadConfig({ ...env, ALLOWED_UIDS: ` ${UID} ,` })!.allowedUids).toEqual(new Set([UID])); // 앞뒤 공백·빈 항목은 정리
    const t = testDeps({ config: loadConfig({ ...env, ALLOWED_UIDS: '' }) });
    const res = await createHandler(t.deps)(req('/auth/me', { token: await prodToken() }));
    expect(res.status).toBe(500);
    expect(t.db.calls).toHaveLength(0);
  });

  it('CORS 허용 출처 미확정(빈 값) 또는 "*" → CORS 헤더 없음(전체 허용 없음)', async () => {
    for (const raw of ['', '*', 'https://*.example.com', 'null']) {
      expect(parseOrigins(raw).size, raw).toBe(0);
      const t = testDeps({ config: loadConfig(env)!, allowedOrigins: parseOrigins(raw) });
      const res = await createHandler(t.deps)(req('/auth/me', { token: await prodToken(), headers: { origin: 'https://evil.example' } }));
      expect(res.headers.get('access-control-allow-origin')).toBeNull();
    }
  });
});

void FakeDb;
