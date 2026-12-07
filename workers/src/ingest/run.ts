// 수집 작업 한 번 실행(설계 docs/phase7-3-ingestion-design.md §3). mb_ingest 연결만 쓴다(공용 표).
//   1) 실행 잠금: 30분 넘은 'running' 정리 → 'running' 기록. 이미 실행 중이면 고유 색인 충돌(23505) → skipped
//   2) 대상(활성 종목·통화)과 직전 저장값 조회
//   3) 대상마다 독립 호출(재시도·백오프). 한 대상의 실패가 다른 대상을 멈추지 않는다
//   4) 해석 → 검증(중복·미래 날짜·통화 불일치·비정상 변동) → 통과한 값만 한 트랜잭션으로 저장
//   5) 결과 기록(ok·partial·failed, 저장 후보 수, 사유 코드와 키만 — 키·주소 없음)
// 실패한 대상은 아무것도 쓰지 않으므로 이전 정상 시세가 그대로 남는다.
import type { Db, Rows } from '../db';
import { fetchWithRetry, type FetchOutcome } from './backoff';
import { JOBS, type JobName } from './jobs';
import { kstDate } from './normalize';
import {
  datagokrUrl, frankfurterUrl, koreaeximUrl, parseDatagokr, parseFrankfurter, parseKoreaexim, parseTiingo, parseUpbitDays,
  type Parsed, type Quote, tiingoRequest, upbitUrl,
} from './providers';
import { errorSummary, fxRows, INGEST_SQL, priceRows, runStatus } from './store';
import { checkQuotes, freshness, type InstrumentInfo, type Previous } from './validate';

export interface ProviderKeys {
  datagokr?: string;
  tiingo?: string;
  koreaexim?: string;
}
export interface RunDeps {
  db: Db;
  fetch: (url: string, init?: RequestInit) => Promise<Response>;
  now: () => Date;
  keys: ProviderKeys;
  /** 기본 환율 대상(보유 종목 통화와 합친다) */
  fxCurrencies: string[];
  sleep?: (ms: number) => Promise<void>;
  /**
   * daily(기본, 수집 Worker Cron): 저장값이 없는 대상은 백필하지 않고 needs_backfill 로 제외, 실행당 대상 상한·외부 요청 예산 적용.
   * collect(PC 수동 수집): 백필 없음, 상한·예산 없음. backfill(PC 초기 백필): 저장값이 없는 대상은 backfillDays 범위.
   */
  mode?: RunMode;
  /** PC 실행: 이 대상(종목 id 또는 통화)만 */
  only?: string[];
  /** 실행당 대상 상한. daily 기본 DAILY_MAX_TARGETS, PC 기본 없음 */
  maxPerRun?: number;
  /** 실행당 외부 요청 상한(공급자 + DB). daily 기본 WORKER_SUBREQUEST_LIMIT, PC 기본 없음 */
  subrequestLimit?: number;
  userAgent?: string;
}
export type RunMode = 'daily' | 'collect' | 'backfill';

/** Cloudflare Workers Free: 실행당 외부 요청 50회 */
export const WORKER_SUBREQUEST_LIMIT = 50;
/** runJob 의 DB 호출 수(잠금·대상·직전 값·저장·결과) — 외부 요청 예산에서 먼저 뺀다 */
export const DB_CALLS_PER_RUN = 5;
/** Worker 일별 실행의 대상 상한: 최악(대상마다 4회 시도) 5 + 10 × 4 = 45 ≤ 50 */
export const DAILY_MAX_TARGETS = 10;
/** 대상 하나당 최대 시도(첫 시도 + 재시도 3) */
export const MAX_ATTEMPTS = 4;

export type ExcludeReason = 'needs_backfill' | 'batch_limit' | 'budget';
export interface RunIssue {
  key: string;
  reason: string;
  detail?: string;
}
export interface RunResult {
  job: JobName;
  mode: RunMode;
  status: 'ok' | 'partial' | 'failed' | 'skipped';
  /** 활성 대상 수(PC 의 only 필터 뒤) */
  eligible: number;
  /** 이번에 실제로 호출한 대상 수(= selected.length) */
  targets: number;
  selected: string[];
  /** 이번에 처리하지 않은 대상과 사유: 저장값 없음(백필 필요)·실행당 상한·외부 요청 예산 */
  excluded: { key: string; reason: ExcludeReason }[];
  saved: number; // 저장 대상으로 넘긴 행(같은 값이면 DB 가 갱신하지 않음)
  deferred: number; // 상한·예산 때문에 다음 실행으로 미룬 대상(batch_limit + budget)
  apiCalls: number; // 공급자 API 호출 수(재시도 포함, DB 제외)
  rejected: RunIssue[];
  stale: string[];
}

