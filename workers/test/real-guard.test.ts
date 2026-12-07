// 기본(모의) 실행 보호 확인: 실제 시험 선택 없음 → 인증키·DB 주소가 시험 환경에 없고, 외부 fetch 는 막힌다.
// .dev.vars 에 DATAGOKR_KEY 가 있어도 통과해야 한다. 값은 출력하지 않는다(빈 값인지만 확인).
import { env } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';
import { REAL_PLANS, realOn } from './real-plans';

describe.skipIf(env.MB_REAL_TESTS !== '')('실제 외부 시험 기본 차단', () => {
  it('선택 없음: 인증키·DB 주소 바인딩이 모두 빈 값(.dev.vars 의 값이 들어오지 않음)', () => {
    const e = env as unknown as Record<string, unknown>;
    const names = ['DATAGOKR_KEY', 'TIINGO_KEY', 'KOREAEXIM_KEY', 'ADMIN_TOKEN', 'INGEST_DB_URL', 'DATABASE_URL_INGEST', 'NEON_TEST_URL', 'MB_API_TEST_URL', 'P6_DB_URL', 'P6_UID'];
    expect(names.filter((n) => typeof e[n] === 'string' && e[n] !== '')).toEqual([]);
    expect(env.MB_REAL_TESTS).toBe('');
  });

  it('선택 없음: 모든 *-real 파일이 꺼짐(realOn 거짓), 이름이 비슷해도 켜지지 않음', () => {
    for (const n of Object.keys(REAL_PLANS) as (keyof typeof REAL_PLANS)[]) expect(realOn(env.MB_REAL_TESTS, n), n).toBe(false);
    expect(realOn('phase734d-real', 'phase734d-real')).toBe(true);
    expect(realOn('phase734d-real,phase735b-real', 'phase735b-real')).toBe(true);
    expect(realOn('phase734', 'phase734-real')).toBe(false);
    expect(realOn('all', 'phase734d-real')).toBe(false);
    expect(realOn('1', 'phase734d-real')).toBe(false);
  });

  it('외부 fetch 차단: 실제로 나가지 않고 호스트만 알리는 오류(질의 문자열은 오류에 남지 않음)', async () => {
    const e = await fetch('https://apis.data.go.kr/x?serviceKey=dummy-not-a-key').catch((x: unknown) => x);
    expect(e).toBeInstanceOf(TypeError);
    expect(String((e as Error).message)).toContain('외부 네트워크 차단');
    expect(String((e as Error).message)).not.toContain('dummy-not-a-key');
  });

  it('계획표: 외부 API 를 부르는 파일은 호출 수·대상이 적혀 있음', () => {
    for (const [n, p] of Object.entries(REAL_PLANS)) {
      expect(p.targets.length, n).toBeGreaterThan(0);
      expect(Number.isInteger(p.apiCalls) && p.apiCalls >= 0, n).toBe(true);
    }
    const api = Object.entries(REAL_PLANS).filter(([, p]) => p.apiCalls > 0).map(([n]) => n).sort();
    expect(api).toEqual(['firebase-real', 'phase734-real', 'phase734b-real', 'phase734d-real', 'phase735b-real', 'phase73b-real']);
  });
});
