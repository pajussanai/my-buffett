declare namespace Cloudflare {
  interface Env {
    FIREBASE_PROJECT_ID: string;
    ALLOWED_UIDS: string;
    DATABASE_URL_API: string;
    NEON_TEST_URL: string;
    MB_API_TEST_URL: string;
    P6_DB_URL: string;
    P6_UID: string;
    INGEST_DB_URL: string;
    DATAGOKR_KEY: string;
    TIINGO_KEY: string;
    /** vitest.config.ts 가 실행 계획 확인을 마친 실제 시험 이름 목록(쉼표). 기본 빈 값 */
    MB_REAL_TESTS: string;
  }
}

// vite ?raw 가져오기(설정 파일 내용을 문자열로 — 시험에서 Cron 표 대조용)
declare module '*?raw' {
  const text: string;
  export default text;
}