export interface Target {
  key: string; // 종목 id 또는 통화
  info?: InstrumentInfo;
  sourceId: string;
  symbol: string;
}

/** 작업별 수집 대상: 환율은 기본 통화 + 활성 종목 통화(KRW 제외), 나머지는 출처가 맞는 활성 종목. PC 스크립트 미리보기도 이것을 쓴다 */
export function jobTargets(job: JobName, instruments: Rows, fxCurrencies: string[]): Target[] {
  if (job === 'fx') {
    const curs = new Set([...fxCurrencies, ...instruments.map((r) => String(r.currency))]);
    curs.delete('KRW');
    return [...curs].sort().map((c) => ({ key: c, sourceId: 'frankfurter', symbol: c }));
  }
  const source = job === 'crypto' ? ['upbit'] : job === 'kr' ? ['datagokr', 'krx'] : ['tiingo'];
  return instruments
    .filter((r) => source.includes(String(r.source_id)))
    .map((r) => ({
      key: String(r.id),
      info: { id: String(r.id), currency: String(r.currency), kind: r.kind as InstrumentInfo['kind'] },
      sourceId: String(r.source_id),
      symbol: String(r.source_symbol),
    }));
}

const day = (base: string, add: number) => new Date(Date.parse(base) + add * 86_400_000).toISOString().slice(0, 10);
const IGNORE = new Set(['incomplete']); // 진행 중 봉·장중 값은 실패가 아니다

/**
 * 실행당 상한을 넘는 대상 중 이번에 처리할 것 고르기(스키마 변경 없이 순환).
 *   1) 저장된 최근 날짜가 오래된 대상 먼저 — 방금 처리돼 새 날짜를 받은 대상은 뒤로 가고, 실패한 대상은 앞에 남아 다시 시도된다
 *   2) 같은 날짜끼리는 id 순서를 날마다 상한만큼 돌린 순서 — 새 값이 없는 날(휴장)에도 같은 대상만 뽑히지 않는다
 * 상한 이하이면 그대로 돌려준다(순서 유지). 고른 대상은 id 순서로 돌려준다.
 */
export function pickBatch<T extends { key: string }>(targets: T[], latest: (key: string) => string | undefined, today: string, max: number): T[] {
  if (targets.length <= max) return targets;
  const byId = [...targets].sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  const n = byId.length;
  const offset = (Math.floor(Date.parse(today) / 86_400_000) * max) % n;
  const rank = new Map(byId.map((t, i) => [t.key, (i - offset + n) % n]));
  const picked = new Set(
    [...byId]
      .sort((a, b) => {
        const da = latest(a.key) ?? '';
        const db = latest(b.key) ?? '';
        if (da !== db) return da < db ? -1 : 1;
        return rank.get(a.key)! - rank.get(b.key)!;
      })
      .slice(0, max)
      .map((t) => t.key),
  );
  return byId.filter((t) => picked.has(t.key));
}

function outcomeReason(o: Extract<FetchOutcome, { ok: false }>): string {
  if (o.status === 401 || o.status === 403) return 'auth';
  if (o.status === 404) return 'not_found';
  if (o.kind === 'rate_limited') return 'quota';
  return o.kind; // network | server | client
}

