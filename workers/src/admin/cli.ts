// 수집 관리 PC 스크립트의 본체(설계 docs/phase7-3-ingestion-design.md §17.5, §18). 수집 Worker 의 공개 주소·ADMIN_TOKEN 을 쓰지 않는다.
// 실행: workers/scripts/ingest-admin.mjs(Node). 이 파일은 Node·Workers 어느 쪽 API 에도 기대지 않는다(시험은 모의 DB·모의 fetch).
//
// 보호 장치
//   - DB 는 --env 로 고른 환경의 DATABASE_URL_INGEST_DEV / DATABASE_URL_INGEST_PROD 만 쓴다. 사용자가 mb_ingest 가 아니면 거부.
//     소유자 주소(DATABASE_URL_DEV 등)는 읽지 않는다. DEV·PROD 값의 호스트가 같으면 거부.
//   - --env prod 는 어떤 명령이든 --approve-prod 가 있어야 DB 에 연결한다(없으면 연결 전에 멈춤).
//   - status·runs·latest 는 읽기 전용 트랜잭션. register·backfill·collect 는 기본이 미리보기(읽기 전용)이고 --execute 가 있어야 쓴다.
//   - 연결정보·키는 환경변수로만 받는다. 인자에 주소·키처럼 보이는 값이 있으면 거부. 주소·비밀번호·키·요청 주소·오류 원문은 출력하지 않는다.
import type { Db, Rows } from '../db';
import { ApiError } from '../errors';
import { isJobName, JOBS, type JobName } from '../ingest/jobs';
import { kstDate } from '../ingest/normalize';
import { REGISTRY_SQL, validateInstrument } from '../ingest/registry';
import { jobTargets, MAX_ATTEMPTS, runJob, type RunDeps, type RunMode, type RunResult } from '../ingest/run';
import { INGEST_SQL } from '../ingest/store';

export interface CliDeps {
  argv: string[];
  env: Record<string, string | undefined>;
  makeDb: (url: string, opts: { readOnly: boolean }) => Db;
  fetch: RunDeps['fetch'];
  now: () => Date;
  out: (line: string) => void;
  sleep?: RunDeps['sleep'];
}

type Env = 'dev' | 'prod';
interface Opts {
  command: string;
  env?: string;
  approveProd: boolean;
  execute: boolean;
  job?: string;
  ids: string[];
  limit?: string;
  alt: string[];
  fields: Record<string, string>;
  help: boolean;
}

const WRITE_COMMANDS = new Set(['register', 'backfill', 'collect']);
const READ_COMMANDS = new Set(['status', 'runs', 'latest']);
const VALUE_OPTS = new Set(['--env', '--job', '--id', '--limit', '--alt', '--exchange', '--symbol', '--name', '--kind', '--source', '--source-symbol']);
const FLAG_OPTS = new Set(['--approve-prod', '--execute', '--help']);
/** 인자에 연결정보·키를 넣지 못하게: 주소 형식, 계정@호스트, 키 이름 */
const SECRETISH = /:\/\/|@|serviceKey|password|token|apikey|api_key|DATABASE_URL/i;

export class CliError extends Error {
  constructor(message: string, readonly exitCode = 2) {
    super(message);
  }
}

export const USAGE = [
  '사용법: node scripts/ingest-admin.mjs <명령> --env dev|prod [--approve-prod] [옵션]',
  '  읽기 전용: status | runs [--limit 20] | latest',
  '  쓰기(기본은 미리보기, 실제 실행은 --execute):',
  '    register --exchange KRX --symbol 005930 --name 삼성전자 --kind stock --source datagokr [--source-symbol X] [--alt 출처=기호]',
  '    backfill --job kr|us|fx|crypto [--id 종목id ...]   저장값이 없는 대상은 1년(코인 200일), 있는 대상은 최근 창',
  '    collect  --job kr|us|fx|crypto --id 종목id [...]    최근 창만(저장값 없는 대상은 needs_backfill 로 제외)',
  '  연결: DATABASE_URL_INGEST_DEV / DATABASE_URL_INGEST_PROD (mb_ingest 계정). 키: DATAGOKR_KEY, TIINGO_KEY, KOREAEXIM_KEY(선택)',
  '  운영(--env prod)은 모든 명령에 --approve-prod 가 필요하다.',
];

