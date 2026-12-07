// Phase 7-3.6c 수집 Worker 일별 모드: 백필 금지(needs_backfill), 실행당 대상 10, 배치 순환(공정성), 외부 요청 예산(모의 DB·모의 응답)
import { describe, expect, it } from 'vitest';
import type { Db, Rows, Statement } from '../src/db';
import { DAILY_MAX_TARGETS, DB_CALLS_PER_RUN, pickBatch, runJob, type RunDeps, type RunMode, WORKER_SUBREQUEST_LIMIT } from '../src/ingest/run';
import { JOBS } from '../src/ingest/jobs';
import { type IngestDeps, scheduledRun } from '../src/ingest/worker';

type Inst = { id: string; currency: string; kind: string; source_id: string; source_symbol: string };
const krInst = (code: string, kind = 'stock'): Inst => ({ id: `KRX:${code}`, currency: 'KRW', kind, source_id: 'datagokr', source_symbol: code });
const codes = (n: number) => Array.from({ length: n }, (_, i) => String(100000 + i * 10).padStart(6, '0'));

/** 상태가 있는 모의 DB: 종목별 저장 날짜·값을 기억하고, 저장 문장이 오면 갱신한다 */
class StateDb implements Db {
  calls = 0;
  statements: Statement[] = [];
  latest = new Map<string, { date: string; value: string }>();
  fx = new Map<string, { date: string; value: string }>();
  constructor(public instruments: Inst[]) {}
  async transaction(statements: Statement[]): Promise<Rows[]> {
    this.calls++;
    this.statements.push(...statements);
    return statements.map((s) => {
      if (s.text.startsWith('insert into ingest_log')) return [{ id: this.calls }];
      if (s.text.startsWith('select id, currency')) return this.instruments;
      if (s.text.includes('from instrument_price_daily where instrument_id = any')) {
        const [keys, today] = s.params as [string[], string];
        return keys.filter((k) => this.latest.get(k) && this.latest.get(k)!.date < today).map((k) => ({ key: k, ...this.latest.get(k)! }));
      }
      if (s.text.includes('from fx_daily')) {
        const [keys, today] = s.params as [string[], string];
        return keys.filter((k) => this.fx.get(k) && this.fx.get(k)!.date < today).map((k) => ({ key: k, ...this.fx.get(k)! }));
      }
      if (s.text.startsWith('insert into instrument_price_daily')) {
        for (const r of JSON.parse(s.params[0] as string)) {
          const cur = this.latest.get(r.instrument_id);
          if (!cur || r.price_date >= cur.date) this.latest.set(r.instrument_id, { date: r.price_date, value: r.close });
        }
      }
      return [];
    });
  }
  find(fragment: string) {
    return this.statements.find((s) => s.text.includes(fragment));
  }
}

const kstNoon = (date: string) => new Date(`${date}T05:00:00Z`); // KST 14:00(국내 Cron 시각)
const prevWeekday = (date: string) => {
  let t = Date.parse(date) - 86_400_000;
  while ([0, 6].includes(new Date(t).getUTCDay())) t -= 86_400_000;
  return new Date(t).toISOString().slice(0, 10);
};
const krBody = (code: string, basDt: string | null, clpr = '50000') =>
  JSON.stringify({ response: { header: { resultCode: '00' }, body: { totalCount: basDt ? 1 : 0, items: basDt ? { item: [{ basDt: basDt.replace(/-/g, ''), srtnCd: code, clpr }] } : '' } } });
function deps(db: Db, date: string, fetchImpl: RunDeps['fetch'], extra: Partial<RunDeps> = {}): RunDeps {
  return { db, fetch: fetchImpl, now: () => kstNoon(date), keys: { datagokr: 'K1', tiingo: 'K2' }, fxCurrencies: [], sleep: async () => undefined, ...extra };
}
const codeOf = (url: string) => /likeSrtnCd=(\d+)/.exec(url)![1]!;