export async function runJob(job: JobName, deps: RunDeps): Promise<RunResult> {
  const def = JOBS[job];
  const now = deps.now();
  const today = kstDate(now);
  const mode: RunMode = deps.mode ?? 'daily';
  const result: RunResult = { job, mode, status: 'ok', eligible: 0, targets: 0, selected: [], excluded: [], saved: 0, deferred: 0, apiCalls: 0, rejected: [], stale: [] };
  // 키가 필요한 공급자(국내 data.go.kr, 미국 Tiingo)는 키가 없으면 작업 전체를 끈다: DB·외부 호출 없이 건너뜀
  const needKey = job === 'kr' ? deps.keys.datagokr : job === 'us' ? deps.keys.tiingo : 'none';
  if (!needKey) return { ...result, status: 'skipped', rejected: [{ key: job, reason: 'auth', detail: 'missing_key' }] };
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  // 공급자 호출은 모두 이 함수를 거친다(호출 수 = 외부 요청 예산 계산 근거)
  const counted: RunDeps = { ...deps, fetch: (url, init) => (result.apiCalls++, deps.fetch(url, init)) };
  const limit = deps.subrequestLimit ?? (mode === 'daily' ? WORKER_SUBREQUEST_LIMIT : Infinity);
  const providerBudget = limit - DB_CALLS_PER_RUN;
  const headers = { 'User-Agent': deps.userAgent ?? 'mb-collector/0.1', Accept: 'application/json' };

  // 1) 실행 잠금
  let runId: unknown;
  try {
    const [, started] = await deps.db.transaction([
      { text: INGEST_SQL.expireStale, params: [job] },
      { text: INGEST_SQL.startRun, params: [job] },
    ]);
    runId = started?.[0]?.id;
  } catch (e) {
    if ((e as { code?: string }).code === '23505') return { ...result, status: 'skipped' };
    throw e;
  }

  const finish = async (status: RunResult['status'], error: string | null) => {
    await deps.db.transaction([{ text: INGEST_SQL.finishRun, params: [runId, status, result.saved, error] }]);
  };

  try {
    // 2) 대상
    const [instRows] = await deps.db.transaction([{ text: INGEST_SQL.activeInstruments, params: [] }]);
    const instruments = (instRows ?? []) as Rows;
    const infoMap = new Map<string, InstrumentInfo>(
      instruments.map((r) => [String(r.id), { id: String(r.id), currency: String(r.currency), kind: r.kind as InstrumentInfo['kind'] }]),
    );
    let targets = jobTargets(job, instruments, deps.fxCurrencies);
    if (deps.only) {
      const only = new Set(deps.only);
      targets = targets.filter((t) => only.has(t.key));
    }
    result.eligible = targets.length;
    if (targets.length === 0) {
      await finish('ok', null);
      return result;
    }

    const keys = targets.map((t) => t.key);
    const [prevRows] = await deps.db.transaction([
      job === 'fx' ? { text: INGEST_SQL.previousFx, params: [keys, today] } : { text: INGEST_SQL.previousPrices, params: [keys, today] },
    ]);
    const previous: Previous = Object.fromEntries((prevRows ?? []).map((r) => [String(r.key), { date: String(r.date), value: String(r.value) }]));

    // 저장값이 없는 대상: 백필은 PC(mode=backfill)에서만. 일별·수동 수집은 제외하고 needs_backfill 로 남긴다
    if (mode !== 'backfill') {
      for (const t of targets) if (!previous[t.key]) result.excluded.push({ key: t.key, reason: 'needs_backfill' });
      targets = targets.filter((t) => previous[t.key]);
    }
    // 실행당 상한: 오래된 대상 먼저, 같은 날짜는 날마다 돌린 순서(pickBatch)
    const max = deps.maxPerRun ?? (mode === 'daily' ? DAILY_MAX_TARGETS : Infinity);
    if (targets.length > max) {
      const picked = pickBatch(targets, (k) => previous[k]?.date, today, max);
      const keep = new Set(picked.map((t) => t.key));
      for (const t of targets) if (!keep.has(t.key)) result.excluded.push({ key: t.key, reason: 'batch_limit' });
      targets = picked;
    }

    // 3) 대상마다 독립 호출
    const quotes: Quote[] = [];
    const failedTargets = new Set<string>();
    const accepted = new Map<string, string>(); // key → 받은 최신 날짜
    const done: Target[] = [];
    // 남은 대상마다 최소 1회는 남겨 두고 이번 대상의 시도 횟수를 정한다(예산이 넉넉하면 MAX_ATTEMPTS)
    const allowance = (left: number) => Math.min(MAX_ATTEMPTS, providerBudget - result.apiCalls - (left - 1));
    for (const [i, t] of targets.entries()) {
      const attempts = allowance(targets.length - i);
      if (attempts < 1) {
        result.excluded.push({ key: t.key, reason: 'budget' });
        continue;
      }
      done.push(t);
      const from = day(today, -(previous[t.key] ? def.windowDays : def.backfillDays));
      let parsed: Parsed;
      try {
        parsed = await fetchOne(job, t, from, today, now, counted, headers, attempts);
        const fbAttempts = allowance(targets.length - i);
        if (job === 'fx' && parsed.quotes.length === 0 && deps.keys.koreaexim && fbAttempts >= 1) {
          // 대체: 수출입은행(그날 값 하나)
          const o = await fetchWithRetry(() => counted.fetch(koreaeximUrl(deps.keys.koreaexim!, today), { headers }), { sleep, attempts: fbAttempts });
          if (o.ok) {
            const alt = parseKoreaexim(o.text, today, [t.symbol]);
            if (alt.quotes.length > 0 || alt.empty) parsed = { ...alt, rejected: [...parsed.rejected, ...alt.rejected] };
          }
        }
      } catch (e) {
        parsed = { quotes: [], rejected: [{ key: t.key, reason: 'bad_response', detail: e instanceof Error ? e.name : 'error' }] };
      }
      // 종목 id 는 등록값을 쓴다(공급자 기호와 달라도)
      for (const q of parsed.quotes) quotes.push(q.kind === 'price' ? { ...q, instrumentId: t.key } : q);
      const real = parsed.rejected.filter((r) => !IGNORE.has(r.reason));
      result.rejected.push(...real.map((r) => ({ key: r.key, reason: r.reason, detail: r.detail })));
      if (parsed.quotes.length === 0 && !parsed.empty && real.length > 0) failedTargets.add(t.key);
      if (job === 'crypto' && i < targets.length - 1) await sleep(150); // 초당 10회 한도 아래로
    }

    // 4) 검증 → 저장
    const checked = checkQuotes(quotes, { today, instruments: infoMap, previous });
    result.rejected.push(...checked.rejected.map((r) => ({ key: r.key, reason: r.reason, detail: r.detail })));
    const ok = checked.accepted;
    for (const q of ok) {
      const k = q.kind === 'price' ? q.instrumentId : q.base;
      if (!accepted.has(k) || q.date > accepted.get(k)!) accepted.set(k, q.date);
    }
    targets = done;
    result.selected = targets.map((t) => t.key);
    result.targets = targets.length;
    result.deferred = result.excluded.filter((x) => x.reason !== 'needs_backfill').length;
    for (const t of targets) {
      if (!accepted.has(t.key) && checked.rejected.some((r) => r.key === t.key)) failedTargets.add(t.key);
      if (accepted.has(t.key) && freshness(accepted.get(t.key)!, today, def.staleDays) === 'stale') result.stale.push(t.key);
    }
    const prices = ok.filter((q) => q.kind === 'price');
    const fx = ok.filter((q) => q.kind === 'fx');
    const writes = [
      ...(prices.length ? [{ text: INGEST_SQL.upsertPrices, params: [priceRows(prices)] }] : []),
      ...(fx.length ? [{ text: INGEST_SQL.upsertFx, params: [fxRows(fx)] }] : []),
    ];
    if (writes.length) await deps.db.transaction(writes);
    result.saved = ok.length;

    // 5) 결과
    const status = runStatus(accepted.size, failedTargets.size);
    result.status = status;
    const issues = [...result.rejected, ...result.stale.map((k) => ({ key: k, reason: 'stale' })), ...result.excluded];
    await finish(status, errorSummary(issues));
    return result;
  } catch (e) {
    result.status = 'failed';
    await finish('failed', `internal: ${e instanceof Error ? e.name : 'error'}`).catch(() => undefined);
    return result;
  }
}

