// Phase 7-2 시험 데이터 정리(개발 DB, 소유자). 시험은 실제 사용자 UID 로 실행되므로, 시험 데이터는 다음으로만 구분한다.
//   - 투자 설정: 적용 월이 2099-01-01 이후인 settings_history·target_allocation·risk_policy 행(실제 화면은 오늘 이전 월만 읽는다)
//   - 월별 계획: 계획 월이 2099-01-01 이후이고 params.e2e 가 'E2E-' 로 시작하는 monthly_plan(항목은 CASCADE)
//   - 시험 자산: 이름이 'E2E-PLAN' 으로 시작하는 asset
//
//   node scripts/e2e-plan-cleanup.mjs status            # READ ONLY: 대상·연결 위험 점검
//   node scripts/e2e-plan-cleanup.mjs delete --confirm  # 삭제(한 트랜잭션)
//
// 안전장치(하나라도 걸리면 아무것도 지우지 않고 멈춘다):
//   2099 이후 계획 중 e2e 표시가 없는 것, 시험 계획 항목을 가리키는 거래, 시험 자산의 거래·시세,
//   시험이 아닌 계획 항목이 시험 자산을 가리킴, 시험 계획 항목이 시험 자산이 아닌 자산을 가리킴.
// 승인·실행된 계획의 항목은 DB 트리거(plan_item_lock)가 삭제를 막으므로, 같은 트랜잭션에서 먼저 취소로 바꾼 뒤 지운다.
// 개발 DB(env/db.dev.env 의 DATABASE_URL_DEV)만 쓴다. 주소·UID 는 출력하지 않는다.
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { neon } from '@neondatabase/serverless';

const cmd = process.argv[2];
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const line = readFileSync(resolve(root, 'env', 'db.dev.env'), 'utf8').split(/\r?\n/).find((l) => /^\s*DATABASE_URL_DEV\s*=/.test(l));
const sql = neon(line.slice(line.indexOf('=') + 1).trim().replace(/^["']|["']$/g, ''));

const FROM = '2099-01-01';
const PLANS = `select id from monthly_plan where plan_month >= '${FROM}' and params->>'e2e' like 'E2E-%'`;
const ASSETS = "select id from asset where name like 'E2E-PLAN%'";
const counts = [
  ['시험 설정: 예산(2099~)', `select count(*)::int as n from settings_history where effective_month >= '${FROM}'`],
  ['시험 설정: 목표 비중(2099~)', `select count(*)::int as n from target_allocation where effective_month >= '${FROM}'`],
  ['시험 설정: 위험(2099~)', `select count(*)::int as n from risk_policy where effective_month >= '${FROM}'`],
  ['시험 계획', `select count(*)::int as n from (${PLANS}) p`],
  ['시험 계획 항목', `select count(*)::int as n from plan_item where plan_id in (${PLANS})`],
  ['시험 자산', `select count(*)::int as n from (${ASSETS}) a`],
];
const risks = [
  ['2099 이후 계획 중 e2e 표시 없음', `select count(*)::int as n from monthly_plan where plan_month >= '${FROM}' and coalesce(params->>'e2e', '') not like 'E2E-%'`],
  ['시험 계획 항목을 가리키는 거래', `select count(*)::int as n from txn where plan_item_id in (select id from plan_item where plan_id in (${PLANS}))`],
  ['시험 자산의 거래', `select count(*)::int as n from txn where asset_id in (${ASSETS})`],
  ['시험 자산의 시세', `select count(*)::int as n from price_daily where asset_id in (${ASSETS})`],
  ['시험 아닌 계획 항목 → 시험 자산', `select count(*)::int as n from plan_item where asset_id in (${ASSETS}) and plan_id not in (${PLANS})`],
  ['시험 계획 항목 → 시험 아닌 자산', `select count(*)::int as n from plan_item where plan_id in (${PLANS}) and asset_id not in (${ASSETS})`],
  ['시험 자산을 가리키는 관심 종목·기준 지표', `select (select count(*) from watchlist where asset_id in (${ASSETS})) + (select count(*) from benchmark where asset_id in (${ASSETS}))::int as n`],
];

async function status() {
  const all = [...counts, ...risks];
  const res = await sql.transaction(all.map(([, q]) => sql.query(q)), { readOnly: true });
  const n = res.map((r) => Number(r[0].n));
  all.forEach(([label], i) => console.log(`${label}: ${n[i]}`));
  return { targets: n.slice(0, counts.length), risk: n.slice(counts.length).reduce((s, x) => s + x, 0) };
}

if (cmd === 'status') {
  await status();
} else if (cmd === 'delete' && process.argv.includes('--confirm')) {
  const s = await status();
  if (s.risk > 0) {
    console.error('연결 위험이 있어 아무것도 지우지 않았습니다.');
    process.exit(2);
  }
  await sql.transaction([
    sql.query(`update monthly_plan set status = 'cancelled' where id in (${PLANS}) and status <> 'cancelled'`),
    sql.query(`delete from monthly_plan where id in (${PLANS})`),
    sql.query(`delete from settings_history where effective_month >= '${FROM}'`),
    sql.query(`delete from target_allocation where effective_month >= '${FROM}'`),
    sql.query(`delete from risk_policy where effective_month >= '${FROM}'`),
    sql.query(`delete from asset where id in (${ASSETS})`),
  ]);
  console.log('삭제 후:');
  const after = await status();
  if (after.targets.some((x) => x > 0)) process.exit(3);
} else {
  console.error('사용법: node scripts/e2e-plan-cleanup.mjs status | delete --confirm');
  process.exit(64);
}
