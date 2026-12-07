// 운영 API 설정(wrangler.prod.jsonc): 개발 설정과 분리, 비밀값·전체 허용 CORS·수집 설정 없음
import devConfig from '../wrangler.jsonc?raw';
import prodConfig from '../wrangler.prod.jsonc?raw';
import { describe, expect, it } from 'vitest';
import { createHandler, type Env, loadConfig, parseOrigins } from '../src/app';
import { makeToken, req, testDeps } from './helpers';

/** jsonc → 객체(줄 주석 제거. 값 안의 // 는 "https://" 처럼 따옴표 안에만 있으므로 줄 앞쪽 주석만 지운다) */
function parseJsonc(text: string): Record<string, unknown> {
  const stripped = text
    .split(/\r?\n/)
    .map((l) => l.replace(/^\s*\/\/.*$/, ''))
    .join('\n');
  return JSON.parse(stripped) as Record<string, unknown>;
}

describe('wrangler.prod.jsonc', () => {
  const prod = parseJsonc(prodConfig);
  const dev = parseJsonc(devConfig);
  const vars = prod.vars as Record<string, string>;

  it('운영 Firebase 프로젝트·API 진입점, 개발 설정은 개발 프로젝트 그대로', () => {
    expect(prod.name).toBe('my-buffett-api');
    expect(prod.main).toBe('src/index.ts');
    expect(vars.FIREBASE_PROJECT_ID).toBe('my-buffett-prod');
    expect((dev.vars as Record<string, string>).FIREBASE_PROJECT_ID).toBe('my-buffett-dev');
    expect(prod.preview_urls).toBe(false);
    expect(prod.compatibility_date).toBe(dev.compatibility_date);
  });

  it('공개 변수는 FIREBASE_PROJECT_ID·ALLOWED_ORIGINS 뿐(비밀값은 secret 으로만)', () => {
    expect(Object.keys(vars).sort()).toEqual(['ALLOWED_ORIGINS', 'FIREBASE_PROJECT_ID']);
    expect(prodConfig).not.toMatch(/postgres(ql)?:\/\/[^\s"<]+@/i);
    expect(prodConfig).not.toMatch(/npg_[A-Za-z0-9]{8,}|PRIVATE KEY/);
    expect(prodConfig).not.toMatch(/"(DATABASE_URL\w*|ALLOWED_UIDS|ADMIN_TOKEN)"\s*:/);
  });

  it('CORS: "*" 없음, 넣어 둔 출처는 모두 정확한 https 출처', () => {
    const origins = vars.ALLOWED_ORIGINS;
    expect(typeof origins).toBe('string');
    expect(origins).not.toContain('*');
    const raw = (origins ?? '').split(',').map((s) => s.trim()).filter(Boolean);
    expect(parseOrigins(origins).size).toBe(raw.length); // 형식 오류로 버려지는 값 없음
    for (const o of raw) expect(o).toMatch(/^https:\/\/[a-z0-9.-]+$/);
  });

  it('수집 Cron·수집 비밀값·관리 경로 없음', () => {
    expect(prodConfig).not.toMatch(/triggers|crons|INGEST|TIINGO|DATAGOKR|KOREAEXIM/);
  });
});

// ───────────── 운영 설정값 그대로 만든 처리기: CORS(GitHub Pages)·운영 토큰·UID·본문 user_id ─────────────
describe('운영 설정으로 만든 API(모의 DB·모의 인증서)', () => {
  const PAGES = 'https://pajussanai.github.io';
  const prod = parseJsonc(prodConfig);
  const vars = prod.vars as Record<string, string>;
  const UID = 'Pr0dUidAbCdEfGhIjKlMnOpQrStU'; // 가상 UID(실제 UID 아님)
  const env: Env = { ...vars, ALLOWED_UIDS: UID, DATABASE_URL_API: 'postgresql://mb_api:pw@db.example/neondb' };
  const ISS = `https://securetoken.google.com/${vars.FIREBASE_PROJECT_ID}`;
  const token = (claims: Record<string, unknown> = {}) =>
    makeToken({ claims: { aud: vars.FIREBASE_PROJECT_ID, iss: ISS, sub: UID, user_id: UID, ...claims } });
  const make = () => {
    const t = testDeps({ config: loadConfig(env)!, allowedOrigins: parseOrigins(env.ALLOWED_ORIGINS) });
    return { ...t, h: createHandler(t.deps) };
  };

  it('허용 출처는 GitHub Pages 출처 하나뿐(경로 없음)', () => {
    expect(vars.ALLOWED_ORIGINS).toBe(PAGES);
    expect([...parseOrigins(env.ALLOWED_ORIGINS)]).toEqual([PAGES]);
  });

  it('Pages 출처 사전 요청 → 204 + 허용 메서드·헤더(authorization, content-type), 자격 증명 허용 없음, 인증·DB 없음', async () => {
    const { h, db, certs } = make();
    const res = await h(req('/txns', { method: 'OPTIONS', headers: { origin: PAGES, 'access-control-request-method': 'POST', 'access-control-request-headers': 'authorization, content-type' } }));
    expect(res.status).toBe(204);
    expect(res.headers.get('access-control-allow-origin')).toBe(PAGES);
    expect(res.headers.get('access-control-allow-methods')).toBe('GET, POST, OPTIONS');
    expect(res.headers.get('access-control-allow-headers')).toBe('authorization, content-type');
    expect(res.headers.get('access-control-allow-credentials')).toBeNull();
    expect([db.calls.length, certs.calls]).toEqual([0, 0]);
  });

  it('비슷하지만 다른 출처는 사전 요청·실제 요청 모두 Allow-Origin 없음', async () => {
    const { h } = make();
    const bad = [
      'http://pajussanai.github.io', // http
      'https://pajussanai.github.io.evil.example', // 접미사
      'https://evil-pajussanai.github.io',
      'https://other.github.io',
      'https://pajussanai.github.io:8443', // 다른 포트
      'null',
      'https://my-buffett-api.workers.dev',
      'http://localhost:5180', // 개발 출처는 운영에 없음
    ];
    for (const origin of bad) {
      const pre = await h(req('/auth/me', { method: 'OPTIONS', headers: { origin, 'access-control-request-method': 'GET' } }));
      expect(pre.headers.get('access-control-allow-origin'), origin).toBeNull();
      expect(pre.headers.get('access-control-allow-methods'), origin).toBeNull();
      const real = await h(req('/auth/me', { token: await token(), headers: { origin } }));
      expect(real.headers.get('access-control-allow-origin'), origin).toBeNull();
    }
  });

  it('운영 토큰 + Pages 출처 → 200, 첫 SQL 은 토큰 uid 로 mb_begin_request(엄격), 설정의 DB 주소 사용', async () => {
    const { h, db, dbUrls } = make();
    const res = await h(req('/auth/me', { token: await token(), headers: { origin: PAGES } }));
    expect(res.status).toBe(200);
    expect(res.headers.get('access-control-allow-origin')).toBe(PAGES);
    expect(db.calls[0]![0]!.text).toBe('select mb_begin_request($1, $2, true) as status');
    expect(db.calls[0]![0]!.params[0]).toBe(UID);
    expect(dbUrls).toEqual([env.DATABASE_URL_API]);
  });

  it('부정: 토큰 없음·형식 오류·만료·DEV 프로젝트 토큰·허용 밖 UID → 401/403, DB 0회, 오류에도 Pages 출처 CORS', async () => {
    const { h, db, clock } = make();
    const o = { origin: PAGES };
    const cases: [Request, number, string][] = [
      [req('/portfolio', { headers: o }), 401, 'missing_token'],
      [req('/portfolio', { headers: { ...o, authorization: 'Basic abc' } }), 401, 'malformed_token'],
      [req('/portfolio', { headers: o, token: 'a.b' }), 401, 'malformed_token'],
      [req('/portfolio', { headers: o, token: await token({ aud: 'my-buffett-dev', iss: 'https://securetoken.google.com/my-buffett-dev' }) }), 401, 'invalid_token'],
      [req('/portfolio', { headers: o, token: await token({ sub: 'SomeoneElseUid0000000000000', user_id: 'x' }) }), 403, 'not_allowed'],
      [req('/portfolio', { headers: o, token: await token({ exp: clock.sec() - 3600, iat: clock.sec() - 7200, auth_time: clock.sec() - 7200 }) }), 401, 'token_expired'],
    ];
    for (const [r, status, code] of cases) {
      const res = await h(r);
      expect([res.status, ((await res.json()) as { error: string }).error], code).toEqual([status, code]);
      expect(res.headers.get('access-control-allow-origin')).toBe(PAGES);
    }
    expect(db.calls).toHaveLength(0);
  });

  it('부정: 본문·헤더·쿼리에 다른 UID 를 넣어도 DB 에는 토큰 uid 만 간다', async () => {
    const { h, db } = make();
    const res = await h(req('/accounts?user_id=OTHER', {
      method: 'POST', token: await token(),
      headers: { origin: PAGES, 'content-type': 'application/json', 'x-user-id': 'OTHER' },
      body: JSON.stringify({ name: 'a', institution: 'bank', account_type: 'bank', user_id: 'OTHER', uid: 'OTHER' }),
    }));
    expect(res.status).toBeLessThan(500);
    const params = db.calls.flat().flatMap((s) => s.params);
    expect(params).toContain(UID);
    expect(params).not.toContain('OTHER');
    expect(db.calls.flat().map((s) => s.text).join('\n')).not.toMatch(/user_id\s*=\s*\$/);
  });
});
