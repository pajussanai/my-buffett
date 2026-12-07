import { ApiError } from './errors';

/** 요청 본문(JSON 객체). 알 수 없는 키(user_id 포함)는 읽지 않는다. */
export type Body = Record<string, unknown>;

export const invalid = (field: string): ApiError => new ApiError('invalid_input', field, field);

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE = /^(\d{4})-(\d{2})-(\d{2})$/;

export function isUuid(v: unknown): v is string {
  return typeof v === 'string' && UUID.test(v);
}

/** 문자열. 빈 문자열·공백은 null 로 본다. */
export function text(b: Body, key: string, opts: { required?: boolean; max: number }): string | null {
  const v = b[key];
  if (v === undefined || v === null || (typeof v === 'string' && v.trim() === '')) {
    if (opts.required) throw invalid(key);
    return null;
  }
  if (typeof v !== 'string') throw invalid(key);
  const s = v.trim();
  if (s.length > opts.max || /[\u0000-\u0008\u000b\u000c\u000e-\u001f]/.test(s)) throw invalid(key);
  return s;
}

/**
 * 십진수(금액·수량·단가). 부동소수 오차를 피하려고 문자열로 받는다(숫자도 허용하되 지수 표기는 거부).
 * 음수는 받지 않는다. [positive] 면 0 도 거부.
 */
export function decimal(
  b: Body,
  key: string,
  opts: { required?: boolean; positive?: boolean; maxInt?: number; maxFrac?: number },
): string | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.required) throw invalid(key);
    return null;
  }
  const s = typeof v === 'number' && Number.isFinite(v) ? String(v) : typeof v === 'string' ? v.trim() : '';
  const re = new RegExp(`^\\d{1,${opts.maxInt ?? 20}}(\\.\\d{1,${opts.maxFrac ?? 18}})?$`);
  if (!re.test(s)) throw invalid(key);
  if (opts.positive && /^0+(\.0+)?$/.test(s)) throw invalid(key);
  return s;
}

export function uuid(b: Body, key: string, opts: { required?: boolean } = {}): string | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.required) throw invalid(key);
    return null;
  }
  if (!isUuid(v)) throw invalid(key);
  return v.toLowerCase();
}

/** YYYY-MM-DD, 실제 있는 날짜, 1970~2100 */
export function date(b: Body, key: string, opts: { required?: boolean } = {}): string | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.required) throw invalid(key);
    return null;
  }
  const m = typeof v === 'string' ? DATE.exec(v) : null;
  if (!m) throw invalid(key);
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const dt = new Date(Date.UTC(y, mo - 1, d));
  if (y < 1970 || y > 2100 || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) throw invalid(key);
  return v as string;
}

export function oneOf<T extends string>(b: Body, key: string, values: readonly T[], opts: { required?: boolean; fallback?: T } = {}): T | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.fallback !== undefined) return opts.fallback;
    if (opts.required) throw invalid(key);
    return null;
  }
  if (typeof v !== 'string' || !(values as readonly string[]).includes(v)) throw invalid(key);
  return v as T;
}

export function bool(b: Body, key: string, fallback: boolean): boolean {
  const v = b[key];
  if (v === undefined || v === null) return fallback;
  if (typeof v !== 'boolean') throw invalid(key);
  return v;
}

export function int(b: Body, key: string, opts: { min: number; max: number; fallback: number }): number {
  const v = b[key];
  if (v === undefined || v === null) return opts.fallback;
  if (typeof v !== 'number' || !Number.isInteger(v) || v < opts.min || v > opts.max) throw invalid(key);
  return v;
}

/** ISO 4217 형식(대문자 3자) */
export function currency(b: Body, key: string, opts: { required?: boolean } = {}): string | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.required) throw invalid(key);
    return null;
  }
  if (typeof v !== 'string' || !/^[A-Z]{3}$/.test(v)) throw invalid(key);
  return v;
}
