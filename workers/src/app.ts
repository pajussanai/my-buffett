import { type Db, runAsUser } from './db';
import { ApiError } from './errors';
import { type Identity, verifyFirebaseIdToken } from './firebase';
import type { KeyStore } from './keystore';
import * as I from './instruments';
import * as P from './planning';
import * as R from './resources';
import type { Body } from './validate';

export interface Env {
  FIREBASE_PROJECT_ID?: string;
  /** 쉼표로 구분한 허용 Firebase UID(1인 앱: 1개). 비밀값. */
  ALLOWED_UIDS?: string;
  /** mb_api 역할 연결 문자열. 비밀값. */
  DATABASE_URL_API?: string;
  /** CORS 허용 출처(공개값, 쉼표 구분). 비어 있으면 CORS 헤더 없음. */
  ALLOWED_ORIGINS?: string;
}

export interface Config {
  projectId: string;
  allowedUids: ReadonlySet<string>;
  databaseUrl: string;
}

/** 설정 검사. 하나라도 없거나 형식이 틀리면 null → 인증 API 는 500 으로 실패(키 조회·DB 호출 없음). */
export function loadConfig(env: Env): Config | null {
  const projectId = env.FIREBASE_PROJECT_ID?.trim() ?? '';
  const uids = (env.ALLOWED_UIDS ?? '')
    .split(',')
    .map((s) => s.trim())
    .filter((s) => s.length > 0);
  const databaseUrl = env.DATABASE_URL_API?.trim() ?? '';
  if (!/^[a-z0-9][a-z0-9-]{3,62}$/.test(projectId)) return null;
  if (uids.length === 0 || uids.some((u) => u.length > 128)) return null;
  if (!/^postgres(ql)?:\/\/[^\s]+$/.test(databaseUrl)) return null;
  return { projectId, allowedUids: new Set(uids), databaseUrl };
}

/** 로그에는 이 필드들만 남긴다. 토큰·Authorization·연결 문자열·UID·요청 본문은 넣지 않는다. */
export interface LogFields {
  event: string;
  method?: string;
  route?: string;
  status?: number;
  code?: string;
  detail?: string;
  ms?: number;
}
export interface Logger {
  info(fields: LogFields): void;
  error(fields: LogFields): void;
}
export const consoleLogger: Logger = {
  info: (f) => console.log(JSON.stringify(f)),
  error: (f) => console.error(JSON.stringify(f)),
};

export interface Deps {
  config: Config | null;
  keyStore: KeyStore;
  dbFor: (connectionString: string) => Db;
  nowSec: () => number;
  log: Logger;
  /** CORS 허용 출처. 없으면 CORS 헤더를 붙이지 않는다. */
  allowedOrigins?: ReadonlySet<string>;
}

type Method = 'GET' | 'POST' | 'PUT' | 'DELETE';
interface MethodSpec {
  auth: boolean;
  /** JSON 본문을 읽는가(인증을 통과한 뒤에만 읽는다) */
  body?: boolean;
  run?: (ctx: R.Ctx) => Promise<unknown>;
}
interface Route {
  /** 로그용 경로 이름(예: /txns/:id) */
  name: string;
  segments: string[];
  methods: Partial<Record<Method, MethodSpec>>;
}
const route = (name: string, methods: Route['methods']): Route => ({ name, segments: name.split('/').filter(Boolean), methods });

