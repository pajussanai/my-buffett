// Phase 7-3.6c 수집 관리 PC 스크립트(src/admin/cli.ts): 환경 분리·운영 승인 보호·미리보기·실행(모의 DB·모의 fetch, 실제 연결 없음)
import { describe, expect, it } from 'vitest';
import { hostFingerprint, runCli, type CliDeps } from '../src/admin/cli';
import type { Db, Rows, Statement } from '../src/db';

const PW = 'fake-pass-not-real-123';
const DEV_URL = `postgresql://mb_ingest:${PW}@ep-dev-fake.example.invalid/neondb`;
const PROD_URL = `postgresql://mb_ingest:${PW}@ep-prod-fake.example.invalid/neondb`;
const KEY = 'FAKEKEY-not-real-999';
const NOW = new Date('2026-12-02T05:00:00Z');

interface Opened {
  url: string;
  readOnly: boolean;
  statements: Statement[];
}
function harness(env: Record<string, string | undefined>, opts: { latest?: Rows; previous?: Rows; existing?: Rows; fetchBody?: (url: string) => Response } = {}) {
  const opened: Opened[] = [];
  const lines: string[] = [];
  const fetched: string[] = [];
  const instruments = [
    { id: 'KRX:005930', currency: 'KRW', kind: 'stock', source_id: 'datagokr', source_symbol: '005930' },
    { id: 'KRX:069500', currency: 'KRW', kind: 'etf', source_id: 'datagokr', source_symbol: '069500' },
  ];
  const makeDb = (url: string, o: { readOnly: boolean }): Db => {
    const rec: Opened = { url, readOnly: o.readOnly, statements: [] };
    opened.push(rec);
    return {
      async transaction(st: Statement[]) {
        rec.statements.push(...st);
        // READ ONLY 트랜잭션에서 쓰기 시도 → DB 가 거부(25006)
        if (o.readOnly && st.some((s) => /^(insert|update|delete)/i.test(s.text))) throw Object.assign(new Error('read only'), { code: '25006' });
        return st.map((s) => {
          if (s.text.startsWith('select id, currency')) return instruments;
          if (s.text.includes('from instrument_price_daily where instrument_id = any')) return opts.previous ?? [];
          if (s.text.startsWith('select i.id')) return opts.latest ?? [];
          if (s.text.includes('from instrument where id = $1')) return opts.existing ?? [];
          if (s.text.startsWith('insert into instrument (')) return [{ id: s.params[0] }];
          if (s.text.startsWith('insert into ingest_log')) return [{ id: 1 }];
          return [];
        });
      },
    };
  };
  const deps = (argv: string[]): CliDeps => ({
    argv,
    env,
    makeDb,
    fetch: async (url) => {
      fetched.push(url);
      return opts.fetchBody ? opts.fetchBody(url) : new Response('{}');
    },
    now: () => NOW,
    out: (l) => lines.push(l),
    sleep: async () => undefined,
  });
  return { opened, lines, fetched, run: (...argv: string[]) => runCli(deps(argv)), text: () => lines.join('\n') };
}
const noSecrets = (text: string) => {
  for (const s of [PW, KEY, 'ep-dev-fake', 'ep-prod-fake', 'postgresql://', 'serviceKey']) expect(text, s).not.toContain(s);
};
const krBody = (code: string, basDt: string) => new Response(JSON.stringify({ response: { header: { resultCode: '00' }, body: { totalCount: 1, items: { item: [{ basDt, srtnCd: code, clpr: '76000' }] } } } }));

