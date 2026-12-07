// Firebase 인증서 캐시: 형식, max-age, 재조회, 장애, 교체
import { importX509 } from 'jose';
import { describe, expect, it } from 'vitest';
import { ApiError } from '../src/errors';
import { FirebaseKeyStore, parseMaxAge } from '../src/keystore';
import { k1Cert, k2Cert, weakCert } from './fixtures/keys';
import { CertServer, Clock } from './helpers';

function store(over: Partial<ConstructorParameters<typeof FirebaseKeyStore>[0]> = {}) {
  const clock = new Clock();
  const certs = new CertServer();
  const ks = new FirebaseKeyStore({ fetchCerts: certs.fetch, nowMs: () => clock.ms, ...over });
  return { clock, certs, ks };
}

async function code(p: Promise<unknown>): Promise<string | null> {
  try {
    await p;
    return null;
  } catch (e) {
    return e instanceof ApiError ? e.code : `other:${String(e)}`;
  }
}

describe('X.509 공개키', () => {
  it('jose importX509: 자체 서명 인증서 → RSASSA-PKCS1-v1_5 / SHA-256 / 2048비트 검증용 키', async () => {
    const key = await importX509(k1Cert, 'RS256');
    const alg = key.algorithm as CryptoKeyRsaKeyAlgorithm;
    expect(alg.name).toBe('RSASSA-PKCS1-v1_5');
    expect((alg.hash as { name: string }).name).toBe('SHA-256');
    expect(alg.modulusLength).toBe(2048);
    expect(key.usages).toEqual(['verify']);
    expect(key.type).toBe('public');
  });

  it('parseMaxAge: Google 형식·대소문자·따옴표·없음', () => {
    expect(parseMaxAge('public, max-age=24572, must-revalidate, no-transform')).toBe(24572);
    expect(parseMaxAge('Max-Age="60"')).toBe(60);
    expect(parseMaxAge('no-cache')).toBeNull();
    expect(parseMaxAge(null)).toBeNull();
    expect(parseMaxAge('max-age=abc')).toBeNull();
  });
});

describe('캐시와 max-age', () => {
  it('max-age 안에서는 다시 받지 않고, 지나면 다시 받는다', async () => {
    const { clock, certs, ks } = store();
    certs.maxAge = 600;
    await ks.getKey('kid-1');
    await ks.getKey('kid-1');
    clock.advance(599);
    await ks.getKey('kid-1');
    expect(certs.calls).toBe(1);
    clock.advance(2);
    await ks.getKey('kid-1');
    expect(certs.calls).toBe(2);
  });

  it('max-age 범위 제한: 5초 → 60초, 1000만 초 → 24시간, 없음 → 300초', async () => {
    for (const [maxAge, ttl] of [[5, 60], [10_000_000, 86_400], [null, 300]] as const) {
      const { clock, certs, ks } = store();
      certs.maxAge = maxAge;
      await ks.getKey('kid-1');
      clock.advance(ttl - 1);
      await ks.getKey('kid-1');
      expect(certs.calls, `${maxAge} 직전`).toBe(1);
      clock.advance(1);
      await ks.getKey('kid-1');
      expect(certs.calls, `${maxAge} 만료`).toBe(2);
    }
  });

  it('동시 요청은 한 번만 받는다', async () => {
    const { certs, ks } = store();
    await Promise.all(Array.from({ length: 10 }, () => ks.getKey('kid-1')));
    expect(certs.calls).toBe(1);
  });
});

describe('알 수 없는 kid·키 교체', () => {
  it('모르는 kid → 즉시 1회 재조회(간격 60초 경과 시), 새 키가 있으면 통과', async () => {
    const { clock, certs, ks } = store();
    await ks.getKey('kid-1');
    certs.certs = { 'kid-1': k1Cert, 'kid-2': k2Cert };
    clock.advance(60);
    await expect(ks.getKey('kid-2')).resolves.toBeTruthy();
    expect(certs.calls).toBe(2);
  });

  it('모르는 kid 를 남발해도 60초에 한 번만 재조회', async () => {
    const { clock, certs, ks } = store();
    await ks.getKey('kid-1');
    clock.advance(61);
    for (let i = 0; i < 20; i++) expect(await code(ks.getKey(`kid-x${i}`))).toBe('invalid_token');
    expect(certs.calls).toBe(2);
  });

  it('교체로 빠진 kid 는 새로 받은 뒤 거부', async () => {
    const { clock, certs, ks } = store();
    await ks.getKey('kid-1');
    certs.certs = { 'kid-2': k2Cert };
    clock.advance(3600);
    expect(await code(ks.getKey('kid-1'))).toBe('invalid_token');
    await expect(ks.getKey('kid-2')).resolves.toBeTruthy();
  });
});

describe('조회 실패', () => {
  it('처음부터 실패 → key_source_unavailable(503)', async () => {
    const { certs, ks } = store();
    certs.fail = true;
    expect(await code(ks.getKey('kid-1'))).toBe('key_source_unavailable');
  });

  it('HTTP 500·JSON 아님·JWKS 형식·PEM 아님·빈 객체·약한 키(1024비트) → 키로 쓰지 않음', async () => {
    const bodies: [string, number, string | null, Record<string, string> | null][] = [
      ['http 500', 500, null, null],
      ['JSON 아님', 200, 'not json', null],
      ['JWKS 형식', 200, JSON.stringify({ keys: [{ kty: 'RSA', kid: 'kid-1', n: 'x', e: 'AQAB' }] }), null],
      ['PEM 아님', 200, null, { 'kid-1': 'MIIB...' }],
      ['빈 객체', 200, '{}', null],
      ['약한 키', 200, null, { 'kid-1': weakCert }],
    ];
    for (const [name, status, raw, certsBody] of bodies) {
      const { certs, ks } = store();
      certs.status = status;
      certs.rawBody = raw;
      if (certsBody) certs.certs = certsBody;
      expect(await code(ks.getKey('kid-1')), name).toBe('key_source_unavailable');
    }
  });

  it('만료 후 갱신 실패 → 1시간 유예 동안 직전 키 사용, 유예가 지나면 503', async () => {
    const { clock, certs, ks } = store();
    certs.maxAge = 600;
    await ks.getKey('kid-1');
    certs.fail = true;
    clock.advance(600 + 3000);
    await expect(ks.getKey('kid-1')).resolves.toBeTruthy();
    clock.advance(700);
    expect(await code(ks.getKey('kid-1'))).toBe('key_source_unavailable');
  });

  it('캐시 유효 중 모르는 kid 재조회가 실패 → 503(기존 키는 계속 사용)', async () => {
    const { clock, certs, ks } = store();
    await ks.getKey('kid-1');
    certs.fail = true;
    clock.advance(61);
    expect(await code(ks.getKey('kid-2'))).toBe('key_source_unavailable');
    await expect(ks.getKey('kid-1')).resolves.toBeTruthy();
  });
});
