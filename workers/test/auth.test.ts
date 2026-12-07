// Firebase ID 토큰 검증과 공격 시험(테스트 전용 RSA 키·자체 서명 인증서, workerd 에서 실행)
import { importPKCS8, SignJWT } from 'jose';
import { describe, expect, it } from 'vitest';
import { ApiError } from '../src/errors';
import { verifyFirebaseIdToken } from '../src/firebase';
import { FirebaseKeyStore } from '../src/keystore';
import { evilKey, k1Cert, k2Cert, k2Key } from './fixtures/keys';
import { basePayload, CertServer, Clock, ISS, makeToken, NOW, PROJECT, unsignedToken } from './helpers';

function setup() {
  const clock = new Clock();
  const certs = new CertServer();
  const keyStore = new FirebaseKeyStore({ fetchCerts: certs.fetch, nowMs: () => clock.ms });
  const verify = (t: string) => verifyFirebaseIdToken(t, { projectId: PROJECT, keyStore, nowSec: clock.sec() });
  return { clock, certs, keyStore, verify };
}

async function rejects(p: Promise<unknown>, code: string, detail?: string) {
  const e = await p.then(
    () => null,
    (x: unknown) => x,
  );
  expect(e, '거부되어야 함').toBeInstanceOf(ApiError);
  expect((e as ApiError).code).toBe(code);
  if (detail) expect((e as ApiError).detail).toBe(detail);
}

describe('정상 토큰', () => {
  it('RS256·kid·iss·aud·exp·iat·auth_time·sub 모두 맞으면 통과', async () => {
    const { verify } = setup();
    const id = await verify(await makeToken());
    expect(id).toEqual({ uid: 'uid-A', authTime: NOW - 100, iat: NOW - 10, exp: NOW + 3590 });
  });

  it('시계 오차 30초 이내(exp 직후, iat·auth_time 직전 미래)는 허용', async () => {
    const { verify } = setup();
    await expect(verify(await makeToken({ claims: { exp: NOW - 20, iat: NOW + 20, auth_time: NOW + 20 } }))).resolves.toBeTruthy();
  });
});

