import { decodeProtectedHeader, errors as joseErrors, jwtVerify } from 'jose';
import { ApiError } from './errors';
import type { KeyStore } from './keystore';

/** 검증을 통과한 토큰에서 쓰는 값만 */
export interface Identity {
  uid: string;
  authTime: number;
  iat: number;
  exp: number;
}

export interface VerifyOptions {
  projectId: string;
  keyStore: KeyStore;
  nowSec: number;
  /** 시계 오차 허용(초). exp·iat·auth_time 모두에 적용. */
  clockToleranceSec?: number;
}

const JWT_SHAPE = /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;
const MAX_TOKEN_LENGTH = 4096;

/**
 * Firebase ID 토큰 검증(https://firebase.google.com/docs/auth/admin/verify-id-tokens 의 규칙).
 * alg=RS256, kid 로 고른 공개키 서명, iss=https://securetoken.google.com/<프로젝트>, aud=<프로젝트>,
 * exp 미래, iat·auth_time 과거, sub 비어 있지 않음(≤128자).
 */
export async function verifyFirebaseIdToken(token: string, opts: VerifyOptions): Promise<Identity> {
  const tol = opts.clockToleranceSec ?? 30;
  // 서명 부분이 비어 있는 alg:none 형식은 모양 검사에서 먼저 걸린다.
  if (token.length > MAX_TOKEN_LENGTH || !JWT_SHAPE.test(token)) {
    throw new ApiError('malformed_token');
  }
  let header: ReturnType<typeof decodeProtectedHeader>;
  try {
    header = decodeProtectedHeader(token);
  } catch {
    throw new ApiError('malformed_token');
  }
  // 알고리즘은 헤더가 아니라 우리가 정한다(alg 혼동 공격 차단).
  if (header.alg !== 'RS256') throw new ApiError('invalid_token', 'alg');
  if (typeof header.kid !== 'string' || header.kid.length === 0 || header.kid.length > 128) {
    throw new ApiError('invalid_token', 'kid');
  }
  const key = await opts.keyStore.getKey(header.kid);

  let payload: Record<string, unknown>;
  try {
    ({ payload } = await jwtVerify(token, key, {
      algorithms: ['RS256'],
      issuer: `https://securetoken.google.com/${opts.projectId}`,
      audience: opts.projectId,
      clockTolerance: tol,
      currentDate: new Date(opts.nowSec * 1000),
      requiredClaims: ['sub', 'iat', 'exp', 'auth_time'],
    }));
  } catch (e) {
    if (e instanceof joseErrors.JWTExpired) throw new ApiError('token_expired');
    if (e instanceof joseErrors.JWSSignatureVerificationFailed) throw new ApiError('invalid_token', 'signature');
    if (e instanceof joseErrors.JWTClaimValidationFailed) throw new ApiError('invalid_token', `claim_${e.claim}`);
    throw new ApiError('invalid_token', 'verify');
  }

  const { sub, iat, exp, auth_time: authTime } = payload;
  if (typeof sub !== 'string' || sub.length === 0 || sub.length > 128) throw new ApiError('invalid_token', 'sub');
  if (!isEpoch(iat) || iat > opts.nowSec + tol) throw new ApiError('invalid_token', 'iat');
  if (!isEpoch(authTime) || authTime > opts.nowSec + tol) throw new ApiError('invalid_token', 'auth_time');
  if (!isEpoch(exp)) throw new ApiError('invalid_token', 'exp');
  return { uid: sub, authTime, iat, exp };
}

function isEpoch(v: unknown): v is number {
  return typeof v === 'number' && Number.isSafeInteger(v) && v > 0;
}