export function parseArgs(argv: string[]): Opts {
  // 옵션 이름·값 모두 검사(값을 출력하지 않는다)
  if (argv.some((a) => SECRETISH.test(a))) throw new CliError('연결정보·키는 인자로 받지 않습니다. 환경변수로 넣으세요(입력값은 출력하지 않음).');
  const first = argv[0] ?? '';
  const o: Opts = { command: first.startsWith('--') ? '' : first, approveProd: false, execute: false, ids: [], alt: [], fields: {}, help: false };
  for (let i = o.command ? 1 : 0; i < argv.length; i++) {
    const a = argv[i]!;
    if (FLAG_OPTS.has(a)) {
      if (a === '--approve-prod') o.approveProd = true;
      else if (a === '--execute') o.execute = true;
      else o.help = true;
      continue;
    }
    if (!VALUE_OPTS.has(a)) throw new CliError(`알 수 없는 옵션: ${a.startsWith('--') ? a : '(값)'}`);
    const v = argv[++i];
    if (v === undefined || v.startsWith('--')) throw new CliError(`${a} 에 값이 필요합니다`);
    if (a === '--env') o.env = v;
    else if (a === '--job') o.job = v;
    else if (a === '--id') o.ids.push(...v.split(',').map((s) => s.trim()).filter(Boolean));
    else if (a === '--limit') o.limit = v;
    else if (a === '--alt') o.alt.push(v);
    else o.fields[a.slice(2)] = v;
  }
  return o;
}

/** 호스트 지문(같은 대상인지 사람이 비교할 수 있게, 호스트 자체는 출력하지 않음) */
export function hostFingerprint(host: string): string {
  let h = 0x811c9dc5;
  for (const c of host.toLowerCase()) h = Math.imul(h ^ c.charCodeAt(0), 0x01000193) >>> 0;
  return h.toString(16).padStart(8, '0');
}

export interface Target {
  env: Env;
  url: string;
  fingerprint: string;
}

/** 환경 선택·연결정보 검사. DB 에 연결하기 전에 모든 거부 조건을 확인한다 */
export function resolveTarget(o: Opts, env: CliDeps['env']): Target {
  if (o.env !== 'dev' && o.env !== 'prod') throw new CliError('--env dev 또는 --env prod 를 지정하세요(기본값 없음)');
  const e = o.env as Env;
  const name = `DATABASE_URL_INGEST_${e.toUpperCase()}`;
  const other = `DATABASE_URL_INGEST_${e === 'dev' ? 'PROD' : 'DEV'}`;
  if (e === 'prod' && !o.approveProd) throw new CliError('PRODUCTION(운영) DB 접속에는 --approve-prod 가 필요합니다. 연결하지 않았습니다.');
  const raw = env[name]?.trim();
  if (!raw) throw new CliError(`${name} 환경변수가 없습니다`);
  let u: URL;
  try {
    u = new URL(raw);
  } catch {
    throw new CliError(`${name} 형식이 올바르지 않습니다(값은 출력하지 않음)`);
  }
  if (!/^postgres(ql)?:$/.test(u.protocol)) throw new CliError(`${name} 는 postgres 주소여야 합니다`);
  if (decodeURIComponent(u.username) !== 'mb_ingest') throw new CliError(`${name} 의 계정은 mb_ingest 여야 합니다(소유자·다른 역할 연결 금지)`);
  if (!u.password) throw new CliError(`${name} 에 비밀번호가 없습니다`);
  const o2 = env[other]?.trim();
  if (o2) {
    let host2 = '';
    try {
      host2 = new URL(o2).hostname;
    } catch {}
    if (host2 && host2.toLowerCase() === u.hostname.toLowerCase()) throw new CliError('DATABASE_URL_INGEST_DEV 와 DATABASE_URL_INGEST_PROD 의 호스트가 같습니다. 환경을 확인하세요.');
  }
  return { env: e, url: raw, fingerprint: hostFingerprint(u.hostname) };
}

const jobOfSource = (s: string): JobName | null => (s === 'upbit' ? 'crypto' : s === 'datagokr' || s === 'krx' ? 'kr' : s === 'tiingo' ? 'us' : null);
const daysBetween = (a: string, b: string) => Math.round((Date.parse(b) - Date.parse(a)) / 86_400_000);
const keyName: Partial<Record<JobName, string>> = { kr: 'DATAGOKR_KEY', us: 'TIINGO_KEY' };

