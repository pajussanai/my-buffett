// Phase 7-3.5 A: 국내 종목 두 개만 등록(mb_ingest). 공급자 호출 없음. 이미 있으면 새 행을 만들지 않고 기존 행을 확인한다.
// 실행 조건: 승인된 임시 mb_ingest LOGIN 동안 .dev.vars 의 DATABASE_URL_INGEST. 주소·비밀번호는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { REGISTRY_SQL, validateInstrument } from '../src/ingest/registry';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase735a-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase735a-real');

const ingestUrl = env.INGEST_DB_URL;
const ownerUrl = env.NEON_TEST_URL;
const SPECS = [
  { exchange: 'KRX', symbol: '005930', name: '삼성전자', kind: 'stock', source_id: 'datagokr' },
  { exchange: 'KRX', symbol: '069500', name: 'KODEX 200', kind: 'etf', source_id: 'datagokr' },
];
const WANT = [
  { id: 'KRX:005930', kind: 'stock', currency: 'KRW', source_id: 'datagokr', source_symbol: '005930', is_active: true },
  { id: 'KRX:069500', kind: 'etf', currency: 'KRW', source_id: 'datagokr', source_symbol: '069500', is_active: true },
];

async function owner(text: string, params: unknown[] = []): Promise<Record<string, any>[]> {
  const sql = neon(ownerUrl);
  const [rows] = await sql.transaction([sql.query(text, params)], { readOnly: true });
  return rows as Record<string, any>[];
}

describe.skipIf(!ON || !ingestUrl || !ownerUrl)('7-3.5 A: 국내 종목 등록', () => {
  it('등록 전 점검: 규칙 검증 결과(공식 id·공급자 기호·KRW), 기존 종목과 id·기호 충돌 없음', async () => {
    const v = SPECS.map((s) => validateInstrument(s));
    expect(v.map((x) => ({ id: x.id, kind: x.kind, currency: x.currency, source_id: x.source_id, source_symbol: x.source_symbol, is_active: true }))).toEqual(WANT);
    const all = await owner('select id, source_id, source_symbol, alt_symbols from instrument order by id');
    const clash = all.filter((r) => !WANT.some((w) => w.id === r.id) && WANT.some((w) => (r.source_id === w.source_id && r.source_symbol === w.source_symbol) || r.alt_symbols?.[w.source_id] === w.source_symbol));
    const sameId = all.filter((r) => WANT.some((w) => w.id === r.id)).map((r) => r.id);
    console.log(JSON.stringify({ before: all.map((r) => r.id), alreadyRegistered: sameId, clash: clash.map((r) => r.id) }));
    expect(clash).toEqual([]);
  });

  it('등록(mb_ingest): 없을 때만 넣고, 있으면 기존 행 그대로', async () => {
    const sql = neon(ingestUrl);
    const out: string[] = [];
    for (const s of SPECS) {
      const v = validateInstrument(s);
      const [cur] = await sql.transaction([sql.query(REGISTRY_SQL.get, [v.id])]);
      if ((cur as any[]).length > 0) {
        out.push(`${v.id}:기존`);
        continue;
      }
      const [rows] = await sql.transaction([sql.query(REGISTRY_SQL.insert, [v.id, v.name, v.kind, v.currency, v.source_id, v.source_symbol, JSON.stringify(v.alt_symbols)])]);
      expect((rows as any[]).length, v.id).toBe(1);
      out.push(`${v.id}:등록`);
    }
    const rows = await owner("select id, name, kind, currency::text currency, source_id, source_symbol, alt_symbols, is_active from instrument where id like 'KRX:%' order by id");
    console.log(JSON.stringify({ result: out, krx: rows }));
    expect(rows.map(({ id, kind, currency, source_id, source_symbol, is_active }) => ({ id, kind, currency, source_id, source_symbol, is_active }))).toEqual(WANT);
    expect((await owner('select count(*)::int n from instrument'))[0]!.n).toBe(6);
  });
});
