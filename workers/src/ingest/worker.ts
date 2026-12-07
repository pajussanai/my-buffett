// 수집 전용 Worker(mb-ingest, wrangler.ingest.jsonc). 사용자 API Worker(src/index.ts)와 코드·설정·비밀값을 나눈다.
//   scheduled: Cron(UTC) → 작업 하나 실행(jobs.ts 표)
//   fetch:     관리자 경로(ADMIN_TOKEN Bearer 필요). 수동 실행·종목 등록·실행 기록. 공개 주소(workers.dev·경로)를 두지 않는다.
// 비밀값(배포 단계에서 등록, 이번에는 등록하지 않음): DATABASE_URL_INGEST(mb_ingest), ADMIN_TOKEN, DATAGOKR_KEY, TIINGO_KEY, KOREAEXIM_KEY
import { type Db, neonDb } from '../db';
import { ApiError } from '../errors';
import { isJobName, JOBS, jobForCron } from './jobs';
import { REGISTRY_SQL, validateInstrument, validatePatch } from './registry';
import { runJob, type RunDeps } from './run';

export interface IngestEnv {
  DATABASE_URL_INGEST?: string;
  ADMIN_TOKEN?: string;
  DATAGOKR_KEY?: string;
  TIINGO_KEY?: string;
  KOREAEXIM_KEY?: string;
  FX_CURRENCIES?: string; // 예: "USD,JPY,EUR"
}

export interface IngestDeps {
  db: Db | null;
  run: Omit<RunDeps, 'db'>;
  adminToken?: string;
  log: (o: Record<string, unknown>) => void;
}

export function depsFromEnv(env: IngestEnv): IngestDeps {
  return {
    db: env.DATABASE_URL_INGEST ? neonDb(env.DATABASE_URL_INGEST) : null,
    adminToken: env.ADMIN_TOKEN,
    log: (o) => console.log(JSON.stringify(o)),
    run: {
      fetch: (url, init) => fetch(url, init),
      now: () => new Date(),
      keys: { datagokr: env.DATAGOKR_KEY, tiingo: env.TIINGO_KEY, koreaexim: env.KOREAEXIM_KEY },
      fxCurrencies: (env.FX_CURRENCIES ?? 'USD,JPY,EUR').split(',').map((s) => s.trim().toUpperCase()).filter((s) => /^[A-Z]{3}$/.test(s)),
    },
  };
}

/** 예약 실행: 작업별 독립(한 작업 실패가 다른 Cron 에 영향 없음). 로그에는 사유 코드·개수만 */
export async function scheduledRun(cron: string, deps: IngestDeps): Promise<void> {
  const job = jobForCron(cron);
  if (!job) return deps.log({ event: 'ingest', cron, status: 'unknown_cron' });
  if (!deps.db) return deps.log({ event: 'ingest', job, status: 'not_configured' });
  // Cron 은 항상 일별 모드: 백필 없음(needs_backfill), 실행당 대상 10, 외부 요청 50 안에서
  const r = await runJob(job, { ...deps.run, db: deps.db, mode: 'daily' });
  const needsBackfill = r.excluded.filter((x) => x.reason === 'needs_backfill').map((x) => x.key);
  deps.log({
    event: 'ingest', job, status: r.status, eligible: r.eligible, targets: r.targets, saved: r.saved, rejected: r.rejected.length, stale: r.stale.length,
    deferred: r.deferred, apiCalls: r.apiCalls,
    ...(needsBackfill.length ? { needsBackfill: needsBackfill.slice(0, 10) } : {}),
    ...(r.status === 'skipped' && r.rejected[0]?.detail ? { reason: r.rejected[0].detail } : {}),
  });
}

