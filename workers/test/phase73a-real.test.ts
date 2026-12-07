// Phase 7-3.3 실제 개발 DB — 수집 전 단계(승인된 임시 mb_ingest LOGIN 동안만, workers/.dev.vars 의 DATABASE_URL_INGEST 가 있을 때).
//   1) mb_ingest 실제 권한: 공용 표 읽기·쓰기, 삭제·사용자 표 거부(질의 계획 단계에서 거부 — 데이터 영향 없음)
//   2) 수집 대상 종목 등록(UPBIT:KRW-BTC, UPBIT:KRW-ETH) — 등록 도구와 같은 검증(validateInstrument)·SQL(REGISTRY_SQL.insert)
// 주소·비밀번호는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { REGISTRY_SQL, validateInstrument } from '../src/ingest/registry';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase73a-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase73a-real');

const ingestUrl = env.INGEST_DB_URL;
const ownerUrl = env.NEON_TEST_URL;

async function sqlstate(p: Promise<unknown>): Promise<string> {
  try {
    await p;
    return 'OK';
  } catch (e) {
    return String((e as { code?: string }).code ?? 'NOCODE');
  }
}

describe.skipIf(!ON || !ingestUrl || !ownerUrl)('Phase 7-3.3 A: mb_ingest 실제 권한·수집 대상 등록', () => {
  it('역할 상태: mb_ingest 만 LOGIN(임시), mb_api 는 NOLOGIN', async () => {
    const owner = neon(ownerUrl);
    const [roles] = await owner.transaction([owner.query("select rolname, rolcanlogin, rolbypassrls from pg_roles where rolname in ('mb_api','mb_ingest') order by 1")], { readOnly: true });
    expect((roles as any[]).map((r) => [r.rolname, r.rolcanlogin, r.rolbypassrls])).toEqual([['mb_api', false, false], ['mb_ingest', true, false]]);
  });

  it('mb_ingest 실제 동작: 공용 표 읽기 가능, 삭제·사용자 표·mb_begin_request 거부(42501)', async () => {
    const sql = neon(ingestUrl);
    const [who] = await sql.transaction([sql.query('select current_user u')]);
    expect((who as any[])[0].u).toBe('mb_ingest');
    const read = await sql.transaction([sql.query('select count(*)::int n from instrument'), sql.query('select count(*)::int n from fx_daily'), sql.query('select count(*)::int n from data_source')]);
    expect(read).toHaveLength(3);
    // where false: 행에 닿지 않고 권한만 검사된다
    expect(await sqlstate(sql.query('delete from instrument_price_daily where false'))).toBe('42501');
    expect(await sqlstate(sql.query('delete from instrument where false'))).toBe('42501');
    expect(await sqlstate(sql.query('delete from fx_daily where false'))).toBe('42501');
    for (const t of ['account', 'asset', 'txn', 'price_daily', 'settings_history', 'monthly_plan']) {
      expect(await sqlstate(sql.query(`select 1 from ${t} limit 0`)), t).toBe('42501');
    }
    expect(await sqlstate(sql.query("select mb_begin_request('x', 1, false)"))).toBe('42501');
  });

  it('수집 대상 등록: BTC·ETH(이미 있으면 그대로), 잘못된 입력은 검증에서 거부', async () => {
    const sql = neon(ingestUrl);
    const specs = [
      { exchange: 'UPBIT', symbol: 'KRW-BTC', name: '비트코인', kind: 'crypto', source_id: 'upbit', source_symbol: 'KRW-BTC' },
      { exchange: 'UPBIT', symbol: 'KRW-ETH', name: '이더리움', kind: 'crypto', source_id: 'upbit', source_symbol: 'KRW-ETH' },
    ];
    for (const s of specs) {
      const v = validateInstrument(s);
      const [cur] = await sql.transaction([sql.query(REGISTRY_SQL.get, [v.id])]);
      if ((cur as any[]).length) continue;
      const [rows] = await sql.transaction([sql.query(REGISTRY_SQL.insert, [v.id, v.name, v.kind, v.currency, v.source_id, v.source_symbol, JSON.stringify(v.alt_symbols)])]);
      expect((rows as any[])[0].id).toBe(v.id);
    }
    // 같은 (출처, 기호) 중복 → 0행
    const v = validateInstrument({ exchange: 'UPBIT', symbol: 'KRW-BTC', name: '중복', kind: 'crypto', source_id: 'upbit', source_symbol: 'KRW-BTC' });
    const [dup] = await sql.transaction([sql.query(REGISTRY_SQL.insert, ['UPBIT:KRW-BTC2', v.name, v.kind, v.currency, v.source_id, v.source_symbol, '{}'])]);
    expect(dup).toHaveLength(0);
    expect(() => validateInstrument({ ...specs[0], currency: 'USD' })).toThrow();
    const [list] = await sql.transaction([sql.query("select id, currency::text c, kind, source_id, source_symbol, is_active from instrument where id like 'UPBIT:%' order by id")]);
    expect((list as any[]).map((r) => [r.id, r.c, r.kind, r.source_id, r.source_symbol, r.is_active])).toEqual([
      ['UPBIT:KRW-BTC', 'KRW', 'crypto', 'upbit', 'KRW-BTC', true],
      ['UPBIT:KRW-ETH', 'KRW', 'crypto', 'upbit', 'KRW-ETH', true],
    ]);
  });
});