const ROUTES: Route[] = [
  route('/health', { GET: { auth: false } }),
  route('/auth/me', {
    GET: {
      auth: true,
      run: async ({ id, db }) => {
        const [rows] = await runAsUser(db, id, [{ text: 'select mb_current_user() as uid', params: [] }]);
        return { uid: rows?.[0]?.uid ?? null };
      },
    },
  }),
  // 모든 기기 로그아웃: 이 토큰의 로그인(auth_time) 이전 세션 전부 거부. 같은 트랜잭션 컨텍스트도 즉시 해제.
  route('/auth/logout', {
    POST: {
      auth: true,
      run: async ({ id, db }) => {
        const [rows] = await runAsUser(db, id, [
          { text: "select mb_revoke_sessions('all', $1) as revoked_after", params: [id.iat] },
        ]);
        return { revoked_after: Number(rows?.[0]?.revoked_after) };
      },
    },
  }),
  // 비밀번호 변경 뒤: 현재 세션만 남기고 이전 세션 거부.
  route('/auth/revoke-others', {
    POST: {
      auth: true,
      run: async ({ id, db }) => {
        const [rows] = await runAsUser(db, id, [
          { text: "select mb_revoke_sessions('others', null, $1) as revoked_after", params: [id.authTime] },
        ]);
        return { revoked_after: Number(rows?.[0]?.revoked_after) };
      },
    },
  }),
  route('/portfolio', { GET: { auth: true, run: R.portfolio } }),
  route('/accounts', { GET: { auth: true, run: R.listAccounts }, POST: { auth: true, body: true, run: R.createAccount } }),
  route('/accounts/:id', { PUT: { auth: true, body: true, run: R.updateAccount }, DELETE: { auth: true, run: R.deleteAccount } }),
  route('/assets', { GET: { auth: true, run: R.listAssets }, POST: { auth: true, body: true, run: R.createAsset } }),
  route('/assets/:id', { PUT: { auth: true, body: true, run: R.updateAsset }, DELETE: { auth: true, run: R.deleteAsset } }),
  route('/txns', { GET: { auth: true, run: R.listTxns }, POST: { auth: true, body: true, run: R.createTxn } }),
  route('/txns/:id', { PUT: { auth: true, body: true, run: R.updateTxn }, DELETE: { auth: true, run: R.deleteTxn } }),
  route('/prices/latest', { GET: { auth: true, run: R.latestPrices } }),
  route('/prices', { PUT: { auth: true, body: true, run: R.putManualPrice } }),
  route('/fx/latest', { GET: { auth: true, run: R.latestFx } }),
  route('/prices/history', { GET: { auth: true, run: R.priceHistory } }),
  route('/fx/history', { GET: { auth: true, run: R.fxHistory } }),
  route('/sources', { GET: { auth: true, run: R.listSources } }),
  route('/history', { GET: { auth: true, run: R.history } }),
  // Phase 7-3.2 공용 종목 검색·자산 연결(공용 종목은 읽기만)
  route('/instruments', { GET: { auth: true, run: I.searchInstruments } }),
  route('/assets/:id/instrument', { GET: { auth: true, run: I.getAssetInstrument }, PUT: { auth: true, body: true, run: I.linkAssetInstrument } }),
  // Phase 7-2 투자 설정·월별 계획
  route('/settings', { GET: { auth: true, run: P.getSettings } }),
  route('/settings/budget', { PUT: { auth: true, body: true, run: P.putBudget } }),
  route('/settings/targets', { PUT: { auth: true, body: true, run: P.putTargets } }),
  route('/settings/risk', { PUT: { auth: true, body: true, run: P.putRisk } }),
  route('/settings/asset-targets', { PUT: { auth: true, body: true, run: P.putAssetTargets } }),
  route('/plans', { GET: { auth: true, run: P.listPlans }, POST: { auth: true, body: true, run: P.createPlan } }),
  route('/plans/:id', { GET: { auth: true, run: P.getPlan }, PUT: { auth: true, body: true, run: P.updatePlan } }),
  route('/plans/:id/approve', { POST: { auth: true, run: P.approvePlan } }),
  route('/plans/:id/execute', { POST: { auth: true, body: true, run: P.recordExecution } }),
  route('/plans/:id/cancel', { POST: { auth: true, run: P.cancelPlan } }),
];

function match(pathname: string): { route: Route; params: Record<string, string> } | null {
  const parts = pathname.split('/').filter(Boolean);
  for (const r of ROUTES) {
    if (r.segments.length !== parts.length) continue;
    const params: Record<string, string> = {};
    let ok = true;
    for (let i = 0; i < parts.length; i++) {
      const seg = r.segments[i]!;
      const part = decodeURIComponent(parts[i]!);
      if (seg.startsWith(':')) params[seg.slice(1)] = part;
      else if (seg !== part) {
        ok = false;
        break;
      }
    }
    if (ok) return { route: r, params };
  }
  return null;
}

const MAX_BODY_BYTES = 32 * 1024;

/** JSON 객체 본문만 받는다. 크기·형식이 틀리면 400(본문 내용은 로그에 남기지 않음). */
async function readBody(req: Request): Promise<Body> {
  if (!(req.headers.get('content-type') ?? '').toLowerCase().startsWith('application/json')) {
    throw new ApiError('invalid_input', 'content_type', 'body');
  }
  const declared = Number(req.headers.get('content-length') ?? '0');
  if (declared > MAX_BODY_BYTES) throw new ApiError('invalid_input', 'too_large', 'body');
  const text = await req.text();
  if (text.length > MAX_BODY_BYTES) throw new ApiError('invalid_input', 'too_large', 'body');
  let v: unknown;
  try {
    v = JSON.parse(text);
  } catch {
    throw new ApiError('invalid_input', 'json', 'body');
  }
  if (v === null || typeof v !== 'object' || Array.isArray(v)) throw new ApiError('invalid_input', 'json', 'body');
  return v as Body;
}

const BASE_HEADERS = {
  'content-type': 'application/json; charset=utf-8',
  'cache-control': 'no-store',
  'x-content-type-options': 'nosniff',
};

function json(status: number, body: unknown, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...BASE_HEADERS, ...extra } });
}

/**
 * 인증 순서: ① 설정 ② Bearer 토큰 형식 ③ 서명·클레임 검증 ④ 허용 UID ⑤ (업무 처리에서) Neon 트랜잭션
 * 첫 SQL mb_begin_request. ①~④ 에서 실패하면 요청 본문도 읽지 않고 DB 도 호출하지 않는다.
 * 본문은 검증 함수가 정한 키만 읽는다(본문의 user_id 를 신뢰하지 않음).
 */
