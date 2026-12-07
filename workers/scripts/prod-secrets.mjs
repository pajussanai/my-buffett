// 운영 API Worker(my-buffett-api, wrangler.prod.jsonc) Secret 준비·점검·등록. 값은 화면·로그·파일·명령행 인자에 남기지 않는다.
//
//   node scripts/prod-secrets.mjs check                   # 기본. 값을 메모리에서 만들고 형식·대상 DB·mb_api 접속(READ ONLY)을 점검
//   node scripts/prod-secrets.mjs put --approve-prod      # 승인 후에만: wrangler secret bulk 로 두 값을 한 번에 등록(표준 입력, BOM 없음)
//   옵션: --env-file <경로>(기본 ../env/db.prod.env)
//
// 만드는 값:
//   DATABASE_URL_API = env/db.prod.env 의 DATABASE_URL_PROD 에서 사용자·비밀번호만 mb_api / MB_API_PASSWORD 로 바꾼 주소
//                      (같은 호스트·DB·sslmode·channel_binding)
//   ALLOWED_UIDS     = 운영 DB mb_private.app_user 의 활성 사용자 UID(소유자 READ ONLY 조회). DB 허용 목록과 항상 같다.
//
// 안전장치:
//   - 대상 호스트 지문이 운영(f7e64bb4)이 아니면 중단(개발 DB 주소로 운영 Secret 을 만들지 않음)
//   - 값은 ASCII·BOM 없음·공백 없음 검사. 등록은 JSON.stringify → Buffer 로 표준 입력에 넣는다(PowerShell 파이프 금지 사유: BOM)
//   - put 은 --approve-prod 없으면 거부. Worker 가 먼저 배포돼 있어야 한다(없으면 wrangler 가 새 Worker 를 만들 수 있으므로 중단)
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const workersDir = resolve(here, '..');
const args = process.argv.slice(2);
const cmd = args[0] && !args[0].startsWith('--') ? args[0] : 'check';
const opt = (n, d) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : d; };
const envFile = opt('--env-file', resolve(workersDir, '..', 'env', 'db.prod.env'));
const PROD_FP = 'f7e64bb4';
const DEV_FP = 'd57e952c';
const CONFIG = 'wrangler.prod.jsonc';
const WORKER = 'my-buffett-api';

const fail = (msg, code = 2) => { console.error(`중단: ${msg}`); process.exit(code); };
const fingerprint = (host) => {
  let h = 0x811c9dc5;
  for (const c of host.toLowerCase()) h = Math.imul(h ^ c.charCodeAt(0), 0x01000193) >>> 0;
  return h.toString(16).padStart(8, '0');
};
const mask = (u) => `(${u.length}자)`; // UID 는 일부도 출력하지 않는다
const cleanAscii = (v) => /^[\x21-\x7E]+$/.test(v) && v.charCodeAt(0) !== 0xfeff;

