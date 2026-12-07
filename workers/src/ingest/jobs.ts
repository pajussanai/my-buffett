// 수집 작업과 예약 시각. 예약 시각은 KST 로 정하고 Cloudflare Cron(UTC)으로 바꿔 적는다.
// 요일은 숫자 대신 이름(MON-FRI)으로 쓴다 — Cron 구현마다 1 이 일요일인지 월요일인지 달라 생기는 혼동을 피한다.
// wrangler.ingest.jsonc 의 triggers.crons 는 이 표와 같아야 한다(시험이 확인).

export type JobName = 'fx' | 'crypto' | 'kr' | 'us';

export interface JobDef {
  cron: string; // UTC
  kst: string; // 사람이 읽는 KST 일정
  /** 신선도 기준(일): 공급자가 이보다 오래된 날짜만 주면 실행 결과에 stale 경고 */
  staleDays: number;
  /** 평소 조회 범위(일) — 휴일·지연 보충. 처음 연결된 종목은 백필 범위 */
  windowDays: number;
  backfillDays: number;
}

export const JOBS: Record<JobName, JobDef> = {
  // KST 매일 07:30 = UTC 전날 22:30
  fx: { cron: '30 22 * * *', kst: '매일 07:30', staleDays: 7, windowDays: 7, backfillDays: 365 },
  // KST 매일 09:10 = UTC 같은 날 00:10 (Upbit 일봉은 KST 09:00 에 끝난다)
  crypto: { cron: '10 0 * * *', kst: '매일 09:10', staleDays: 2, windowDays: 3, backfillDays: 200 },
  // KST 화~토 14:00 = UTC 같은 날 05:00 (공공데이터포털은 다음 영업일 13시 이후 제공)
  kr: { cron: '0 5 * * TUE-SAT', kst: '화~토 14:00', staleDays: 7, windowDays: 10, backfillDays: 365 },
  // KST 화~토 08:00 = UTC 전날(월~금) 23:00 (미국 장 마감 16:00 ET 이후)
  us: { cron: '0 23 * * MON-FRI', kst: '화~토 08:00', staleDays: 7, windowDays: 10, backfillDays: 365 },
};

export function jobForCron(cron: string): JobName | null {
  const hit = (Object.keys(JOBS) as JobName[]).find((j) => JOBS[j].cron === cron);
  return hit ?? null;
}

export const isJobName = (v: unknown): v is JobName => typeof v === 'string' && v in JOBS;

const DOW = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'];
/** 이 프로젝트에서 쓰는 형식(분·시 숫자, 일·월 '*', 요일 '*' 또는 이름 범위)만 해석한다. 시험·문서 확인용 */
export function cronMatches(cron: string, at: Date): boolean {
  const [min, hour, dom, mon, dow] = cron.trim().split(/\s+/);
  if (dom !== '*' || mon !== '*') throw new Error(`지원하지 않는 형식: ${cron}`);
  if (Number(min) !== at.getUTCMinutes() || Number(hour) !== at.getUTCHours()) return false;
  if (dow === '*') return true;
  const m = /^([A-Z]{3})-([A-Z]{3})$/.exec(dow ?? '');
  if (!m) throw new Error(`지원하지 않는 요일 형식: ${dow}`);
  const [a, b] = [DOW.indexOf(m[1]!), DOW.indexOf(m[2]!)];
  const d = at.getUTCDay();
  return a <= b ? d >= a && d <= b : d >= a || d <= b;
}