describe('PC 관리 스크립트: 환경 분리·운영 승인 보호(연결 전에 거부)', () => {
  it('--env 없음·운영 승인 없음·변수 없음·형식 오류는 DB 를 열지 않고 중단(종료 코드 2)', async () => {
    const cases: [Record<string, string>, string[], RegExp][] = [
      [{ DATABASE_URL_INGEST_DEV: DEV_URL }, ['status'], /--env dev 또는 --env prod/],
      [{ DATABASE_URL_INGEST_PROD: PROD_URL }, ['status', '--env', 'prod'], /PRODUCTION\(운영\) DB 접속에는 --approve-prod/],
      [{ DATABASE_URL_INGEST_PROD: PROD_URL }, ['backfill', '--env', 'prod', '--job', 'kr', '--execute'], /--approve-prod/],
      [{}, ['status', '--env', 'dev'], /DATABASE_URL_INGEST_DEV 환경변수가 없습니다/],
      [{ DATABASE_URL_INGEST_DEV: 'not a url' }, ['status', '--env', 'dev'], /형식이 올바르지 않습니다/],
    ];
    for (const [env, argv, want] of cases) {
      const h = harness(env);
      expect(await h.run(...argv), argv.join(' ')).toBe(2);
      expect(h.text()).toMatch(want);
      expect(h.opened).toHaveLength(0);
    }
  });

  it('소유자 등 mb_ingest 가 아닌 계정, DEV·PROD 호스트가 같은 값은 거부', async () => {
    const owner = harness({ DATABASE_URL_INGEST_DEV: `postgresql://neondb_owner:${PW}@ep-dev-fake.example.invalid/neondb` });
    expect(await owner.run('status', '--env', 'dev')).toBe(2);
    expect(owner.text()).toMatch(/mb_ingest 여야 합니다/);
    const same = harness({ DATABASE_URL_INGEST_DEV: DEV_URL, DATABASE_URL_INGEST_PROD: DEV_URL.replace(PW, 'other-pass-xx') });
    expect(await same.run('status', '--env', 'prod', '--approve-prod')).toBe(2);
    expect(same.text()).toMatch(/호스트가 같습니다/);
    expect([...owner.opened, ...same.opened]).toHaveLength(0);
    noSecrets(owner.text() + same.text());
  });

  it('인자에 주소·키처럼 보이는 값, 모르는 옵션, 읽기 명령의 --execute 는 거부(값은 출력하지 않음)', async () => {
    const h = harness({ DATABASE_URL_INGEST_DEV: DEV_URL });
    expect(await h.run('status', '--env', 'dev', '--name', DEV_URL)).toBe(2);
    expect(await h.run('status', '--env', 'dev', '--key', KEY)).toBe(2);
    expect(await h.run('status', '--env', 'dev', '--execute')).toBe(2);
    expect(h.text()).toMatch(/연결정보·키는 인자로 받지 않습니다/);
    expect(h.text()).toMatch(/알 수 없는 옵션: --key/);
    expect(h.opened).toHaveLength(0);
    noSecrets(h.text());
  });

  it('DEV 는 DEV 주소만, PROD(+승인)는 PROD 주소만 연다. 운영은 화면에 분명히 표시', async () => {
    const env = { DATABASE_URL_INGEST_DEV: DEV_URL, DATABASE_URL_INGEST_PROD: PROD_URL };
    const dev = harness(env);
    expect(await dev.run('runs', '--env', 'dev')).toBe(0);
    expect(dev.opened.map((o) => [o.url === DEV_URL, o.readOnly])).toEqual([[true, true]]);
    expect(dev.text()).toMatch(/^환경: DEV\(개발\)/);
    const prod = harness(env);
    expect(await prod.run('runs', '--env', 'prod', '--approve-prod')).toBe(0);
    expect(prod.opened.map((o) => o.url === PROD_URL)).toEqual([true]);
    expect(prod.text()).toMatch(/^환경: \*\*\* PRODUCTION\(운영\) \*\*\*/);
    expect(prod.text()).toContain(`호스트 지문 ${hostFingerprint('ep-prod-fake.example.invalid')}`);
    noSecrets(dev.text() + prod.text());
  });
});

