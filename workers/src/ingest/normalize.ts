// 수집 공통: 숫자·날짜 정규화. 잘못된 값은 0 으로 바꾸지 않고 null(거부)로 돌려준다.

/** 공급자 숫자(JSON number 또는 문자열, 쉼표 허용) → 양의 십진수 문자열(지수 표기 없음). 0·음수·NaN·지수·과대값은 null */
export function decimalText(v: unknown, maxFrac = 10): string | null {
  let s: string;
  if (typeof v === 'number') {
    if (!Number.isFinite(v) || v <= 0 || v >= 1e15) return null;
    s = v.toFixed(maxFrac);
  } else if (typeof v === 'string') {
    s = v.replace(/,/g, '').trim();
  } else {
    return null;
  }
  if (!/^\d{1,15}(\.\d+)?$/.test(s)) return null;
  const [i, f = ''] = s.split('.');
  const frac = f.slice(0, maxFrac).replace(/0+$/, '');
  const int = i!.replace(/^0+(?=\d)/, '');
  const out = frac ? `${int}.${frac}` : int;
  return /^0+(\.0+)?$/.test(out) ? null : out;
}

/** 'YYYY-MM-DD' 또는 'YYYYMMDD' → 'YYYY-MM-DD'(실제 달력 날짜만) */
export function dateText(v: unknown): string | null {
  if (typeof v !== 'string') return null;
  const m = /^(\d{4})-?(\d{2})-?(\d{2})/.exec(v.trim());
  if (!m) return null;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const dt = new Date(Date.UTC(y, mo - 1, d));
  if (y < 1990 || y > 2100 || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) return null;
  return `${m[1]}-${m[2]}-${m[3]}`;
}

/** 한국 시간 기준 날짜(YYYY-MM-DD) */
export function kstDate(now: Date): string {
  return new Date(now.getTime() + 9 * 3600_000).toISOString().slice(0, 10);
}

/** 십진수 문자열 나눗셈(소수 12자리 반올림 없이 자름) — JPY(100) 같은 단위 환산용 */
export function divideText(a: string, by: number): string | null {
  const [i, f = ''] = a.split('.');
  const scale = 12;
  const n = BigInt(i! + (f + '0'.repeat(scale)).slice(0, scale));
  const q = n / BigInt(by);
  const s = q.toString().padStart(scale + 1, '0');
  return decimalText(`${s.slice(0, -scale)}.${s.slice(-scale)}`, scale);
}
