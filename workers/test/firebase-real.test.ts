// 실제 Firebase 공개 인증서(공개 엔드포인트, 인증·계정 불필요)를 workerd 에서 받아 형식과 jose 호환성 확인
import { importX509 } from 'jose';
import { describe, expect, it } from 'vitest';
import { FIREBASE_CERTS_URL, FirebaseKeyStore, parseMaxAge } from '../src/keystore';
import { ApiError } from '../src/errors';
import { env } from 'cloudflare:test';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=firebase-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'firebase-real');

describe.skipIf(!ON)('실제 Firebase 인증서(securetoken@system.gserviceaccount.com)', () => {
  it('응답은 JWKS 가 아니라 { kid: X.509 PEM } 객체이고, 모든 인증서가 jose importX509 로 RS256 2048비트 키가 된다', async () => {
    const res = await fetch(FIREBASE_CERTS_URL);
    expect(res.status).toBe(200);
    const maxAge = parseMaxAge(res.headers.get('cache-control'));
    expect(maxAge, 'Cache-Control max-age').toBeGreaterThan(0);
    const body = (await res.json()) as Record<string, unknown>;
    expect(Array.isArray(body)).toBe(false);
    expect('keys' in body, 'JWKS 형식 아님').toBe(false);
    const kids = Object.keys(body);
    expect(kids.length).toBeGreaterThanOrEqual(1);
    for (const kid of kids) {
      const pem = body[kid] as string;
      expect(pem.startsWith('-----BEGIN CERTIFICATE-----')).toBe(true);
      const key = await importX509(pem, 'RS256');
      const alg = key.algorithm as CryptoKeyRsaKeyAlgorithm;
      expect([alg.name, alg.modulusLength, key.usages.join()]).toEqual(['RSASSA-PKCS1-v1_5', 2048, 'verify']);
    }
  });

  it('FirebaseKeyStore 가 실제 엔드포인트에서 키를 받고, 모르는 kid 는 거부', async () => {
    const ks = new FirebaseKeyStore({ fetchCerts: () => fetch(FIREBASE_CERTS_URL) });
    const kids = Object.keys((await (await fetch(FIREBASE_CERTS_URL)).json()) as object);
    await expect(ks.getKey(kids[0]!)).resolves.toBeTruthy();
    const e = await ks.getKey('kid-not-from-google').catch((x: unknown) => x);
    expect(e).toBeInstanceOf(ApiError);
    expect((e as ApiError).code).toBe('invalid_token');
    expect(ks.fetchCount).toBe(1);
  });
});