/** 길이가 달라도 시간이 같도록 비교 */
function sameToken(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' } });

export function adminHandler(deps: IngestDeps) {
  return async (req: Request): Promise<Response> => {
    const url = new URL(req.url);
    if (url.pathname === '/health') return json({ status: 'ok', jobs: Object.fromEntries(Object.entries(JOBS).map(([k, v]) => [k, v.kst])) });
    if (!deps.adminToken) return json({ error: 'admin_disabled' }, 503);
    const auth = req.headers.get('authorization') ?? '';
    if (!auth.startsWith('Bearer ') || !sameToken(auth.slice(7), deps.adminToken)) return json({ error: 'unauthorized' }, 401);
    if (!deps.db) return json({ error: 'not_configured' }, 503);
    const db = deps.db;
    try {
      const parts = url.pathname.split('/').filter(Boolean);
      // POST /admin/run?job=fx — 수동 실행
      if (req.method === 'POST' && url.pathname === '/admin/run') {
        const job = url.searchParams.get('job');
        if (!isJobName(job)) return json({ error: 'invalid_input', field: 'job' }, 400);
        return json(await runJob(job, { ...deps.run, db, mode: 'daily' })); // Worker 안에서는 백필하지 않는다(PC 스크립트 전용)
      }
      // GET /admin/runs?limit — 실행 기록
      if (req.method === 'GET' && url.pathname === '/admin/runs') {
        const limit = Math.min(Math.max(Number(url.searchParams.get('limit') ?? 20) || 20, 1), 100);
        const [rows] = await db.transaction([{ text: REGISTRY_SQL.runs, params: [limit] }]);
        return json({ items: rows ?? [] });
      }
      if (parts[0] === 'admin' && parts[1] === 'instruments') {
        // GET /admin/instruments?q — 검색
        if (req.method === 'GET' && parts.length === 2) {
          const q = url.searchParams.get('q')?.trim() || null;
          if (q !== null && (q.length > 40 || /[%_\\]/.test(q))) return json({ error: 'invalid_input', field: 'q' }, 400);
          const [rows] = await db.transaction([{ text: REGISTRY_SQL.search, params: [q, 50] }]);
          return json({ items: rows ?? [] });
        }
        const body = await readJson(req);
        // POST /admin/instruments — 등록
        if (req.method === 'POST' && parts.length === 2) {
          const v = validateInstrument(body);
          const [rows] = await db.transaction([
            { text: REGISTRY_SQL.insert, params: [v.id, v.name, v.kind, v.currency, v.source_id, v.source_symbol, JSON.stringify(v.alt_symbols)] },
          ]);
          if (!rows?.[0]) return json({ error: 'conflict', field: 'duplicate_symbol' }, 409);
          return json({ item: rows[0] }, 201);
        }
        // PATCH /admin/instruments/:id — 이름·활성·대체 기호
        if (req.method === 'PATCH' && parts.length === 3) {
          const id = decodeURIComponent(parts[2]!);
          const [cur] = await db.transaction([{ text: REGISTRY_SQL.get, params: [id] }]);
          if (!cur?.[0]) return json({ error: 'not_found' }, 404);
          const p = validatePatch(id, body, String(cur[0].source_id));
          const [rows] = await db.transaction([
            { text: REGISTRY_SQL.update, params: [id, p.name, p.is_active, p.alt_symbols === null ? null : JSON.stringify(p.alt_symbols)] },
          ]);
          if (!rows?.[0]) return json({ error: 'conflict', field: 'duplicate_symbol' }, 409);
          return json({ item: rows[0] });
        }
      }
      return json({ error: 'not_found' }, 404);
    } catch (e) {
      if (e instanceof ApiError) return json({ error: e.code, field: e.field }, e.code === 'invalid_input' ? 400 : 409);
      if ((e as { code?: string }).code === '23505') return json({ error: 'conflict', field: 'duplicate_id' }, 409);
      deps.log({ event: 'admin_error', name: e instanceof Error ? e.name : 'error' });
      return json({ error: 'internal' }, 500);
    }
  };
}

async function readJson(req: Request): Promise<Record<string, unknown>> {
  if (req.method === 'GET') return {};
  const text = await req.text();
  if (text.length > 16_384) throw new ApiError('invalid_input', 'body', 'body');
  try {
    const v = JSON.parse(text || '{}');
    if (!v || typeof v !== 'object' || Array.isArray(v)) throw new Error();
    return v as Record<string, unknown>;
  } catch {
    throw new ApiError('invalid_input', 'body', 'body');
  }
}

export default {
  async scheduled(controller, env, ctx) {
    ctx.waitUntil(scheduledRun(controller.cron, depsFromEnv(env)));
  },
  async fetch(req, env) {
    return adminHandler(depsFromEnv(env))(req);
  },
} satisfies ExportedHandler<IngestEnv>;