describe('공격·오류 토큰 거부', () => {
  it('서명 변조: payload 의 sub 를 바꾸고 원래 서명 유지', async () => {
    const { verify } = setup();
    const [h, , s] = (await makeToken()).split('.');
    const forged = `${h}.${unsignedToken({}, { ...basePayload(), sub: 'uid-B' }).split('.')[1]}.${s}`;
    await rejects(verify(forged), 'invalid_token', 'signature');
  });

  it('다른 키(공격자 키)로 서명하고 정상 kid 를 붙인 토큰', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ key: evilKey, kid: 'kid-1' })), 'invalid_token', 'signature');
  });

  it('alg:none(서명 없음)', async () => {
    const { verify, certs } = setup();
    await rejects(verify(unsignedToken({ alg: 'none', kid: 'kid-1' }, basePayload())), 'malformed_token');
    // 서명 자리에 아무 값이나 넣어도 alg 검사에서 거부
    await rejects(verify(unsignedToken({ alg: 'none', kid: 'kid-1' }, basePayload(), 'AAAA')), 'invalid_token', 'alg');
    expect(certs.calls, '키 조회 전에 거부').toBe(0);
  });

  it('HS256 혼동 공격: 공개 인증서 PEM 을 HMAC 비밀키로 사용', async () => {
    const { verify, certs } = setup();
    const t = await new SignJWT(basePayload())
      .setProtectedHeader({ alg: 'HS256', kid: 'kid-1' })
      .sign(new TextEncoder().encode(k1Cert));
    await rejects(verify(t), 'invalid_token', 'alg');
    expect(certs.calls).toBe(0);
  });

  it('만료 토큰(exp 가 허용 오차 30초보다 과거)', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ claims: { exp: NOW - 31 } })), 'token_expired');
  });

  it('미래 iat', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ claims: { iat: NOW + 120 } })), 'invalid_token');
  });

  it('미래 auth_time', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ claims: { auth_time: NOW + 120 } })), 'invalid_token', 'auth_time');
  });

  it('잘못된 issuer(다른 프로젝트·다른 발급자)', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ claims: { iss: 'https://securetoken.google.com/other-project' } })), 'invalid_token', 'claim_iss');
    await rejects(verify(await makeToken({ claims: { iss: 'https://evil.example' } })), 'invalid_token', 'claim_iss');
  });

  it('잘못된 audience', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ claims: { aud: 'other-project' } })), 'invalid_token', 'claim_aud');
    await rejects(verify(await makeToken({ claims: { aud: [PROJECT, 'x'].slice(1) } })), 'invalid_token', 'claim_aud');
  });

  it('sub 누락·빈 값·128자 초과·문자열 아님', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ omit: ['sub'] })), 'invalid_token');
    await rejects(verify(await makeToken({ claims: { sub: '' } })), 'invalid_token');
    await rejects(verify(await makeToken({ claims: { sub: 'x'.repeat(129) } })), 'invalid_token');
    await rejects(verify(await makeToken({ claims: { sub: 123 } })), 'invalid_token');
  });

  it('auth_time 누락·숫자 아님·0', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ omit: ['auth_time'] })), 'invalid_token');
    await rejects(verify(await makeToken({ claims: { auth_time: '1799999900' } })), 'invalid_token', 'auth_time');
    await rejects(verify(await makeToken({ claims: { auth_time: 0 } })), 'invalid_token', 'auth_time');
  });

  it('iat·exp 누락', async () => {
    const { verify } = setup();
    await rejects(verify(await makeToken({ omit: ['iat'] })), 'invalid_token');
    await rejects(verify(await makeToken({ omit: ['exp'] })), 'invalid_token');
  });

  it('알 수 없는 kid(다시 받아도 없음) / kid 없음', async () => {
    const { verify, certs } = setup();
    await rejects(verify(await makeToken({ kid: 'kid-unknown' })), 'invalid_token', 'unknown_kid');
    await rejects(verify(await makeToken({ kid: null })), 'invalid_token', 'kid');
    expect(certs.calls, '첫 조회 1회 + 모르는 kid 재조회는 간격 제한(60초) 안이라 없음').toBe(1);
  });

  it('형식 오류: 점 개수·문자·길이', async () => {
    const { verify } = setup();
    for (const t of ['abc', 'a.b', 'a.b.c.d', 'a.b.c!', `${'a'.repeat(4000)}.b.c-${'d'.repeat(200)}`]) {
      await rejects(verify(t), 'malformed_token');
    }
  });
});

describe('키 교체', () => {
  it('새 kid 로 서명한 토큰이 오면 인증서를 다시 받아 통과, 교체 후 빠진 kid 토큰은 거부', async () => {
    const { verify, certs, clock } = setup();
    await verify(await makeToken()); // kid-1 로 캐시
    certs.certs = { 'kid-1': k1Cert, 'kid-2': k2Cert };
    clock.advance(61); // 재조회 간격 제한 경과
    const id = await verify(await makeToken({ key: k2Key, kid: 'kid-2' }));
    expect(id.uid).toBe('uid-A');
    expect(certs.calls).toBe(2);
    // Google 이 kid-1 을 내림 → 캐시 만료 후 kid-1 토큰 거부
    certs.certs = { 'kid-2': k2Cert };
    clock.advance(3600);
    await rejects(verify(await makeToken({ claims: { iat: NOW + 3650, exp: NOW + 7000 } }).then((t) => t)), 'invalid_token');
  });

  it('kid-2 개인키로 서명하고 kid-1 이라고 속이면 거부', async () => {
    const { verify, certs } = setup();
    certs.certs = { 'kid-1': k1Cert, 'kid-2': k2Cert };
    const key = await importPKCS8(k2Key, 'RS256');
    const t = await new SignJWT({ ...basePayload(), iss: ISS }).setProtectedHeader({ alg: 'RS256', kid: 'kid-1' }).sign(key);
    await rejects(verify(t), 'invalid_token', 'signature');
  });
});
