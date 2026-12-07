// 운영 API 배포 직후 점검(쓰기 없음, 토큰 없음). 인증이 필요한 업무 요청은 보내지 않는다.
//
//   node scripts/prod-smoke.mjs <API 주소>            예: https://my-buffett-api.<하위 도메인>.workers.dev
//   옵션: --origin <허용 출처>(기본 https://pajussanai.github.io)  --expect-configured(Secret 등록 뒤: 토큰 없는 요청이 401 이어야 함)
//
// 확인:
//   1) /health 200 + 보안 헤더(no-store, nosniff)
//   2) Pages 출처 사전 요청(OPTIONS) → 204 + Allow-Origin=Pages 출처, 허용 메서드·헤더, credentials 없음
//   3) 다른 출처 사전 요청 → Allow-Origin 없음(브라우저 차단)
//   4) 토큰 없는 /auth/me → 401 missing_token(Secret 등록 전이면 500 server_misconfigured), 오류에도 Pages 출처 CORS
//   5) 위조 토큰 → 401, 없는 경로 → 404
// 실패하면 종료 코드 1.
const args = process.argv.slice(2);
const base = (args.find((a) => !a.startsWith('--') && /^https?:\/\//.test(a)) ?? '').replace(/\/+$/, '');
const opt = (n, d) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : d; };
const ORIGIN = opt('--origin', 'https://pajussanai.github.io');
const configured = args.includes('--expect-configured');
if (!base) { console.error('사용법: node scripts/prod-smoke.mjs <API 주소> [--origin <출처>] [--expect-configured]'); process.exit(64); }

const results = [];
const check = (name, ok, info = '') => { results.push({ name, ok }); console.log(`${ok ? '통과' : '실패'}  ${name}${info ? ` — ${info}` : ''}`); };
const call = (path, init = {}) => fetch(base + path, { redirect: 'manual', ...init });

const health = await call('/health');
check('/health 200', health.status === 200, `status ${health.status}`);
check('/health 보안 헤더', health.headers.get('cache-control') === 'no-store' && health.headers.get('x-content-type-options') === 'nosniff');

const pre = await call('/txns', { method: 'OPTIONS', headers: { origin: ORIGIN, 'access-control-request-method': 'POST', 'access-control-request-headers': 'authorization, content-type' } });
check('허용 출처 사전 요청 204', pre.status === 204, `status ${pre.status}`);
check('허용 출처 Allow-Origin', pre.headers.get('access-control-allow-origin') === ORIGIN, String(pre.headers.get('access-control-allow-origin')));
check('허용 메서드', pre.headers.get('access-control-allow-methods') === 'GET, POST, OPTIONS', String(pre.headers.get('access-control-allow-methods')));
check('허용 헤더', pre.headers.get('access-control-allow-headers') === 'authorization, content-type');
check('credentials 허용 없음', pre.headers.get('access-control-allow-credentials') === null);

for (const evil of ['https://evil.example', `${ORIGIN}.evil.example`, ORIGIN.replace('https://', 'http://'), 'null']) {
  const r = await call('/auth/me', { method: 'OPTIONS', headers: { origin: evil, 'access-control-request-method': 'GET' } });
  check(`다른 출처 차단: ${evil}`, r.headers.get('access-control-allow-origin') === null && r.headers.get('access-control-allow-methods') === null);
}

const me = await call('/auth/me', { headers: { origin: ORIGIN } });
const meBody = await me.json().catch(() => ({}));
const expected = configured ? [401, 'missing_token'] : [[401, 'missing_token'], [500, 'server_misconfigured']];
const meOk = configured
  ? me.status === 401 && meBody.error === 'missing_token'
  : expected.some(([s, c]) => me.status === s && meBody.error === c);
check(`토큰 없는 /auth/me → ${configured ? '401 missing_token' : '401 missing_token 또는(Secret 전) 500 server_misconfigured'}`, meOk, `${me.status} ${meBody.error}`);
check('오류 응답에도 Pages 출처 CORS', me.headers.get('access-control-allow-origin') === ORIGIN);

const forged = await call('/auth/me', { headers: { authorization: 'Bearer aaa.bbb.ccc' } });
const forgedBody = await forged.json().catch(() => ({}));
check('위조 토큰 거부', configured ? forged.status === 401 : [401, 500].includes(forged.status), `${forged.status} ${forgedBody.error}`);
const nf = await call('/no-such-route');
check('없는 경로 404', nf.status === 404, `status ${nf.status}`);

const failed = results.filter((r) => !r.ok).length;
console.log(`\n${results.length - failed}/${results.length} 통과`);
process.exit(failed ? 1 : 0);