async function authenticate(req: Request, deps: Deps): Promise<{ id: Identity; config: Config }> {
  const config = deps.config;
  if (!config) throw new ApiError('server_misconfigured');
  const header = req.headers.get('authorization');
  if (!header) throw new ApiError('missing_token');
  const m = /^Bearer ([^\s]+)$/.exec(header);
  if (!m?.[1]) throw new ApiError('malformed_token');
  const id = await verifyFirebaseIdToken(m[1], {
    projectId: config.projectId,
    keyStore: deps.keyStore,
    nowSec: deps.nowSec(),
  });
  if (!config.allowedUids.has(id.uid)) throw new ApiError('not_allowed');
  return { id, config };
}

/**
 * CORS 허용 출처(Flutter 웹 앱 주소). 쉼표로 구분한 정확한 출처만 받는다(와일드카드 없음).
 * 예: "https://example.github.io,http://localhost:5180". 형식이 틀린 항목은 버린다. 비어 있으면 CORS 헤더 없음.
 */
export function parseOrigins(raw: string | undefined): ReadonlySet<string> {
  return new Set(
    (raw ?? '')
      .split(',')
      .map((s) => s.trim().toLowerCase())
      .filter((s) => /^https?:\/\/[a-z0-9.-]+(:\d{1,5})?$/.test(s)),
  );
}

/** 요청 Origin 이 허용 목록에 있을 때만 그 출처를 돌려준다(쿠키를 쓰지 않으므로 credentials 없음). */
function corsHeaders(req: Request, allowed: ReadonlySet<string>): Record<string, string> {
  if (allowed.size === 0) return {};
  const origin = req.headers.get('origin')?.toLowerCase();
  const h: Record<string, string> = { vary: 'Origin' };
  if (origin && allowed.has(origin)) h['access-control-allow-origin'] = origin;
  return h;
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  const allowedOrigins = deps.allowedOrigins ?? new Set<string>();
  return async (req) => {
    const started = Date.now();
    const url = new URL(req.url);
    const found = match(url.pathname);
    const logBase = { method: req.method, route: found ? found.route.name : 'unknown' };
    const cors = corsHeaders(req, allowedOrigins);
    const allowList = found ? `${Object.keys(found.route.methods).join(', ')}, OPTIONS` : '';
    try {
      if (!found) throw new ApiError('not_found');
      // CORS 사전 요청: 인증·DB 없이 허용 메서드·헤더만 알려 준다(허용 출처가 아니면 허용 헤더 없음 → 브라우저가 막음)
      if (req.method === 'OPTIONS') {
        deps.log.info({ event: 'preflight', ...logBase, status: 204, ms: Date.now() - started });
        const allow: Record<string, string> = cors['access-control-allow-origin']
          ? {
              'access-control-allow-methods': allowList,
              'access-control-allow-headers': 'authorization, content-type',
              'access-control-max-age': '600',
            }
          : {};
        return new Response(null, { status: 204, headers: { 'cache-control': 'no-store', ...cors, ...allow } });
      }
      const spec = found.route.methods[req.method as Method];
      if (!spec) throw new ApiError('method_not_allowed');
      let status = 200;
      let body: unknown = { status: 'ok' };
      if (spec.auth && spec.run) {
        const { id, config } = await authenticate(req, deps);
        const ctx: R.Ctx = {
          id,
          db: deps.dbFor(config.databaseUrl),
          params: found.params,
          body: spec.body ? await readBody(req) : {},
          query: url.searchParams,
        };
        const result = await spec.run(ctx);
        if (result instanceof R.Created) {
          status = 201;
          body = result.body;
        } else {
          body = result;
        }
      }
      deps.log.info({ event: 'request', ...logBase, status, ms: Date.now() - started });
      return json(status, body, cors);
    } catch (e) {
      const err = e instanceof ApiError ? e : new ApiError('db_error', 'unexpected');
      const fields = { event: 'request', ...logBase, status: err.status, code: err.code, detail: err.detail, ms: Date.now() - started };
      if (err.status >= 500) deps.log.error(fields);
      else deps.log.info(fields);
      // 오류 응답에도 CORS 헤더를 붙여야 웹 앱이 오류 코드(session_revoked 등)를 읽을 수 있다
      const extra: Record<string, string> = { ...cors, ...(err.status === 401 ? { 'www-authenticate': 'Bearer' } : {}) };
      if (err.code === 'method_not_allowed') extra.allow = allowList;
      const payload: Record<string, string> = { error: err.code };
      if (err.field && (err.code === 'invalid_input' || err.code === 'conflict' || err.code === 'not_found')) payload.field = err.field;
      return json(err.status, payload, extra);
    }
  };
}
