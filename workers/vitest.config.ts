import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { cloudflareTest } from '@cloudflare/vitest-plugin';
import { configDefaults, defineConfig } from 'vitest/config';
import { REAL_PLANS, type RealBinding, type RealName } from './test/real-plans.ts';

/** env/db.test.env 의 KEY=값(값은 출력하지 않는다). 실제 Neon 읽기 전용 검증에만 쓴다. */
function readEnvFile(path: string, key: string): string {
  if (process.env[key]) return process.env[key] ?? '';
  if (!existsSync(path)) return '';
  for (const line of readFileSync(path, 'utf8').split(/\r?\n/)) {
    const t = line.trim();
    if (t.startsWith('#') || !t.includes('=')) continue;
    const i = t.indexOf('=');
    if (t.slice(0, i).trim() === key) return t.slice(i + 1).trim().replace(/^["']|["']$/g, '');
  }
  return '';
}

/**
 * mb_api 실제 연결 시험용 주소: 개발 DB 주소(DATABASE_URL_DEV)의 사용자·비밀번호를 mb_api 와
 * MB_API_PASSWORD 로 바꿔 메모리에서만 만든다(파일에 쓰지 않고 출력하지 않음).
 * 비밀번호가 없으면 빈 문자열 → test/mb-api-real.test.ts 전체를 건너뛴다.
 */
function mbApiTestUrl(): string {
  const pw = readEnvFile('../env/db.dev.env', 'MB_API_PASSWORD');
  const dev = readEnvFile('../env/db.dev.env', 'DATABASE_URL_DEV');
  if (!pw || !dev) return '';
  const u = new URL(dev);
  u.username = 'mb_api';
  u.password = pw; // URL 객체가 퍼센트 인코딩한다
  return u.toString();
}

/**
 * 실제 외부 연결 시험(test/*-real.test.ts)의 명시적 선택. 기본값은 "선택 없음":
 *   - *-real 파일을 포함하지 않는다
 *   - 인증키·DB 주소 바인딩을 빈 값으로 덮어쓴다(.dev.vars 에 있어도 시험 환경에 들어가지 않음)
 *   - test/setup-no-network.ts 가 모든 외부 fetch 를 막는다
 * 선택하려면 MB_REAL_TESTS(파일 이름 목록)와 MB_REAL_CALLS(외부 API 호출 수 합)를 명령에서 직접 지정한다.
 * 두 값은 process.env 에서만 읽는다(.dev.vars·env 파일에서 읽지 않음).
 */
function realSelection(): RealName[] {
  const real = readdirSync('./test').filter((f) => f.endsWith('-real.test.ts')).map((f) => f.slice(0, -'.test.ts'.length));
  const unlisted = real.filter((n) => !(n in REAL_PLANS));
  if (unlisted.length) throw new Error(`test/real-plans.ts 에 계획이 없는 실제 시험 파일: ${unlisted.join(', ')}`);
  const raw = (process.env.MB_REAL_TESTS ?? '').trim();
  if (!raw) return [];
  const names = [...new Set(raw.split(',').map((s) => s.trim()).filter(Boolean))];
  const unknown = names.filter((n) => !(n in REAL_PLANS));
  if (unknown.length) throw new Error(`MB_REAL_TESTS 에 모르는 이름: ${unknown.join(', ')} (가능: ${Object.keys(REAL_PLANS).join(', ')}; "all" 같은 전체 선택은 없음)`);
  const sel = names as RealName[];
  const total = sel.reduce((n, k) => n + REAL_PLANS[k].apiCalls, 0);
  const plan = sel.map((k) => {
    const p = REAL_PLANS[k];
    return [`  - ${k}: ${p.what}`, `      외부 API 호출 ${p.apiCalls}회, DB ${p.db}`, `      대상: ${p.targets.join(' / ')}`].join('\n');
  }).join('\n');
  if ((process.env.MB_REAL_CALLS ?? '').trim() !== String(total)) {
    throw new Error(
      [
        '실제 시험 실행 계획을 확인하세요(아직 아무 시험도 실행하지 않음):',
        plan,
        `  합계 외부 API 호출 ${total}회(정상 응답 기준, 공급자 오류 시 재시도로 늘 수 있음)`,
        `실행하려면 MB_REAL_CALLS=${total} 을 함께 지정하세요.`,
      ].join('\n'),
    );
  }
  console.log(`[실제 시험] 선택됨(외부 API 호출 합계 ${total}회):\n${plan}`);
  return sel;
}

const realSel = realSelection();
const need = new Set<RealBinding>(realSel.flatMap((k) => REAL_PLANS[k].needs));
/** 선택된 파일이 필요로 하는 값만 넣는다. 그 밖에는 빈 값(→ 해당 시험은 skip). */
const secret = (b: RealBinding, get: () => string) => (need.has(b) ? get() : '');

export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: './wrangler.jsonc' },
      miniflare: {
        bindings: {
          // 기본 Worker(SELF) 시험용 값. DB 주소는 존재하지 않는 호스트라 실수로 호출돼도 연결되지 않는다.
          FIREBASE_PROJECT_ID: 'mb-test-project',
          ALLOWED_UIDS: 'uid-A',
          DATABASE_URL_API: 'postgresql://mb_api:not-a-real-password@db.invalid/neondb',
          // 개발 DB(소유자) — neon-real.test.ts 의 READ ONLY 트랜잭션 검증 전용
          NEON_TEST_URL: secret('NEON_TEST_URL', () => readEnvFile('../env/db.test.env', 'DATABASE_URL_TEST')),
          // mb_api — mb-api-real.test.ts 전용(승인 후 비밀번호가 생겼을 때만 값이 있음)
          MB_API_TEST_URL: secret('MB_API_TEST_URL', mbApiTestUrl),
          // Phase 6 실제 API 통합 시험 전용: 로컬 .dev.vars(git 제외)가 있을 때만 값이 있음
          P6_DB_URL: secret('P6', () => readEnvFile('./.dev.vars', 'DATABASE_URL_API')),
          P6_UID: secret('P6', () => readEnvFile('./.dev.vars', 'ALLOWED_UIDS')),
          // Phase 7-3.3 실제 수집 시험 전용: 승인된 임시 mb_ingest LOGIN 동안 .dev.vars 에만 있음
          INGEST_DB_URL: secret('INGEST_DB_URL', () => readEnvFile('./.dev.vars', 'DATABASE_URL_INGEST')),
          // Phase 7-3.4b 실제 공급자 시험 전용(사용자가 .dev.vars 에 직접 넣은 키, 출력하지 않음)
          DATAGOKR_KEY: secret('DATAGOKR_KEY', () => readEnvFile('./.dev.vars', 'DATAGOKR_KEY')),
          TIINGO_KEY: secret('TIINGO_KEY', () => readEnvFile('./.dev.vars', 'TIINGO_KEY')),
          // .dev.vars 의 다른 이름(수집 Worker 용)도 기본 Worker 시험 환경에 들어가지 않게 덮어쓴다
          DATABASE_URL_INGEST: '',
          ADMIN_TOKEN: '',
          KOREAEXIM_KEY: '',
          // 설정이 계획 확인을 마친 실제 시험 이름(없으면 빈 값 → 모든 *-real describe 가 skip)
          MB_REAL_TESTS: realSel.join(','),
        },
      },
    }),
  ],
  test: {
    // 선택이 있으면 선택한 실제 시험 파일만, 없으면 모의 시험만(*-real 전부 제외 + 외부 fetch 차단)
    include: realSel.length ? realSel.map((n) => `test/${n}.test.ts`) : ['test/**/*.test.ts'],
    exclude: realSel.length ? [...configDefaults.exclude] : [...configDefaults.exclude, 'test/**/*-real.test.ts'],
    setupFiles: realSel.length ? [] : ['./test/setup-no-network.ts'],
  },
});