export const ADMIN_SQL = {
  latestPrices:
    'select i.id, i.kind, i.currency::text as currency, i.source_id, i.is_active, max(p.price_date)::text as latest, count(p.price_date)::int as rows ' +
    'from instrument i left join instrument_price_daily p on p.instrument_id = i.id and p.price_date <= $1::date group by i.id order by i.id',
  latestFx:
    "select base::text as base, max(rate_date)::text as latest, count(*)::int as rows from fx_daily where quote = 'KRW' and rate_date <= $1::date group by base order by base",
  lastRuns:
    'select distinct on (job) job, status, started_at::text as started_at, finished_at::text as finished_at, rows, error from ingest_log order by job, id desc',
  lastOk: "select job, max(finished_at)::text as last_ok from ingest_log where status in ('ok', 'partial') group by job",
} as const;

export async function runCli(d: CliDeps): Promise<number> {
  const out = d.out;
  let o: Opts;
  try {
    o = parseArgs(d.argv);
    if (o.help || !o.command) {
      USAGE.forEach((l) => out(l));
      return o.help ? 0 : 2;
    }
    if (!READ_COMMANDS.has(o.command) && !WRITE_COMMANDS.has(o.command)) throw new CliError(`알 수 없는 명령: ${o.command}`);
    if (o.execute && !WRITE_COMMANDS.has(o.command)) throw new CliError('--execute 는 register·backfill·collect 에만 씁니다');
    const t = resolveTarget(o, d.env);
    const write = WRITE_COMMANDS.has(o.command);
    out(`환경: ${t.env === 'prod' ? '*** PRODUCTION(운영) *** — --approve-prod 확인' : 'DEV(개발)'}`);
    out(`DB: mb_ingest @ 호스트 지문 ${t.fingerprint} (주소·비밀번호는 출력하지 않음)`);
    out(`작업: ${o.command}${write ? (o.execute ? ' — 실행(--execute)' : ' — 미리보기(쓰기 없음, 실행하려면 --execute)') : ' — 읽기 전용'}`);
    const today = kstDate(d.now());
    const ro = d.makeDb(t.url, { readOnly: true });
    switch (o.command) {
      case 'status':
        return await status(ro, today, out, false);
      case 'latest':
        return await status(ro, today, out, true);
      case 'runs':
        return await runs(ro, o, out);
      case 'register':
        return await register(d, t, ro, o, out);
      default:
        return await collectOrBackfill(d, t, ro, o, today, out);
    }
  } catch (e) {
    if (e instanceof CliError) {
      out(`중단: ${e.message}`);
      return e.exitCode;
    }
    if (e instanceof ApiError) {
      out(`중단: 입력 검증 실패(${e.field ?? e.code})`);
      return 2;
    }
    // 드라이버·네트워크 오류 원문에는 주소가 섞일 수 있어 이름과 SQLSTATE 만
    const code = (e as { code?: unknown }).code;
    out(`오류: ${e instanceof Error ? e.name : 'error'}${typeof code === 'string' && /^[0-9A-Z]{5}$/.test(code) ? ` (SQLSTATE ${code})` : ''}`);
    return 1;
  }
}