describe('PC 관리 스크립트: 미리보기·실행', () => {
  const env = { DATABASE_URL_INGEST_DEV: DEV_URL, DATAGOKR_KEY: KEY };

  it('backfill 미리보기: 읽기 전용 연결만, 공급자 호출·쓰기 없음, 대상·예상 호출 수 표시', async () => {
    const h = harness(env, { previous: [{ key: 'KRX:005930', date: '2026-11-27', value: '75000' }] });
    expect(await h.run('backfill', '--env', 'dev', '--job', 'kr')).toBe(0);
    expect(h.opened.every((o) => o.readOnly)).toBe(true);
    expect(h.opened.flatMap((o) => o.statements).some((s) => /^(insert|update)/.test(s.text))).toBe(false);
    expect(h.fetched).toEqual([]);
    const t = h.text();
    expect(t).toContain('작업: backfill — 미리보기');
    expect(t).toContain('작업 kr · 모드 backfill · 대상 2개 · 호출 대상 2개');
    expect(t).toContain('예상 외부 API 호출: 정상 2회, 재시도 포함 최대 8회');
    expect(t).toMatch(/KRX:005930\s+저장값 있음\(최근 2026-11-27\) → 최근 10일/);
    expect(t).toMatch(/KRX:069500\s+저장값 없음 → 365일 백필/);
    expect(t).toContain('DATAGOKR_KEY: 있음(값은 출력하지 않음)');
    noSecrets(t);
  });

  it('backfill 실행(--execute): 지정 종목만 1년 범위로 호출·저장, 결과·실제 호출 수 출력', async () => {
    const h = harness(env, { fetchBody: (url) => krBody('069500', '20261201') });
    expect(await h.run('backfill', '--env', 'dev', '--job', 'kr', '--id', 'KRX:069500', '--execute')).toBe(0);
    expect(h.fetched).toHaveLength(1);
    expect(new URL(h.fetched[0]!).searchParams.get('beginBasDt')).toBe('20251202');
    const w = h.opened.find((o) => !o.readOnly)!;
    expect(JSON.parse(w.statements.find((s) => s.text.startsWith('insert into instrument_price_daily'))!.params[0] as string).map((x: any) => x.instrument_id)).toEqual(['KRX:069500']);
    expect(h.text()).toContain('결과: ok · 처리 1/1개 · 저장 후보 1행 · 실제 외부 API 호출 1회');
    noSecrets(h.text());
  });

  it('collect: --id 필수, 저장값 없는 종목은 needs_backfill 로 제외(호출 없음), 실패 종목과 사유 출력', async () => {
    const h = harness(env, { previous: [{ key: 'KRX:005930', date: '2026-11-27', value: '75000' }], fetchBody: () => new Response('busy', { status: 503 }) });
    expect(await h.run('collect', '--env', 'dev', '--job', 'kr')).toBe(2);
    expect(await h.run('collect', '--env', 'dev', '--job', 'kr', '--id', 'KRX:005930,KRX:069500', '--execute')).toBe(1);
    expect(h.fetched.every((u) => u.includes('005930'))).toBe(true);
    expect(h.fetched).toHaveLength(4); // 서버 오류 → 4회 시도
    const t = h.text();
    expect(t).toContain('제외: KRX:069500 — needs_backfill');
    expect(t).toContain('실패·보류: KRX:005930 — server');
    expect(t).toContain('결과: failed');
    noSecrets(t);
  });

  it('키가 없으면 미리보기는 "없음" 표시, --execute 는 호출 없이 중단 / 활성 대상이 아닌 id 는 거부', async () => {
    const h = harness({ DATABASE_URL_INGEST_DEV: DEV_URL });
    expect(await h.run('backfill', '--env', 'dev', '--job', 'kr')).toBe(0);
    expect(h.text()).toContain('DATAGOKR_KEY: 없음');
    expect(await h.run('backfill', '--env', 'dev', '--job', 'kr', '--execute')).toBe(2);
    expect(await h.run('backfill', '--env', 'dev', '--job', 'kr', '--id', 'KRX:000000')).toBe(2);
    expect(h.text()).toMatch(/활성 대상이 아닙니다: KRX:000000/);
    expect(h.fetched).toEqual([]);
    expect(h.opened.some((o) => !o.readOnly)).toBe(false);
  });

  it('register: 미리보기는 검증·중복 확인만, --execute 에서만 등록, 이미 있으면 변경 없음, 잘못된 입력 거부', async () => {
    const args = ['register', '--env', 'dev', '--exchange', 'KRX', '--symbol', '000660', '--name', 'SK하이닉스', '--kind', 'stock', '--source', 'datagokr'];
    const h = harness(env);
    expect(await h.run(...args)).toBe(0);
    expect(h.text()).toContain('KRX:000660 · SK하이닉스 · stock · KRW · 출처 datagokr:000660');
    expect(h.text()).toContain('결과: 미리보기 — 등록하지 않았습니다');
    expect(h.opened.some((o) => !o.readOnly)).toBe(false);
    expect(await h.run(...args, '--execute')).toBe(0);
    expect(h.opened.filter((o) => !o.readOnly).flatMap((o) => o.statements).map((s) => s.text.slice(0, 24))).toEqual(['insert into instrument (']);
    expect(h.text()).toContain('결과: 등록됨 KRX:000660. 다음: backfill --job kr --id KRX:000660');
    const ex = harness(env, { existing: [{ id: 'KRX:000660' }] });
    expect(await ex.run(...args, '--execute')).toBe(0);
    expect(ex.text()).toContain('이미 등록됨');
    expect(ex.opened.some((o) => !o.readOnly)).toBe(false);
    const bad = harness(env);
    expect(await bad.run('register', '--env', 'dev', '--exchange', 'KRX', '--symbol', '005930', '--name', 'x', '--kind', 'stock', '--source', 'tiingo')).toBe(2);
    expect(bad.text()).toMatch(/입력 검증 실패/);
  });

  it('status: 읽기 전용, 종목별 기준일·백필 필요·오래됨 판정(작업별 신선도 기준), 외부 호출 0', async () => {
    const h = harness(env, {
      latest: [
        { id: 'KRX:005930', kind: 'stock', currency: 'KRW', source_id: 'datagokr', is_active: true, latest: '2026-12-01', rows: 244 },
        { id: 'KRX:069500', kind: 'etf', currency: 'KRW', source_id: 'datagokr', is_active: true, latest: null, rows: 0 },
        { id: 'UPBIT:KRW-BTC', kind: 'crypto', currency: 'KRW', source_id: 'upbit', is_active: true, latest: '2026-11-28', rows: 200 },
      ],
    });
    expect(await h.run('status', '--env', 'dev')).toBe(0);
    expect(h.opened.map((o) => o.readOnly)).toEqual([true]);
    const t = h.text();
    expect(t).toMatch(/KRX:005930\s+kr\s+2026-12-01 행  244 · 정상/);
    expect(t).toMatch(/KRX:069500\s+kr\s+없음.*백필 필요\(needs_backfill\)/);
    expect(t).toMatch(/UPBIT:KRW-BTC\s+crypto 2026-11-28.*오래됨\(2일 초과\)/);
    expect(t).toContain('요약: 백필 필요 1 · 오래됨 1');
    expect(h.fetched).toEqual([]);
    noSecrets(t);
  });
});
