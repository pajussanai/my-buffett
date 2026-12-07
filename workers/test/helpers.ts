import { importPKCS8, SignJWT } from 'jose';
import type { Deps, LogFields, Logger } from '../src/app';
import type { Db, Rows, Statement } from '../src/db';
import { FirebaseKeyStore } from '../src/keystore';
import { k1Cert, k1Key } from './fixtures/keys';

export const PROJECT = 'mb-test-project';
export const ISS = `https://securetoken.google.com/${PROJECT}`;
export const NOW = 1_800_000_000; // 고정 시각(초)

/** 시험용 시계 */
export class Clock {
  ms = NOW * 1000;
  sec = () => Math.floor(this.ms / 1000);
  advance(sec: number) {
    this.ms += sec * 1000;
  }
}

export interface TokenOptions {
  key?: string;
  kid?: string | null;
  claims?: Record<string, unknown>;
  omit?: string[];
  header?: Record<string, unknown>;
}

/** 테스트 키로 서명한 Firebase 형식 ID 토큰 */
export async function makeToken(o: TokenOptions = {}): Promise<string> {
  const payload: Record<string, unknown> = {
    iss: ISS,
    aud: PROJECT,
    sub: 'uid-A',
    user_id: 'uid-A',
    iat: NOW - 10,
    exp: NOW + 3590,
    auth_time: NOW - 100,
    firebase: { sign_in_provider: 'password', identities: {} },
    ...o.claims,
  };
  for (const k of o.omit ?? []) delete payload[k];
  const header: Record<string, unknown> = { alg: 'RS256', typ: 'JWT', ...o.header };
  if (o.kid !== null) header.kid = o.kid ?? 'kid-1';
  const key = await importPKCS8(o.key ?? k1Key, 'RS256');
  return new SignJWT(payload).setProtectedHeader(header as { alg: string }).sign(key);
}

const b64 = (v: unknown) =>
  btoa(typeof v === 'string' ? v : JSON.stringify(v)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');

/** 서명 없이 만든 토큰(alg:none 등) */
export function unsignedToken(header: Record<string, unknown>, payload: Record<string, unknown>, signature = ''): string {
  return `${b64(header)}.${b64(payload)}.${signature}`;
}

export function basePayload(): Record<string, unknown> {
  return { iss: ISS, aud: PROJECT, sub: 'uid-A', iat: NOW - 10, exp: NOW + 3590, auth_time: NOW - 100 };
}

/** Google 인증서 엔드포인트 흉내(실제와 같은 형식: { kid: PEM }) */
export class CertServer {
  certs: Record<string, string> = { 'kid-1': k1Cert };
  maxAge: number | null = 3600;
  fail = false;
  status = 200;
  rawBody: string | null = null;
  calls = 0;

  fetch = async (): Promise<Response> => {
    this.calls++;
    if (this.fail) throw new TypeError('fetch failed');
    const headers: Record<string, string> = { 'content-type': 'application/json; charset=UTF-8' };
    if (this.maxAge !== null) headers['cache-control'] = `public, max-age=${this.maxAge}, must-revalidate, no-transform`;
    return new Response(this.rawBody ?? JSON.stringify(this.certs), { status: this.status, headers });
  };
}

/** DB 흉내: 호출 기록, 결과·오류 지정 */
export class FakeDb implements Db {
  calls: Statement[][] = [];
  next: (s: Statement[]) => Promise<Rows[]> = async (s) => [
    [{ status: 'ok' }],
    ...s.slice(1).map(() => [{ uid: 'uid-A', revoked_after: '1799999999' }]),
  ];
  async transaction(statements: Statement[]): Promise<Rows[]> {
    this.calls.push(statements);
    return this.next(statements);
  }
}

/** 로그 수집기 */
export class MemoryLogger implements Logger {
  lines: string[] = [];
  info = (f: LogFields) => void this.lines.push(JSON.stringify(f));
  error = (f: LogFields) => void this.lines.push(JSON.stringify(f));
}

export function testDeps(over: Partial<Deps> & { clock?: Clock; certs?: CertServer; db?: FakeDb } = {}) {
  const clock = over.clock ?? new Clock();
  const certs = over.certs ?? new CertServer();
  const db = over.db ?? new FakeDb();
  const log = new MemoryLogger();
  const keyStore = new FirebaseKeyStore({ fetchCerts: certs.fetch, nowMs: () => clock.ms });
  const dbUrls: string[] = [];
  const deps: Deps = {
    config: { projectId: PROJECT, allowedUids: new Set(['uid-A']), databaseUrl: 'postgresql://mb_api:secret-pw@db.example/neondb' },
    keyStore,
    dbFor: (url) => {
      dbUrls.push(url);
      return db;
    },
    nowSec: clock.sec,
    log,
    ...over,
  };
  return { deps, clock, certs, db, log, keyStore, dbUrls };
}

export function req(path: string, init: RequestInit & { token?: string } = {}): Request {
  const headers = new Headers(init.headers);
  if (init.token !== undefined) headers.set('authorization', `Bearer ${init.token}`);
  return new Request(`https://api.test${path}`, { ...init, headers });
}
