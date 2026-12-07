// mb_api 실제 연결 시험(test/mb-api-real.test.ts)용 시험 데이터 준비·정리 — 개발 DB 전용.
//
//   node scripts/mb-api-e2e-fixture.mjs status                 # 읽기 전용(READ ONLY 트랜잭션)
//   node scripts/mb-api-e2e-fixture.mjs setup   --confirm      # 소유자 쓰기: 시험 사용자·데이터 추가
//   node scripts/mb-api-e2e-fixture.mjs cleanup --confirm      # 소유자 쓰기: 시험 사용자·데이터만 삭제
//
// 원칙
//   · 시험 사용자 UID 는 모두 'e2e-test-' 로 시작한다. 쓰기·삭제는 이 접두어 행에만 한다(WHERE 조건으로 강제).
//   · setup 은 활성 사용자가 이미 있으면(실제 사용자 등록 후) 멈춘다. 활성 사용자는 DB 가 1명으로 제한하므로
//     실제 사용자를 비활성화해야만 시험할 수 있는데, 기존 사용자 데이터·상태는 바꾸지 않는다.
//   · 쓰기 명령은 --confirm 이 있어야 실행한다(승인 후에만). 연결 문자열은 출력하지 않는다.
//   · 개발 DB(env/db.dev.env 의 DATABASE_URL_DEV)만 쓴다. 운영 주소는 읽지 않는다.
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { neon } from '@neondatabase/serverless';

const PREFIX = 'e2e-test-';
const A = `${PREFIX}A`;
const B = `${PREFIX}B`;
// 하위 → 상위 순서(외래키). 모든 행은 user_id 로 소유자가 정해진다(0004).
const USER_TABLES = [
  'txn_revision', 'opinion_outcome', 'plan_item', 'evidence', 'asset_opinion', 'txn', 'snapshot_position',
  'benchmark', 'watchlist', 'manual_valuation', 'price_daily', 'monthly_plan', 'analysis_run', 'snapshot_daily',
  'monthly_summary', 'target_allocation', 'risk_policy', 'settings_history', 'account', 'asset',
];

function devUrl() {
  const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
  if (process.env.DATABASE_URL_DEV) return process.env.DATABASE_URL_DEV;
  const line = readFileSync(resolve(root, 'env', 'db.dev.env'), 'utf8')
    .split(/\r?\n/)
    .find((l) => /^\s*DATABASE_URL_DEV\s*=/.test(l));
  if (!line) throw new Error('env/db.dev.env 에 DATABASE_URL_DEV 가 없습니다');
  return line.slice(line.indexOf('=') + 1).trim().replace(/^["']|["']$/g, '');
}

const cmd = process.argv[2];
const confirmed = process.argv.includes('--confirm');
const sql = neon(devUrl());
const like = `${PREFIX}%`;

async function status() {
  const counts = USER_TABLES.map((t) => sql.query(`select '${t}' as t, count(*)::int as n from public.${t} where user_id like $1`, [like]));
  const res = await sql.transaction(
    [
      sql.query("select uid, status, revoked_after from mb_private.app_user where uid like $1 order by uid", [like]),
      sql.query("select count(*)::int as n from mb_private.app_user where status = 'active' and uid not like $1", [like]),
      ...counts,
    ],
    { readOnly: true },
  );
  const [users, otherActive, ...rest] = res;
  console.log('시험 사용자:', users.length ? users.map((u) => `${u.uid}(${u.status}, 폐기=${u.revoked_after})`).join(', ') : '없음');
  console.log('시험 외 활성 사용자 수:', otherActive[0].n);
  const nonZero = rest.map((r) => r[0]).filter((r) => r.n > 0);
  console.log('시험 데이터 행:', nonZero.length ? nonZero.map((r) => `${r.t}=${r.n}`).join(' ') : '없음');
  return { users: users.length, otherActive: otherActive[0].n, rows: nonZero.reduce((s, r) => s + r.n, 0) };
}

async function setup() {
  const st = await status();
  if (st.otherActive > 0) throw new Error('시험 외 활성 사용자가 있어 중단합니다(활성 1명 제약, 기존 사용자 상태는 바꾸지 않음)');
  if (st.users > 0 || st.rows > 0) throw new Error('이전 시험 데이터가 남아 있습니다. cleanup --confirm 을 먼저 실행하세요');
  // 한 트랜잭션: 사용자 A(활성) · B(비활성) 와 각자의 계좌·자산·설정 1행씩
  await sql.transaction([
    sql.query("insert into mb_private.app_user (uid, status) values ($1, 'active'), ($2, 'disabled')", [A, B]),
    ...[A, B].flatMap((u) => [
      sql.query("insert into public.settings_history (user_id, effective_month, monthly_budget) values ($1, '2026-01-01', 100)", [u]),
      sql.query("insert into public.account (user_id, name, institution, account_type) values ($1, 'e2e', 'e2e', 'bank')", [u]),
      sql.query("insert into public.asset (user_id, name, currency, asset_class) values ($1, 'e2e', 'KRW', 'cash_equivalent')", [u]),
    ]),
  ]);
  console.log('setup 완료');
  await status();
}

async function cleanup() {
  await sql.transaction([
    ...USER_TABLES.map((t) => sql.query(`delete from public.${t} where user_id like $1`, [like])),
    sql.query('delete from mb_private.app_user where uid like $1', [like]),
  ]);
  console.log('cleanup 완료');
  const st = await status();
  if (st.users > 0 || st.rows > 0) throw new Error('정리 후에도 시험 데이터가 남았습니다');
}

try {
  if (cmd === 'status') await status();
  else if ((cmd === 'setup' || cmd === 'cleanup') && !confirmed) {
    console.error(`${cmd} 는 소유자 쓰기입니다. 승인 후 --confirm 을 붙여 실행하세요.`);
    process.exitCode = 2;
  } else if (cmd === 'setup') await setup();
  else if (cmd === 'cleanup') await cleanup();
  else {
    console.error('사용법: node scripts/mb-api-e2e-fixture.mjs status | setup --confirm | cleanup --confirm');
    process.exitCode = 64;
  }
} catch (e) {
  // 드라이버 오류 메시지에는 연결 문자열이 들어가지 않는다. code(SQLSTATE)와 메시지만 출력.
  console.error(`실패: ${e.code ?? ''} ${e.message}`);
  process.exitCode = 1;
}