// ── 1) 로컬 파일에서 값 읽기(출력 없음)
const lines = readFileSync(envFile, 'utf8').replace(/^﻿/, '').split(/\r?\n/);
const get = (k) => {
  const l = lines.find((x) => new RegExp(`^\\s*${k}\\s*=`).test(x));
  return l ? l.slice(l.indexOf('=') + 1).trim().replace(/^["']|["']$/g, '') : '';
};
const owner = get('DATABASE_URL_PROD');
const pw = get('MB_API_PASSWORD');
if (!owner) fail('DATABASE_URL_PROD 가 없습니다');
if (!pw) fail('MB_API_PASSWORD 가 없습니다');
if (!cleanAscii(owner) || !cleanAscii(pw)) fail('env 파일 값에 공백·비ASCII·BOM 이 있습니다');

const ownerUrl = new URL(owner);
const fp = fingerprint(ownerUrl.hostname);
if (fp === DEV_FP) fail('개발 DB 주소입니다');
if (fp !== PROD_FP) fail(`운영 DB 지문이 아닙니다(${fp})`);
if (ownerUrl.username === 'mb_api') fail('DATABASE_URL_PROD 가 소유자 주소가 아닙니다');

const apiUrl = new URL(owner);
apiUrl.username = 'mb_api';
apiUrl.password = pw;
const DATABASE_URL_API = apiUrl.toString();
if (!/^postgres(ql)?:\/\/[^\s]+$/.test(DATABASE_URL_API)) fail('DATABASE_URL_API 형식 오류');
if (apiUrl.searchParams.get('sslmode') !== 'require') fail('sslmode=require 가 아닙니다');

// ── 2) 허용 UID: 운영 DB 활성 사용자(소유자 READ ONLY)
const { neon } = await import('@neondatabase/serverless');
const ownerSql = neon(owner);
const [users, ro1] = await ownerSql.transaction([
  ownerSql.query("select uid from mb_private.app_user where status = 'active' order by uid"),
  ownerSql.query("select current_setting('transaction_read_only') as ro"),
], { readOnly: true });
if (ro1[0].ro !== 'on') fail('READ ONLY 트랜잭션이 아닙니다');
const uids = users.map((r) => r.uid);
if (uids.length === 0) fail('운영 DB 에 활성 사용자가 없습니다');
for (const u of uids) if (!/^[A-Za-z0-9]{20,128}$/.test(u) || u.startsWith('e2e-test-')) fail(`허용 UID 형식 오류: ${mask(u)}`);
const ALLOWED_UIDS = uids.join(',');

// ── 3) mb_api 로 실제 접속(READ ONLY): 역할·속성·권한 요약
const apiSql = neon(DATABASE_URL_API);
const [who, attrs, privs] = await apiSql.transaction([
  apiSql.query("select current_user as u, current_setting('transaction_read_only') as ro"),
  apiSql.query("select rolsuper, rolbypassrls, rolcreaterole, rolcreatedb, rolreplication from pg_roles where rolname = current_user"),
  apiSql.query(`select
      has_schema_privilege('mb_private', 'USAGE') as private_usage,
      has_table_privilege('ingest_log', 'SELECT') as ingest_log_read,
      has_table_privilege('schema_migrations', 'SELECT') as migrations_read,
      has_table_privilege('instrument_price_daily', 'INSERT') as price_write,
      has_schema_privilege('public', 'CREATE') as ddl_create,
      (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public' and c.relkind = 'r' and has_table_privilege(c.oid, 'TRUNCATE'))::int as truncate_tables`),
], { readOnly: true });
const w = who[0];
const a = attrs[0];
const p = privs[0];

console.log('운영 API Secret 점검(값 비표시)');
console.log(`  대상 DB 지문 ${fp}(운영) · sslmode=require · channel_binding=${apiUrl.searchParams.get('channel_binding') ?? '(없음)'}`);
console.log(`  DATABASE_URL_API: 사용자 mb_api · 길이 ${DATABASE_URL_API.length} · ASCII ${cleanAscii(DATABASE_URL_API)}`);
console.log(`  ALLOWED_UIDS: 활성 사용자 ${uids.length}명 [${uids.map(mask).join(', ')}] · ASCII ${cleanAscii(ALLOWED_UIDS)}`);
console.log(`  mb_api 접속: current_user=${w.u} · read_only=${w.ro}`);
console.log(`  mb_api 속성: super ${a.rolsuper} · bypassrls ${a.rolbypassrls} · createrole ${a.rolcreaterole} · createdb ${a.rolcreatedb} · replication ${a.rolreplication}`);
console.log(`  mb_api 권한: 비공개 스키마 ${p.private_usage} · ingest_log 읽기 ${p.ingest_log_read} · schema_migrations 읽기 ${p.migrations_read} · 시세 쓰기 ${p.price_write} · CREATE ${p.ddl_create} · TRUNCATE 표 ${p.truncate_tables}`);
const bad = w.u !== 'mb_api' || w.ro !== 'on' || a.rolsuper || a.rolbypassrls || a.rolcreaterole || a.rolcreatedb || a.rolreplication
  || p.private_usage || p.ingest_log_read || p.migrations_read || p.price_write || p.ddl_create || p.truncate_tables !== 0;
if (bad) fail('mb_api 점검 실패(위 값 확인)');
console.log('  점검 통과');

if (cmd === 'check') process.exit(0);
if (cmd !== 'put') fail(`알 수 없는 명령: ${cmd}`);
if (!args.includes('--approve-prod')) fail('운영 Secret 등록은 --approve-prod 가 있어야 합니다(사용자 승인 후)');

// ── 4) 등록: Worker 가 이미 있는지 확인(없으면 wrangler 가 새 Worker 를 만들 수 있으므로 중단)
const npx = process.platform === 'win32' ? 'npx.cmd' : 'npx';
const list = spawnSync(npx, ['wrangler', 'secret', 'list', '-c', CONFIG, '--format', 'json'], { cwd: workersDir, encoding: 'utf8', shell: process.platform === 'win32' });
if (list.status !== 0) fail(`${WORKER} 의 Secret 목록을 읽지 못했습니다(Worker 를 먼저 배포하세요). 종료 코드 ${list.status}`);
const before = JSON.parse(list.stdout.slice(list.stdout.indexOf('['))).map((s) => s.name).sort();
console.log(`  등록 전 Secret 이름: ${before.join(', ') || '(없음)'}`);

const payload = Buffer.from(JSON.stringify({ DATABASE_URL_API, ALLOWED_UIDS }), 'utf8');
if (payload[0] !== 0x7b) fail('입력 첫 바이트가 { 가 아닙니다(BOM 의심)');
const put = spawnSync(npx, ['wrangler', 'secret', 'bulk', '-c', CONFIG], { cwd: workersDir, input: payload, stdio: ['pipe', 'pipe', 'pipe'], shell: process.platform === 'win32' });
// wrangler 출력은 값이 섞일 가능성이 있으므로 그대로 내보내지 않는다(종료 코드와 이름 목록으로만 확인)
if (put.status !== 0) fail(`wrangler secret bulk 실패(종료 코드 ${put.status})`);
const after = spawnSync(npx, ['wrangler', 'secret', 'list', '-c', CONFIG, '--format', 'json'], { cwd: workersDir, encoding: 'utf8', shell: process.platform === 'win32' });
const names = JSON.parse(after.stdout.slice(after.stdout.indexOf('['))).map((s) => s.name).sort();
console.log(`  등록 후 Secret 이름: ${names.join(', ')}`);
if (!names.includes('DATABASE_URL_API') || !names.includes('ALLOWED_UIDS')) fail('Secret 이름 확인 실패');
console.log('  등록 완료(값은 출력하지 않음)');
