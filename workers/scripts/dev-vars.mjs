// 로컬 `wrangler dev` 용 workers/.dev.vars(git 제외)를 만든다. 배포 Secret 이 아니다.
//
//   powershell.exe -NoProfile -Command Get-Clipboard | node scripts/dev-vars.mjs        # UID 는 표준 입력(클립보드)
//   node scripts/dev-vars.mjs --uid-from-db                                             # 또는 DB 의 활성 사용자 UID
//   옵션: --force(덮어쓰기) --out <경로> --env-file <경로>(시험용)
//
// 넣는 값:
//   ALLOWED_UIDS     = 표준 입력의 Firebase UID(명령 인수·셸 기록에 남기지 않음)
//   DATABASE_URL_API = env/db.dev.env 의 DATABASE_URL_DEV 에서 사용자·비밀번호만 mb_api / MB_API_PASSWORD 로 바꾼 주소
//   ALLOWED_ORIGINS  = http://localhost:5180 (flutter run --web-port 5180)
// 출력에는 UID 의 앞 6자…뒤 4자와 길이만 보이고, 주소·비밀번호는 보이지 않는다.
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const opt = (name, dflt) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : dflt;
};
const envFile = opt('--env-file', resolve(here, '..', '..', 'env', 'db.dev.env'));
const out = opt('--out', resolve(here, '..', '.dev.vars'));
const ORIGIN = 'http://localhost:5180';

const fail = (msg, code = 2) => {
  console.error(msg);
  process.exit(code);
};
const mask = (u) => (u.length <= 10 ? `***(${u.length}자)` : `${u.slice(0, 6)}…${u.slice(-4)} (${u.length}자)`);

const env = readFileSync(envFile, 'utf8').split(/\r?\n/);
const get = (k) => {
  const l = env.find((x) => new RegExp(`^\\s*${k}\\s*=`).test(x));
  return l ? l.slice(l.indexOf('=') + 1).trim().replace(/^["']|["']$/g, '') : '';
};
const dev = get('DATABASE_URL_DEV');
const pw = get('MB_API_PASSWORD');
if (!dev) fail('DATABASE_URL_DEV 가 없습니다');
if (!pw) fail('MB_API_PASSWORD 가 없습니다(승인 후 scripts/mb-api-password.mjs create)');
if (existsSync(out) && !args.includes('--force')) fail(`${out} 이 이미 있습니다(--force 로 덮어쓰기)`);

// --uid-from-db: 개발 DB 에 등록된 활성 사용자(1명) UID 를 소유자 READ ONLY 조회로 읽는다(클립보드 불필요)
let uid;
if (args.includes('--uid-from-db')) {
  const { neon } = await import('@neondatabase/serverless');
  const sql = neon(dev);
  const [rows] = await sql.transaction([sql.query("select uid from mb_private.app_user where status = 'active'")], { readOnly: true });
  if (rows.length !== 1) fail(`활성 사용자가 ${rows.length}명이라 UID 를 정할 수 없습니다(1명이어야 함)`);
  uid = rows[0].uid;
} else {
  uid = readFileSync(0, 'utf8').replace(/^﻿/, '').split(/\r?\n/)[0].trim();
}
if (uid.length < 1 || uid.length > 128 || !/^[\x21-\x7E]+$/.test(uid) || uid.startsWith('e2e-test-')) {
  // 클립보드에 다른 내용이 있을 수 있으므로 형식이 틀리면 일부도 보여 주지 않는다
  fail('표준 입력이 UID 형식이 아닙니다(1~128자, 공백·비ASCII 없음, 시험 접두어 아님). 앱의 UID 복사 버튼으로 다시 복사하세요.');
}

const u = new URL(dev);
u.username = 'mb_api';
u.password = pw;
const body = [
  '# 로컬 wrangler dev 전용(git 제외). 배포 Secret 아님. scripts/dev-vars.mjs 가 생성.',
  `ALLOWED_UIDS=${uid}`,
  `DATABASE_URL_API=${u.toString()}`,
  `ALLOWED_ORIGINS=${ORIGIN}`,
  '',
].join('\n');
writeFileSync(out, body, { mode: 0o600 });
console.log(`작성: ${out}`);
console.log(`  ALLOWED_UIDS=${mask(uid)} · DATABASE_URL_API=mb_api@(개발 DB, 값 비표시) · ALLOWED_ORIGINS=${ORIGIN}`);
