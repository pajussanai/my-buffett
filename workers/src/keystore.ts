import { importX509 } from 'jose';
import { ApiError } from './errors';

/**
 * Firebase ID 토큰 서명 키 주소. 응답은 JWKS 가 아니라 `{ "<kid>": "-----BEGIN CERTIFICATE-----…" }` 형태의
 * JSON 객체다(2026-11-26 실제 응답 확인). Cache-Control max-age 만큼 캐시한다.
 * https://firebase.google.com/docs/auth/admin/verify-id-tokens
 */
export const FIREBASE_CERTS_URL =
  'https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com';

export interface KeyStore {
  /** kid 에 맞는 공개키. 모르는 kid 면 invalid_token, 키 원본을 못 받으면 key_source_unavailable. */
  getKey(kid: string): Promise<CryptoKey>;
}

export interface KeyStoreOptions {
  /** 인증서 JSON 을 받는다(운영: fetch(FIREBASE_CERTS_URL)). */
  fetchCerts: () => Promise<Response>;
  nowMs?: () => number;
  /** 모르는 kid 때문에 다시 받는 최소 간격(공격자가 조회를 남발하게 하지 못하게). */
  minRefetchIntervalMs?: number;
  /** 갱신 실패 시 만료된 키를 계속 쓸 수 있는 유예(Google 장애 대비). */
  staleGraceMs?: number;
  /** max-age 가 없을 때 캐시 시간(초). */
  defaultMaxAgeSec?: number;
  minMaxAgeSec?: number;
  maxMaxAgeSec?: number;
}

const MAX_KEYS = 20;
const MIN_RSA_BITS = 2048;

/** `public, max-age=24572, must-revalidate, no-transform` → 24572. 없거나 잘못되면 null. */
export function parseMaxAge(cacheControl: string | null): number | null {
  if (!cacheControl) return null;
  for (const part of cacheControl.split(',')) {
    const m = /^\s*max-age\s*=\s*"?(\d{1,10})"?\s*$/i.exec(part);
    if (m) return Number(m[1]);
  }
  return null;
}

export class FirebaseKeyStore implements KeyStore {
  private keys = new Map<string, CryptoKey>();
  private expiresAtMs = 0;
  private lastFetchMs = Number.NEGATIVE_INFINITY;
  private inflight: Promise<void> | null = null;
  /** 실제로 인증서를 받은 횟수(시험·관찰용). */
  fetchCount = 0;

  private readonly now: () => number;
  private readonly minRefetchIntervalMs: number;
  private readonly staleGraceMs: number;
  private readonly defaultMaxAgeSec: number;
  private readonly minMaxAgeSec: number;
  private readonly maxMaxAgeSec: number;

  constructor(private readonly opts: KeyStoreOptions) {
    this.now = opts.nowMs ?? (() => Date.now());
    this.minRefetchIntervalMs = opts.minRefetchIntervalMs ?? 60_000;
    this.staleGraceMs = opts.staleGraceMs ?? 3_600_000;
    this.defaultMaxAgeSec = opts.defaultMaxAgeSec ?? 300;
    this.minMaxAgeSec = opts.minMaxAgeSec ?? 60;
    this.maxMaxAgeSec = opts.maxMaxAgeSec ?? 86_400;
  }

  async getKey(kid: string): Promise<CryptoKey> {
    const now = this.now();
    if (now < this.expiresAtMs) {
      const cached = this.keys.get(kid);
      if (cached) return cached;
      // 캐시는 유효하지만 모르는 kid: 키 교체일 수 있으니 다시 받는다(간격 제한).
      if (now - this.lastFetchMs < this.minRefetchIntervalMs) {
        throw new ApiError('invalid_token', 'unknown_kid');
      }
      await this.refreshOrUnavailable();
    } else {
      try {
        await this.refresh();
      } catch {
        const stale = this.keys.get(kid);
        if (stale && now < this.expiresAtMs + this.staleGraceMs) return stale;
        throw new ApiError('key_source_unavailable');
      }
    }
    const key = this.keys.get(kid);
    if (key) return key;
    throw new ApiError('invalid_token', 'unknown_kid');
  }

  private async refreshOrUnavailable(): Promise<void> {
    try {
      await this.refresh();
    } catch {
      throw new ApiError('key_source_unavailable');
    }
  }

  /** 동시에 여러 요청이 와도 한 번만 받는다. */
  private refresh(): Promise<void> {
    this.inflight ??= this.load().finally(() => {
      this.inflight = null;
    });
    return this.inflight;
  }

  private async load(): Promise<void> {
    this.lastFetchMs = this.now();
    this.fetchCount++;
    const res = await this.opts.fetchCerts();
    if (!res.ok) throw new Error(`certs http ${res.status}`);
    const body: unknown = await res.json();
    if (body === null || typeof body !== 'object' || Array.isArray(body)) {
      throw new Error('certs: JSON 객체가 아님');
    }
    const entries = Object.entries(body as Record<string, unknown>);
    if (entries.length === 0 || entries.length > MAX_KEYS) throw new Error('certs: 키 개수 이상');
    const next = new Map<string, CryptoKey>();
    for (const [kid, pem] of entries) {
      // JWKS({ keys: [...] }) 같은 다른 형식은 여기서 거부된다.
      if (!kid || typeof pem !== 'string' || !pem.startsWith('-----BEGIN CERTIFICATE-----')) {
        throw new Error('certs: X.509 PEM 아님');
      }
      const key = await importX509(pem, 'RS256');
      const alg = key.algorithm as CryptoKeyRsaKeyAlgorithm;
      if (alg.name !== 'RSASSA-PKCS1-v1_5' || alg.modulusLength < MIN_RSA_BITS) {
        throw new Error('certs: RSA 2048 이상 아님');
      }
      next.set(kid, key);
    }
    const maxAge = parseMaxAge(res.headers.get('cache-control')) ?? this.defaultMaxAgeSec;
    const ttlSec = Math.min(Math.max(maxAge, this.minMaxAgeSec), this.maxMaxAgeSec);
    // 교체: 새 응답에 없는 kid 는 버린다(폐기된 키로 서명한 토큰 거부).
    this.keys = next;
    this.expiresAtMs = this.now() + ttlSec * 1000;
  }
}