describe('일별 모드: 저장값 없는 종목은 백필하지 않음(needs_backfill)', () => {
  it('기본 모드는 daily. 저장값이 없는 종목은 호출하지 않고 제외·기록, 있는 종목은 10일 창으로 수집', async () => {
    const db = new StateDb([krInst('005930'), krInst('069500', 'etf')]);
    db.latest.set('KRX:005930', { date: '2026-11-27', value: '75000' });
    const urls: string[] = [];
    const r = await runJob('kr', deps(db, '2026-12-02', async (url) => (urls.push(url), new Response(krBody(codeOf(url), '2026-12-01', '75800')))));
    expect(r.mode).toBe('daily');
    expect(urls.map(codeOf)).toEqual(['005930']);
    expect(new URL(urls[0]!).searchParams.get('beginBasDt')).toBe('20261122'); // 10일 창(백필 365일 아님)
    expect(r.excluded).toEqual([{ key: 'KRX:069500', reason: 'needs_backfill' }]);
    expect([r.status, r.eligible, r.targets, r.selected, r.deferred, r.apiCalls]).toEqual(['ok', 2, 1, ['KRX:005930'], 0, 1]);
    const fin = db.find('update ingest_log set status = $2')!;
    expect(String(fin.params[3])).toBe('needs_backfill: KRX:069500');
  });

  it('collect(PC 수동 수집)도 백필하지 않음, backfill(PC)만 저장값 없는 종목을 1년 범위로 호출', async () => {
    for (const [mode, want] of [['collect', []], ['backfill', ['069500']]] as [RunMode, string[]][]) {
      const db = new StateDb([krInst('069500', 'etf')]);
      const urls: string[] = [];
      const r = await runJob('kr', deps(db, '2026-12-02', async (url) => (urls.push(url), new Response(krBody(codeOf(url), '2026-12-01'))), { mode }));
      expect(urls.map(codeOf), mode).toEqual(want);
      if (mode === 'backfill') expect(new URL(urls[0]!).searchParams.get('beginBasDt')).toBe('20251202');
      else expect(r.excluded).toEqual([{ key: 'KRX:069500', reason: 'needs_backfill' }]);
    }
  });

  it('환율·코인도 같은 규칙: 저장값 없는 통화·코인은 일별에서 제외', async () => {
    const db = new StateDb([{ id: 'UPBIT:KRW-BTC', currency: 'KRW', kind: 'crypto', source_id: 'upbit', source_symbol: 'KRW-BTC' }]);
    db.fx.set('USD', { date: '2026-11-28', value: '1390' });
    let n = 0;
    const fx = await runJob('fx', { ...deps(db, '2026-12-02', async () => (n++, new Response('{}'))), fxCurrencies: ['USD', 'JPY'] });
    expect(fx.excluded).toEqual([{ key: 'JPY', reason: 'needs_backfill' }]);
    expect(fx.selected).toEqual(['USD']);
    const c = await runJob('crypto', deps(db, '2026-12-02', async () => (n++, new Response('[]'))));
    expect([c.excluded, c.targets]).toEqual([[{ key: 'UPBIT:KRW-BTC', reason: 'needs_backfill' }], 0]);
    expect(n).toBe(1); // USD 1회만
  });

  it('Cron(scheduledRun)은 항상 일별: 로그에 needsBackfill, 백필 호출 없음, 키·주소 없음', async () => {
    const db = new StateDb([krInst('069500', 'etf')]);
    const logs: Record<string, unknown>[] = [];
    let n = 0;
    const d: IngestDeps = { db, log: (o) => logs.push(o), run: { fetch: async () => (n++, new Response('{}')), now: () => kstNoon('2026-12-02'), keys: { datagokr: 'K1' }, fxCurrencies: [] } };
    await scheduledRun(JOBS.kr.cron, d);
    expect(n).toBe(0);
    expect(logs[0]).toMatchObject({ job: 'kr', status: 'ok', eligible: 1, targets: 0, apiCalls: 0, needsBackfill: ['KRX:069500'] });
    expect(JSON.stringify(logs)).not.toMatch(/K1|serviceKey/);
  });
});

