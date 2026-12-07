// 운영 API 설정(wrangler.prod.jsonc): 개발 설정과 분리, 비밀값·전체 허용 CORS·수집 설정 없음
import devConfig from '../wrangler.jsonc?raw';
import prodConfig from '../wrangler.prod.jsonc?raw';
import { describe, expect, it } from 'vitest';
import { parseOrigins } from '../src/app';

/** jsonc → 객체(줄 주석 제거. 값 안의 // 는 "https://" 처럼 따옴표 안에만 있으므로 줄 앞쪽 주석만 지운다) */
function parseJsonc(text: string): Record<string, unknown> {
  const stripped = text
    .split(/\r?\n/)
    .map((l) => l.replace(/^\s*\/\/.*$/, ''))
    .join('\n');
  return JSON.parse(stripped) as Record<string, unknown>;
}

describe('wrangler.prod.jsonc', () => {
  const prod = parseJsonc(prodConfig);
  const dev = parseJsonc(devConfig);
  const vars = prod.vars as Record<string, string>;

  it('운영 Firebase 프로젝트·API 진입점, 개발 설정은 개발 프로젝트 그대로', () => {
    expect(prod.name).toBe('my-buffett-api');
    expect(prod.main).toBe('src/index.ts');
    expect(vars.FIREBASE_PROJECT_ID).toBe('my-buffett-prod');
    expect((dev.vars as Record<string, string>).FIREBASE_PROJECT_ID).toBe('my-buffett-dev');
    expect(prod.preview_urls).toBe(false);
    expect(prod.compatibility_date).toBe(dev.compatibility_date);
  });

  it('공개 변수는 FIREBASE_PROJECT_ID·ALLOWED_ORIGINS 뿐(비밀값은 secret 으로만)', () => {
    expect(Object.keys(vars).sort()).toEqual(['ALLOWED_ORIGINS', 'FIREBASE_PROJECT_ID']);
    expect(prodConfig).not.toMatch(/postgres(ql)?:\/\/[^\s"<]+@/i);
    expect(prodConfig).not.toMatch(/npg_[A-Za-z0-9]{8,}|PRIVATE KEY/);
    expect(prodConfig).not.toMatch(/"(DATABASE_URL\w*|ALLOWED_UIDS|ADMIN_TOKEN)"\s*:/);
  });

  it('CORS: "*" 없음, 넣어 둔 출처는 모두 정확한 https 출처', () => {
    const origins = vars.ALLOWED_ORIGINS;
    expect(typeof origins).toBe('string');
    expect(origins).not.toContain('*');
    const raw = (origins ?? '').split(',').map((s) => s.trim()).filter(Boolean);
    expect(parseOrigins(origins).size).toBe(raw.length); // 형식 오류로 버려지는 값 없음
    for (const o of raw) expect(o).toMatch(/^https:\/\/[a-z0-9.-]+$/);
  });

  it('수집 Cron·수집 비밀값·관리 경로 없음', () => {
    expect(prodConfig).not.toMatch(/triggers|crons|INGEST|TIINGO|DATAGOKR|KOREAEXIM/);
  });
});