async function status(db: Db, today: string, out: CliDeps['out'], latestOnly: boolean): Promise<number> {
  const [prices, fx, last, lastOk] = await db.transaction([
    { text: ADMIN_SQL.latestPrices, params: [today] },
    { text: ADMIN_SQL.latestFx, params: [today] },
    { text: ADMIN_SQL.lastRuns, params: [] },
    { text: ADMIN_SQL.lastOk, params: [] },
  ]);
  out(`기준일(KST): ${today} · 예상 외부 API 호출: 0`);
  if (!latestOnly) {
    out('작업별 마지막 실행:');
    for (const job of Object.keys(JOBS) as JobName[]) {
      const r = (last ?? []).find((x) => x.job === job);
      const ok = (lastOk ?? []).find((x) => x.job === job)?.last_ok;
      out(`  ${job.padEnd(6)} ${r ? `${r.status} · 시작 ${r.started_at} · 행 ${r.rows ?? '-'}${r.error ? ` · ${r.error}` : ''}` : '기록 없음'} · 마지막 성공 ${ok ?? '없음'}`);
    }
  }
  const rows = (prices ?? []) as Rows;
  let needs = 0;
  let stale = 0;
  out(`종목별 최신 가격 기준일(${rows.length}개, 미래 날짜 제외):`);
  for (const r of rows) {
    const job = jobOfSource(String(r.source_id));
    const latest = r.latest ? String(r.latest) : null;
    let state = '정상';
    if (!r.is_active) state = '비활성';
    else if (!latest) (state = '백필 필요(needs_backfill)'), needs++;
    else if (job && daysBetween(latest, today) > JOBS[job].staleDays) (state = `오래됨(${JOBS[job].staleDays}일 초과)`), stale++;
    out(`  ${String(r.id).padEnd(16)} ${(job ?? '-').padEnd(6)} ${latest ?? '없음'.padEnd(10)} 행 ${String(r.rows).padStart(4)} · ${state}`);
  }
  const fxRows = (fx ?? []) as Rows;
  out(`환율(통화 → KRW, ${fxRows.length}개):`);
  for (const r of fxRows) {
    const s = daysBetween(String(r.latest), today) > JOBS.fx.staleDays ? `오래됨(${JOBS.fx.staleDays}일 초과)` : '정상';
    out(`  ${String(r.base).padEnd(16)} fx     ${r.latest} 행 ${String(r.rows).padStart(4)} · ${s}`);
  }
  out(`요약: 백필 필요 ${needs} · 오래됨 ${stale}`);
  return 0;
}

async function runs(db: Db, o: Opts, out: CliDeps['out']): Promise<number> {
  const n = o.limit === undefined ? 20 : Number(o.limit);
  if (!Number.isInteger(n) || n < 1 || n > 100) throw new CliError('--limit 는 1~100');
  const [rows] = await db.transaction([{ text: REGISTRY_SQL.runs, params: [n] }]);
  out(`최근 실행 ${rows?.length ?? 0}건 · 예상 외부 API 호출: 0`);
  for (const r of rows ?? []) out(`  #${r.id} ${String(r.job).padEnd(6)} ${String(r.status).padEnd(8)} 시작 ${r.started_at} · 끝 ${r.finished_at ?? '-'} · 행 ${r.rows ?? '-'}${r.error ? ` · ${r.error}` : ''}`);
  return 0;
}

async function register(d: CliDeps, t: Target, ro: Db, o: Opts, out: CliDeps['out']): Promise<number> {
  const alt: Record<string, string> = {};
  for (const a of o.alt) {
    const [k, v] = a.split('=');
    if (!k || !v) throw new CliError('--alt 는 출처=기호 형식');
    alt[k.trim()] = v.trim();
  }
  const f = o.fields;
  const v = validateInstrument({ exchange: f.exchange, symbol: f.symbol, name: f.name, kind: f.kind, source_id: f.source, source_symbol: f['source-symbol'], alt_symbols: Object.keys(alt).length ? alt : undefined });
  out(`대상: 1개 · 예상 외부 API 호출: 0`);
  out(`  ${v.id} · ${v.name} · ${v.kind} · ${v.currency} · 출처 ${v.source_id}:${v.source_symbol}${Object.keys(v.alt_symbols).length ? ` · 대체 ${JSON.stringify(v.alt_symbols)}` : ''}`);
  const [cur] = await ro.transaction([{ text: REGISTRY_SQL.get, params: [v.id] }]);
  if (cur?.[0]) {
    out(`결과: 이미 등록됨(${v.id}) — 변경 없음`);
    return 0;
  }
  if (!o.execute) {
    out('결과: 미리보기 — 등록하지 않았습니다. 이어서 저장값이 없으므로 backfill 이 필요합니다.');
    return 0;
  }
  const [rows] = await d.makeDb(t.url, { readOnly: false }).transaction([
    { text: REGISTRY_SQL.insert, params: [v.id, v.name, v.kind, v.currency, v.source_id, v.source_symbol, JSON.stringify(v.alt_symbols)] },
  ]);
  if (!rows?.[0]) {
    out('결과: 등록 안 됨 — 같은 출처 기호(또는 대체 기호)가 이미 있습니다');
    return 1;
  }
  out(`결과: 등록됨 ${v.id}. 다음: backfill --job ${jobOfSource(v.source_id)} --id ${v.id}`);
  return 0;
}