describe('실행당 대상 10과 배치 순환', () => {
  it('25종목(모두 저장값 있음) → 10종목만 호출, 나머지 15는 batch_limit 로 기록', async () => {
    const ins = codes(25).map((c) => krInst(c));
    const db = new StateDb(ins);
    for (const i of ins) db.latest.set(i.id, { date: '2026-11-27', value: '50000' });
    const urls: string[] = [];
    const r = await runJob('kr', deps(db, '2026-12-02', async (url) => (urls.push(url), new Response(krBody(codeOf(url), '2026-12-01')))));
    expect(DAILY_MAX_TARGETS).toBe(10);
    expect([r.eligible, r.targets, r.deferred, urls.length, r.apiCalls]).toEqual([25, 10, 15, 10, 10]);
    expect(r.excluded.filter((x) => x.reason === 'batch_limit')).toHaveLength(15);
    expect(new Set([...r.selected, ...r.excluded.map((x) => x.key)]).size).toBe(25);
    expect(String(db.find('update ingest_log set status = $2')!.params[3])).toMatch(/^batch_limit: .+ 외 5$/);
  });

  // 연속한 국내 Cron 날짜(화~토)로 여러 번 실행하며 실제 저장 상태를 이어 간다
  async function simulate(n: number, runs: number, provider: (code: string, date: string, run: number) => Response | 'fail') {
    const ins = codes(n).map((c) => krInst(c));
    const db = new StateDb(ins);
    for (const i of ins) db.latest.set(i.id, { date: '2026-11-20', value: '50000' });
    const dates: string[] = [];
    for (let t = Date.parse('2026-12-01'); dates.length < runs; t += 86_400_000) if (![0, 1].includes(new Date(t).getUTCDay())) dates.push(new Date(t).toISOString().slice(0, 10)); // 화~토
    const picked: string[][] = [];
    for (const [run, date] of dates.entries()) {
      const r = await runJob('kr', deps(db, date, async (url) => {
        const out = provider(codeOf(url), date, run);
        return out === 'fail' ? new Response('busy', { status: 503 }) : out;
      }));
      expect(r.targets).toBeLessThanOrEqual(DAILY_MAX_TARGETS);
      picked.push(r.selected);
    }
    return { ins, picked };
  }
  const covered = (picked: string[][]) => new Set(picked.flat());

  it('정상: 25종목이 3번 실행 안에 모두 처리되고, 6번 실행에서 모든 종목이 2번 이상 처리', async () => {
    const { ins, picked } = await simulate(25, 6, (code, date) => new Response(krBody(code, prevWeekday(date))));
    expect(covered(picked.slice(0, 3)).size).toBe(25);
    const count = new Map<string, number>();
    for (const k of picked.flat()) count.set(k, (count.get(k) ?? 0) + 1);
    expect(ins.every((i) => (count.get(i.id) ?? 0) >= 2)).toBe(true);
    // 방금 처리한 종목이 바로 다음 실행에서 다시 앞서지 않는다(첫 두 실행은 겹치지 않음)
    expect(picked[0]!.filter((k) => picked[1]!.includes(k))).toEqual([]);
  });

  it('휴장(새 값 없음)이 이어져도 같은 10종목만 뽑히지 않고 3번 안에 모두 처리', async () => {
    const { picked } = await simulate(25, 3, (code) => new Response(krBody(code, null)));
    expect(covered(picked).size).toBe(25);
  });

  it('계속 실패하는 종목은 가장 오래된 채로 남아 계속 다시 시도되고, 나머지 24종목도 3번 안에 모두 처리', async () => {
    const bad = `KRX:${codes(25)[7]!}`;
    const { picked } = await simulate(25, 6, (code, date) => (`KRX:${code}` === bad ? 'fail' : new Response(krBody(code, prevWeekday(date)))));
    expect(covered(picked.slice(0, 3)).size).toBe(25);
    // 모두 한 번씩 돈 뒤(3번째 실행부터)에는 실패 종목이 매번 포함된다(새 날짜를 받지 못해 가장 오래됨)
    expect(picked.slice(2).every((p) => p.includes(bad))).toBe(true);
    expect(picked.filter((p) => p.includes(bad)).length).toBeGreaterThanOrEqual(4);
  });

  it('pickBatch: 상한 이하이면 순서 그대로, 같은 입력이면 같은 결과(안정)', () => {
    const t = [{ key: 'B' }, { key: 'A' }];
    expect(pickBatch(t, () => '2026-11-27', '2026-12-02', 10)).toBe(t);
    const many = codes(12).map((c) => ({ key: c }));
    const a = pickBatch(many, () => '2026-11-27', '2026-12-02', 10).map((x) => x.key);
    expect(pickBatch([...many].reverse(), () => '2026-11-27', '2026-12-02', 10).map((x) => x.key)).toEqual(a);
  });
});

