// 시험 데이터 정리(개발 DB, 소유자). 이름이 접두어로 시작하는 계좌·자산과 거기에 딸린 행만 지운다.
//
//   node scripts/e2e-data-cleanup.mjs status  [--prefix E2E-]          # READ ONLY: 대상·연결 점검
//   node scripts/e2e-data-cleanup.mjs delete --confirm [--prefix E2E-] # 삭제(한 트랜잭션)
//
// 안전장치: 시험 계좌의 거래가 시험 자산이 아닌 자산을 가리키거나, 시험이 아닌 계좌의 거래·계획이 시험 자산을
// 가리키면(실제 데이터와 연결) 아무것도 지우지 않고 멈춘다. 거래 수정 이력·시세는 외래키 CASCADE 로 함께 지워진다.
// 개발 DB(env/db.dev.env 의 DATABASE_URL_DEV)만 쓴다. 주소·UID 는 출력하지 않는다.
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { neon } from '@neondatabase/serverless';

const args = process.argv.slice(2);
const cmd = args[0];
const pi = args.indexOf('--prefix');
const prefix = pi >= 0 ? args[pi + 1] : 'E2E-';
if (!/^E2E-[A-Z-]*$/.test(prefix)) {
  console.error('접두어는 E2E- 로 시작해야 합니다(실제 데이터 보호)');
  process.exit(64);
}
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const line = readFileSync(resolve(root, 'env', 'db.dev.env'), 'utf8').split(/\r?\n/).find((l) => /^\s*DATABASE_URL_DEV\s*=/.test(l));
const sql = neon(line.slice(line.indexOf('=') + 1).trim().replace(/^["']|["']$/g, ''));
const like = `${prefix}%`;

const ACC = 'select id from account where name like $1';
const AST = 'select id from asset where name like $1';
const counts = [
  ['시험 계좌', `select count(*)::int as n from account where name like $1`],
  ['시험 자산', `select count(*)::int as n from asset where name like $1`],
  ['시험 계좌의 거래(삭제 표시 포함)', `select count(*)::int as n from txn where account_id in (${ACC})`],
  ['시험 자산의 시세', `select count(*)::int as n from price_daily where asset_id in (${AST})`],
  ['연결 위험: 시험 계좌 거래 → 시험 아닌 자산', `select count(*)::int as n from txn where account_id in (${ACC}) and asset_id is not null and asset_id not in (${AST})`],
  ['연결 위험: 시험 아닌 계좌 거래 → 시험 자산', `select count(*)::int as n from txn where asset_id in (${AST}) and account_id not in (${ACC})`],
  ['연결 위험: 계획 항목 → 시험 자산', `select count(*)::int as n from plan_item where asset_id in (${AST})`],
];

async function status() {
  const res = await sql.transaction(counts.map(([, q]) => sql.query(q, [like])), { readOnly: true });
  const out = Object.fromEntries(counts.map(([k], i) => [k, res[i][0].n]));
  for (const [k, v] of Object.entries(out)) console.log(`  ${k}: ${v}`);
  return out;
}

try {
  console.log(`접두어 '${prefix}'`);
  const s = await status();
  const risky = Object.entries(s).filter(([k, v]) => k.startsWith('연결 위험') && v > 0);
  if (cmd === 'delete') {
    if (!args.includes('--confirm')) throw new Error('삭제는 --confirm 이 필요합니다');
    if (risky.length > 0) throw new Error('실제 데이터와 연결된 시험 데이터가 있어 삭제하지 않았습니다');
    await sql.transaction([
      sql.query(`delete from txn where account_id in (${ACC})`, [like]),
      sql.query('delete from asset where name like $1', [like]),
      sql.query('delete from account where name like $1', [like]),
    ]);
    console.log('삭제 완료. 남은 대상:');
    const after = await status();
    if (after['시험 계좌'] + after['시험 자산'] + after['시험 계좌의 거래(삭제 표시 포함)'] > 0) throw new Error('정리 후에도 남았습니다');
  } else if (cmd !== 'status') {
    console.error('사용법: status | delete --confirm [--prefix E2E-]');
    process.exitCode = 64;
  }
} catch (e) {
  console.error(`실패: ${e.code ?? ''} ${e.message}`);
  process.exitCode = 1;
}
