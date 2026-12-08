// 읽기 전용 운영 점검(PC 를 바꿔도 같은 명령). 쓰기·Cron 실행·API 호출·배포·Secret 변경 없음.
//
//   node scripts/ops-status.mjs prod                 # 운영 DB: Migration 버전, 사용자 데이터 건수, 시세·환율 최신일
//   node scripts/ops-status.mjs dev                  # 개발 DB: 사용자 수, 데이터 건수, E2E 시험 데이터 건수, 환율 범위
//   node scripts/ops-status.mjs ingest 2026-12-08    # 그날 정기 수집: Cloudflare 예약 실행(상태·CPU), ingest_log, 국내 2종목 가격일, 중복·재기록
//
// DB 는 env/db.prod.env(DATABASE_URL_PROD)·env/db.dev.env(DATABASE_URL_DEV) 의 소유자 주소로 READ ONLY 트랜잭션만 연다.
// 호스트 지문으로 운영(f7e64bb4)·개발(d57e952c)을 확인한다. 주소·토큰·UID 는 출력하지 않는다.
// Cloudflare 조회는 wrangler 로그인 토큰을 읽어 GraphQL 조회만 한다(만료 시 `npx wrangler whoami` 로 갱신).
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { neon } from '@neondatabase/serverless';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const [cmd, arg] = process.argv.slice(2);
const FP = { prod: 'f7e64bb4', dev: 'd57e952c' };

function db(kind) {
  const file = join(root, 'env', `db.${kind}.env`);
  const key = kind === 'prod' ? 'DATABASE_URL_PROD' : 'DATABASE_URL_DEV';
  if (!existsSync(file)) throw new Error(`${file} 가 없습니다(git 제외 파일 — PC 마다 따로 준비)`);
  const line = readFileSync(file, 'utf8').replace(/^﻿/, '').split(/\r?\n/).find((l) => l.startsWith(`${key}=`)) ?? '';
  const url = line.slice(key.length + 1).trim().replace(/^["']|["']$/g, '');
  if (!url) throw new Error(`${key} 가 없습니다`);
  let h = 0x811c9dc5;
  for (const c of new URL(url).hostname.toLowerCase()) h = Math.imul(h ^ c.charCodeAt(0), 0x01000193) >>> 0;
  const fp = h.toString(16).padStart(8, '0');
  if (fp !== FP[kind]) throw new Error(`${kind} DB 지문이 아닙니다(${fp})`);
  return neon(url);
}
async function readOnly(sql, queries) {
  const res = await sql.transaction([sql.query("select current_setting('transaction_read_only') ro"), ...queries.map((q) => sql.query(q))], { readOnly: true });
  if (res[0][0].ro !== 'on') throw new Error('READ ONLY 아님');
  return res.slice(1);
}

function cfToken() {
  const candidates = [
    process.env.APPDATA && join(process.env.APPDATA, 'xdg.config', '.wrangler', 'config', 'default.toml'),
    join(homedir(), '.config', '.wrangler', 'config', 'default.toml'),
    join(homedir(), '.wrangler', 'config', 'default.toml'),
  ].filter(Boolean);
  for (const f of candidates) {
    if (!existsSync(f)) continue;
    const t = readFileSync(f, 'utf8');
    const token = /^oauth_token\s*=\s*"([^"]+)"/m.exec(t)?.[1];
    const exp = /^expiration_time\s*=\s*"([^"]+)"/m.exec(t)?.[1];
    if (token) return { token, valid: !exp || Date.parse(exp) > Date.now() };
  }
  return null;
}

async function prod() {
  const [m, c] = await readOnly(db('prod'), [
    'select version from schema_migrations order by version',
    `select (select count(*) from account)::int 계좌, (select count(*) from asset)::int 자산, (select count(*) from txn)::int 거래,
      (select count(*) from price_daily)::int 직접가격, (select count(*) from settings_history)::int 월급예산, (select count(*) from target_allocation)::int 목표,
      (select count(*) from risk_policy)::int 위험, (select count(*) from monthly_plan)::int 계획,
      (select max(rate_date)::text from fx_daily) 환율최신, (select max(price_date)::text from instrument_price_daily) 시세최신`,
  ]);
  console.log('운영 DB(READ ONLY) · Migration', m.map((x) => x.version).join(','));
  console.log(JSON.stringify(c[0]));
}

async function dev() {
  const [c, fx] = await readOnly(db('dev'), [
    `select (select count(*) from mb_private.app_user where status = 'active')::int 활성사용자,
      (select count(*) from account where name not like 'E2E-%')::int 계좌, (select count(*) from asset where name not like 'E2E-%')::int 자산,
      (select count(*) from txn where account_id not in (select id from account where name like 'E2E-%'))::int 거래,
      (select count(*) from account where name like 'E2E-%')::int 시험계좌, (select count(*) from asset where name like 'E2E-%')::int 시험자산,
      (select count(*) from settings_history where effective_month >= '2099-01-01')::int 시험설정`,
    "select base, max(rate_date)::text 최신, count(*)::int 건수 from fx_daily where quote = 'KRW' group by base order by base",
  ]);
  console.log('개발 DB(READ ONLY)', JSON.stringify(c[0]));
  console.log('환율', JSON.stringify(fx));
}