async function collectOrBackfill(d: CliDeps, t: Target, ro: Db, o: Opts, today: string, out: CliDeps['out']): Promise<number> {
  const mode: RunMode = o.command === 'backfill' ? 'backfill' : 'collect';
  if (!isJobName(o.job)) throw new CliError('--job kr|us|fx|crypto 를 지정하세요');
  const job = o.job;
  if (mode === 'collect' && o.ids.length === 0) throw new CliError('collect 는 --id 로 대상을 지정하세요');
  const fxCurrencies = (d.env.FX_CURRENCIES ?? 'USD,JPY,EUR').split(',').map((s) => s.trim().toUpperCase()).filter((s) => /^[A-Z]{3}$/.test(s));
  const [inst] = await ro.transaction([{ text: INGEST_SQL.activeInstruments, params: [] }]);
  let targets = jobTargets(job, inst ?? [], fxCurrencies);
  if (o.ids.length) {
    const unknown = o.ids.filter((id) => !targets.some((x) => x.key === id));
    if (unknown.length) throw new CliError(`이 작업(${job})의 활성 대상이 아닙니다: ${unknown.join(', ')}`);
    targets = targets.filter((x) => o.ids.includes(x.key));
  }
  const keys = targets.map((x) => x.key);
  const [prev] = keys.length
    ? await ro.transaction([job === 'fx' ? { text: INGEST_SQL.previousFx, params: [keys, today] } : { text: INGEST_SQL.previousPrices, params: [keys, today] }])
    : [[]];
  const has = new Map((prev ?? []).map((r) => [String(r.key), String(r.date)]));
  const call = targets.filter((x) => mode === 'backfill' || has.has(x.key));
  const fb = job === 'fx' && d.env.KOREAEXIM_KEY ? ' (+ 수출입은행 대체 시 통화마다 최대 1회 더)' : '';
  out(`작업 ${job} · 모드 ${mode} · 대상 ${targets.length}개 · 호출 대상 ${call.length}개`);
  out(`예상 외부 API 호출: 정상 ${call.length}회, 재시도 포함 최대 ${call.length * MAX_ATTEMPTS}회${fb}`);
  for (const x of targets) {
    const p = has.get(x.key);
    const plan = p ? `저장값 있음(최근 ${p}) → 최근 ${JOBS[job].windowDays}일` : mode === 'backfill' ? `저장값 없음 → ${JOBS[job].backfillDays}일 백필` : '저장값 없음 → 제외(needs_backfill, backfill 명령 필요)';
    out(`  ${x.key.padEnd(16)} ${plan}`);
  }
  const need = keyName[job];
  const keyOk = !need || !!d.env[need];
  if (need) out(`${need}: ${keyOk ? '있음' : '없음'}(값은 출력하지 않음)`);
  if (!o.execute) {
    out('결과: 미리보기 — 공급자 호출·저장을 하지 않았습니다.');
    return 0;
  }
  if (!keyOk) throw new CliError(`${need} 가 없어 실행하지 않았습니다`);
  if (call.length === 0) {
    out('결과: 호출할 대상이 없습니다');
    return 0;
  }
  const r = await runJob(job, {
    db: d.makeDb(t.url, { readOnly: false }),
    fetch: d.fetch,
    now: d.now,
    keys: { datagokr: d.env.DATAGOKR_KEY, tiingo: d.env.TIINGO_KEY, koreaexim: d.env.KOREAEXIM_KEY },
    fxCurrencies,
    sleep: d.sleep,
    mode,
    only: targets.map((x) => x.key),
    userAgent: 'mb-collector-admin/0.1',
  });
  report(r, out);
  return r.status === 'ok' ? 0 : 1;
}

function report(r: RunResult, out: CliDeps['out']): void {
  out(`결과: ${r.status} · 처리 ${r.targets}/${r.eligible}개 · 저장 후보 ${r.saved}행 · 실제 외부 API 호출 ${r.apiCalls}회`);
  if (r.selected.length) out(`  처리: ${r.selected.join(', ')}`);
  for (const x of r.excluded) out(`  제외: ${x.key} — ${x.reason}`);
  for (const x of r.rejected) out(`  실패·보류: ${x.key} — ${x.reason}${x.detail ? `(${x.detail})` : ''}`);
  if (r.stale.length) out(`  오래됨: ${r.stale.join(', ')}`);
}