describe('외부 요청 예산(Workers Free 50)', () => {
  it('10종목 모두 계속 실패(503): 종목마다 4회 시도 = 공급자 40 + DB 5 ≤ 50, 다른 종목 중단 없음', async () => {
    const ins = codes(10).map((c) => krInst(c));
    const db = new StateDb(ins);
    for (const i of ins) db.latest.set(i.id, { date: '2026-11-27', value: '50000' });
    const per = new Map<string, number>();
    const r = await runJob('kr', deps(db, '2026-12-02', async (url) => (per.set(codeOf(url), (per.get(codeOf(url)) ?? 0) + 1), new Response('busy', { status: 503 }))));
    expect(r.apiCalls).toBe(40);
    expect([...per.values()].every((n) => n === 4)).toBe(true);
    expect(r.apiCalls + db.calls).toBeLessThanOrEqual(WORKER_SUBREQUEST_LIMIT);
    expect(db.calls).toBeLessThanOrEqual(DB_CALLS_PER_RUN);
    expect(r.status).toBe('failed');
  });

  it('예산이 모자라면 남은 종목마다 최소 1회를 남기고 재시도를 줄임, 그래도 안 되면 budget 로 미룸', async () => {
    const ins = codes(10).map((c) => krInst(c));
    const mk = () => {
      const db = new StateDb(ins);
      for (const i of ins) db.latest.set(i.id, { date: '2026-11-27', value: '50000' });
      return db;
    };
    const fail: RunDeps['fetch'] = async () => new Response('busy', { status: 503 });
    // 상한 20 → 공급자 15: 4 + 3 + 1×8 = 15, 모든 종목이 1회 이상
    const r1 = await runJob('kr', deps(mk(), '2026-12-02', fail, { subrequestLimit: 20 }));
    expect([r1.apiCalls, r1.targets, r1.excluded.length]).toEqual([15, 10, 0]);
    // 상한 10 → 공급자 5: 5종목만 1회씩, 5종목은 budget
    const r2 = await runJob('kr', deps(mk(), '2026-12-02', fail, { subrequestLimit: 10 }));
    expect([r2.apiCalls, r2.targets, r2.deferred]).toEqual([5, 5, 5]);
    expect(r2.excluded.every((x) => x.reason === 'budget')).toBe(true);
  });

  it('환율 대체 공급자(수출입은행)까지 실패해도 공급자 + DB ≤ 50, 모든 통화가 1회 이상 시도', async () => {
    const cur = ['AUD', 'CAD', 'CHF', 'CNY', 'EUR', 'GBP', 'HKD', 'JPY', 'SGD', 'USD'];
    const db = new StateDb([]);
    for (const c of cur) db.fx.set(c, { date: '2026-11-27', value: '1000' });
    const seen = new Set<string>();
    const r = await runJob('fx', { ...deps(db, '2026-12-02', async (url) => {
      const b = /base=([A-Z]{3})/.exec(url)?.[1];
      if (b) seen.add(b);
      return new Response('busy', { status: 503 });
    }), fxCurrencies: cur, keys: { koreaexim: 'K3' } });
    expect(seen.size).toBe(10);
    expect(r.apiCalls + db.calls).toBeLessThanOrEqual(WORKER_SUBREQUEST_LIMIT);
    expect(r.excluded).toEqual([]);
  });
});