async function ingest(day) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day ?? '')) throw new Error('날짜를 YYYY-MM-DD 로 주세요');
  const since = new Date(`${day}T00:00:00+09:00`);
  const krAt = new Date(`${day}T14:00:00+09:00`);
  console.log(`조회 ${new Date().toISOString()} · 대상 ${day}(KST) · KR 예약 ${krAt.toISOString()}${Date.now() < krAt.getTime() ? ' — 아직 예약 시각 전' : ''}`);

  const cf = cfToken();
  if (!cf) console.log('[Cloudflare] wrangler 로그인 토큰 없음 → `npx wrangler login` 필요(미확인)');
  else if (!cf.valid) console.log('[Cloudflare] 토큰 만료 → `npx wrangler whoami` 로 갱신 후 다시 실행(미확인)');
  else {
    const H = { Authorization: `Bearer ${cf.token}`, 'Content-Type': 'application/json' };
    const acc = (await (await fetch('https://api.cloudflare.com/client/v4/accounts', { headers: H })).json()).result?.[0]?.id;
    const q = `query($acc: string!, $since: Time!, $until: Time!) { viewer { accounts(filter: {accountTag: $acc}) {
      workersInvocationsScheduled(limit: 50, filter: {scriptName: "my-buffett-ingest", datetime_geq: $since, datetime_leq: $until}, orderBy: [datetime_ASC]) {
        cron status datetime scheduledDatetime cpuTimeUs } } } }`;
    const until = new Date(Math.min(Date.now(), since.getTime() + 86400000)).toISOString();
    const r = await fetch('https://api.cloudflare.com/client/v4/graphql', { method: 'POST', headers: H, body: JSON.stringify({ query: q, variables: { acc, since: since.toISOString(), until } }) });
    const j = await r.json().catch(() => ({}));
    const rows = j.data?.viewer?.accounts?.[0]?.workersInvocationsScheduled ?? [];
    console.log(`[Cloudflare 예약 실행] HTTP ${r.status}${j.errors ? ' ' + JSON.stringify(j.errors.map((e) => e.message)) : ''} · ${rows.length}건`);
    for (const x of rows) console.log(`  ${x.cron.padEnd(18)} ${x.status.padEnd(8)} 예약 ${x.scheduledDatetime ?? x.datetime} · CPU ${(x.cpuTimeUs / 1000).toFixed(1)}ms`);
    if (!rows.some((x) => x.cron === '0 5 * * TUE-SAT')) console.log('  KR(0 5 * * TUE-SAT) 실행 기록 없음 → 미확인(요일·시각 확인)');
  }

  const [logs, latest, recent, dup, rewrite] = await readOnly(db('prod'), [
    `select id, job, status, rows, coalesce(left(error, 160), '') err, (started_at at time zone 'Asia/Seoul')::text s_kst,
      round(extract(epoch from finished_at - started_at), 1)::text secs from ingest_log where started_at >= '${since.toISOString()}' and started_at < '${new Date(since.getTime() + 86400000).toISOString()}' order by id`,
    "select instrument_id, max(price_date)::text last, count(*)::int n from instrument_price_daily where instrument_id in ('KRX:005930','KRX:069500') group by 1 order by 1",
    `select instrument_id, price_date::text d, close::text c, source_id, (fetched_at at time zone 'Asia/Seoul')::text f_kst from instrument_price_daily
      where instrument_id in ('KRX:005930','KRX:069500') and price_date >= (date '${day}' - 7) order by 1, 2, source_id`,
    'select count(*)::int n from (select instrument_id, price_date, source_id from instrument_price_daily group by 1, 2, 3 having count(*) > 1) x',
    `select count(*)::int n from instrument_price_daily where fetched_at >= '${krAt.toISOString()}' and price_date < (date '${day}' - 7)`,
  ]);
  console.log(`[운영 DB(READ ONLY)] ingest_log ${day}: ${logs.length ? '' : '없음'}`);
  for (const l of logs) console.log(`  #${l.id} ${l.job} ${l.status} rows=${l.rows ?? '-'} 시작 ${l.s_kst} ${l.secs ?? '-'}s ${l.err}`);
  console.log('  국내 최신 가격일:', latest.map((x) => `${x.instrument_id} ${x.last}(총 ${x.n})`).join(' · '));
  for (const x of recent) console.log(`  ${x.instrument_id} ${x.d} ${Number(x.c)} ${x.source_id} 수집 ${x.f_kst}`);
  console.log(`  (종목, 날짜, 출처) 중복 ${dup[0].n} · KR 예약 이후 7일 넘은 날짜 재기록 ${rewrite[0].n}`);
}

try {
  if (cmd === 'prod') await prod();
  else if (cmd === 'dev') await dev();
  else if (cmd === 'ingest') await ingest(arg);
  else {
    console.log('사용법: node scripts/ops-status.mjs prod | dev | ingest YYYY-MM-DD');
    process.exit(64);
  }
} catch (e) {
  console.log('중단:', e instanceof Error ? e.message.replace(/postgres(ql)?:\/\/\S+/g, '<주소>') : 'error');
  process.exit(2);
}