async function fetchOne(job: JobName, t: Target, from: string, today: string, now: Date, deps: RunDeps, headers: Record<string, string>, attempts: number): Promise<Parsed> {
  const retry = { sleep: deps.sleep, attempts };
  const fail = (o: Extract<FetchOutcome, { ok: false }>): Parsed => ({ quotes: [], rejected: [{ key: t.key, reason: outcomeReason(o) as never }] });
  const missingKey: Parsed = { quotes: [], rejected: [{ key: t.key, reason: 'auth', detail: 'missing_key' }] };
  switch (job) {
    case 'fx': {
      const o = await fetchWithRetry(() => deps.fetch(frankfurterUrl(t.symbol, { from, to: today }), { headers }), retry);
      return o.ok ? parseFrankfurter(o.text, t.symbol) : fail(o);
    }
    case 'crypto': {
      const count = Math.min(200, Math.max(3, Math.round((Date.parse(today) - Date.parse(from)) / 86_400_000) + 1));
      const o = await fetchWithRetry(() => deps.fetch(upbitUrl(t.symbol, count), { headers }), retry);
      return o.ok ? parseUpbitDays(o.text, t.symbol, now) : fail(o);
    }
    case 'kr': {
      if (t.sourceId !== 'datagokr') return { quotes: [], rejected: [{ key: t.key, reason: 'bad_response', detail: 'unsupported_source' }] };
      if (!deps.keys.datagokr) return missingKey;
      const o = await fetchWithRetry(() => deps.fetch(datagokrUrl(deps.keys.datagokr!, t.symbol, from, today, t.info?.kind), { headers }), retry);
      if (o.ok) return parseDatagokr(o.text, t.symbol, now);
      // HTTP 4xx 라도 본문에 공급자 결과 코드(인증·경로 오류 등)가 있으면 그것으로 분류한다
      const coded = o.text ? parseDatagokr(o.text, t.symbol).rejected.filter((r) => r.detail) : [];
      return coded.length ? { quotes: [], rejected: coded.map((r) => ({ ...r, key: t.key })) } : fail(o);
    }
    case 'us': {
      if (!deps.keys.tiingo) return missingKey;
      const r = tiingoRequest(t.symbol, from, deps.keys.tiingo);
      const o = await fetchWithRetry(() => deps.fetch(r.url, { headers: { ...headers, ...r.headers } }), retry);
      return o.ok ? parseTiingo(o.text, t.key, now) : fail(o);
    }
  }
}
