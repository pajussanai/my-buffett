// 공급자 호출 재시도: 네트워크 오류·429·5xx 만 지수 백오프(+지터)로 다시 시도한다. 그 밖의 4xx 는 즉시 실패.
// Retry-After(초)가 있으면 따른다. 시험을 위해 sleep·random 을 주입할 수 있다.

export interface RetryOptions {
  attempts?: number; // 총 시도 횟수(기본 4)
  baseMs?: number; // 첫 대기(기본 1,000ms) → 2배씩
  maxMs?: number; // 대기 상한(기본 30,000ms)
  sleep?: (ms: number) => Promise<void>;
  random?: () => number;
}

export type FetchOutcome =
  | { ok: true; status: number; text: string; headers: Headers }
  | { ok: false; kind: 'network' | 'rate_limited' | 'server' | 'client'; status?: number; attempts: number; text?: string };

export async function fetchWithRetry(doFetch: () => Promise<Response>, opts: RetryOptions = {}): Promise<FetchOutcome> {
  const attempts = opts.attempts ?? 4;
  const base = opts.baseMs ?? 1000;
  const max = opts.maxMs ?? 30_000;
  const sleep = opts.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)));
  const random = opts.random ?? Math.random;
  let last: FetchOutcome = { ok: false, kind: 'network', attempts: 0 };
  for (let i = 1; i <= attempts; i++) {
    let res: Response | null = null;
    try {
      res = await doFetch();
    } catch {
      last = { ok: false, kind: 'network', attempts: i };
    }
    if (res) {
      if (res.ok) return { ok: true, status: res.status, text: await res.text(), headers: res.headers };
      const kind = res.status === 429 ? 'rate_limited' : res.status >= 500 ? 'server' : 'client';
      last = { ok: false, kind, status: res.status, attempts: i };
      if (kind === 'client') {
        // 잘못된 요청·인증 오류·없는 종목: 다시 해도 같다. 본문 앞부분(최대 4KB)은 공급자 오류 코드 분류용으로 남긴다
        let text: string | undefined;
        try {
          text = (await res.text()).slice(0, 4096);
        } catch {}
        return { ok: false, kind, status: res.status, attempts: i, ...(text ? { text } : {}) };
      }
      const ra = Number(res.headers.get('retry-after'));
      if (i < attempts && Number.isFinite(ra) && ra > 0) {
        await sleep(Math.min(ra * 1000, max));
        continue;
      }
    }
    if (i < attempts) await sleep(Math.min(base * 2 ** (i - 1), max) * (0.5 + random() / 2));
  }
  return last;
}
