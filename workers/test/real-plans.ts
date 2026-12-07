// 실제 외부 연결(공급자 API·Firebase·개발 DB)을 쓰는 시험 파일 목록과 실행 계획. vitest.config.ts 와 각 *-real 파일이 함께 쓴다.
//
// 기본 실행(`vitest run`)에서는 이 파일들을 아예 포함하지 않고, 인증키·DB 주소도 시험 환경에 넣지 않는다.
// .dev.vars 에 키가 있어도 마찬가지다. 실행하려면 명령 앞에 두 값을 직접 지정한다(.dev.vars 에서는 읽지 않음).
//   MB_REAL_TESTS=<파일 이름(.test.ts 제외)>[,<파일 이름>...]   예: phase734d-real
//   MB_REAL_CALLS=<아래 apiCalls 의 합>                         예: 6  ← 호출 대상·횟수를 확인했다는 뜻
// 합이 맞지 않으면 시험을 하나도 실행하지 않고 계획(대상·횟수)만 보여 주고 멈춘다.
//
// apiCalls: 정상 응답일 때 외부 HTTP API(DB 제외) 호출 수. 공급자 오류로 재시도하면 늘 수 있다(fetchWithRetry 최대 4회 시도).
// db: none = DB 연결 없음, read = 읽기 전용, write = 개발 DB 에 쓰기(되돌림·정리 포함).

export type RealBinding = 'NEON_TEST_URL' | 'MB_API_TEST_URL' | 'P6' | 'INGEST_DB_URL' | 'DATAGOKR_KEY' | 'TIINGO_KEY';

export interface RealPlan {
  what: string;
  targets: string[];
  apiCalls: number;
  db: 'none' | 'read' | 'write';
  needs: RealBinding[];
}

export const REAL_PLANS = {
  'firebase-real': {
    what: 'Firebase 공개 인증서 형식·jose 호환',
    targets: ['Google securetoken 공개 인증서 ×3 (인증 불필요)'],
    apiCalls: 3,
    db: 'none',
    needs: [],
  },
  'neon-real': {
    what: '개발 DB SQL 정적 검증(EXPLAIN·카탈로그, READ ONLY) + 없는 호스트 연결 실패',
    targets: ['개발 DB(읽기 전용)', 'db.invalid(연결 실패 확인용, 실제 호스트 아님)'],
    apiCalls: 0,
    db: 'read',
    needs: ['NEON_TEST_URL'],
  },
  'mb-api-real': {
    what: 'mb_api 역할 실제 연결(임시 LOGIN 필요)',
    targets: ['개발 DB(mb_api)'],
    apiCalls: 0,
    db: 'write',
    needs: ['MB_API_TEST_URL'],
  },
  'phase6-real': {
    what: 'Phase 6 API 통합',
    targets: ['개발 DB(.dev.vars 의 DATABASE_URL_API)'],
    apiCalls: 0,
    db: 'write',
    needs: ['P6'],
  },
  'phase7-real': {
    what: 'Phase 7-1 이력 API(읽기 전용)',
    targets: ['개발 DB'],
    apiCalls: 0,
    db: 'read',
    needs: ['P6', 'NEON_TEST_URL'],
  },
  'phase72-real': {
    what: 'Phase 7-2 설정·계획 통합',
    targets: ['개발 DB'],
    apiCalls: 0,
    db: 'write',
    needs: ['P6', 'NEON_TEST_URL'],
  },
  'phase73a-real': {
    what: 'mb_ingest 권한·코인 종목 등록(임시 LOGIN 필요)',
    targets: ['개발 DB(mb_ingest)'],
    apiCalls: 0,
    db: 'write',
    needs: ['INGEST_DB_URL', 'NEON_TEST_URL'],
  },
  'phase73b-real': {
    what: '환율·코인 실제 재실행·실패 격리·RLS',
    targets: ['Frankfurter 환율 ×3 (EUR·JPY·USD)', 'Upbit 일봉 ×3 (재실행 BTC·ETH 2 + 부분 실패 BTC 1)', '개발 DB(mb_ingest 쓰기)'],
    apiCalls: 6,
    db: 'write',
    needs: ['INGEST_DB_URL', 'NEON_TEST_URL'],
  },
  'phase734-real': {
    what: '공공데이터포털·Tiingo 응답 확인 + 종목 등록',
    targets: ['data.go.kr ×3 (주식 1·ETF 1·주말 1, DATAGOKR_KEY 있을 때)', 'Tiingo ×3 (AAPL·SPY·없는 종목, TIINGO_KEY 있을 때)', '개발 DB(mb_ingest 등록)'],
    apiCalls: 6,
    db: 'write',
    needs: ['DATAGOKR_KEY', 'TIINGO_KEY', 'INGEST_DB_URL'],
  },
  'phase734b-real': {
    what: '미국 시세 실제 재실행·실패 격리·RLS',
    targets: ['Tiingo ×3 (재실행 AAPL·SPY 2 + 부분 실패 AAPL 1)', '개발 DB(mb_ingest 쓰기)'],
    apiCalls: 3,
    db: 'write',
    needs: ['DATAGOKR_KEY', 'TIINGO_KEY', 'INGEST_DB_URL', 'NEON_TEST_URL'],
  },
  'phase734d-real': {
    what: '공공데이터포털 실제 응답 확인(DB 없음)',
    targets: ['data.go.kr 주식 ×2', 'data.go.kr ETF ×2', 'data.go.kr 주말 ×1', 'data.go.kr 없는 코드 ×1'],
    apiCalls: 6,
    db: 'none',
    needs: ['DATAGOKR_KEY'],
  },
  'phase735a-real': {
    what: '국내 종목 2개 등록(임시 LOGIN 필요)',
    targets: ['개발 DB(mb_ingest 등록)'],
    apiCalls: 0,
    db: 'write',
    needs: ['INGEST_DB_URL', 'NEON_TEST_URL'],
  },
  'phase735b-real': {
    what: '국내 실제 시세 검증·재실행·RLS',
    targets: ['data.go.kr ×4 (대조: 주식 1·ETF 1, 재실행: 주식 1·ETF 1)', '개발 DB(mb_ingest 쓰기)'],
    apiCalls: 4,
    db: 'write',
    needs: ['DATAGOKR_KEY', 'INGEST_DB_URL', 'NEON_TEST_URL'],
  },
} satisfies Record<string, RealPlan>;

export type RealName = keyof typeof REAL_PLANS;

/** 시험 안에서: 이 파일이 이번 실행에 명시적으로 선택됐는가(설정이 확인을 마친 뒤에만 MB_REAL_TESTS 바인딩을 채운다) */
export function realOn(selected: string | undefined, name: RealName): boolean {
  return (selected ?? '').split(',').map((s) => s.trim()).includes(name);
}
