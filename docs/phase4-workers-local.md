# Phase 4 Workers 로컬 검증 기록

작성일: 2026-11-27 · 범위: 로컬 전용. Firebase·Cloudflare 가입, 배포, 역할 비밀번호 발급, DB 변경은 하지 않았다.

## 도구
| 도구 | 버전 | 위치·비고 |
|---|---|---|
| Node.js | v22.12.0 (LTS) | `C:\src\my_buffet\.tools\node`(휴대용, SHA-256 공식 체크섬 확인, git 제외). 시스템 PATH 변경 없음 |
| npm | 10.9.0 | Node 동봉. 피어 의존성 계산 버그 때문에 `--legacy-peer-deps`로 설치하고, `npm ls`로 버전 일치를 확인함 |
| wrangler | 4.168.0 | `workers/node_modules` |
| vitest | 5.1.2 (+ vite 8.4.0) | `@cloudflare/vitest-plugin` 1.9.2. 기존 `@cloudflare/vitest-pool-workers`는 지원 중단(이름 변경)이라 쓰지 않음 |
| TypeScript | 5.9.3 | `tsc --noEmit` 통과 |
| jose | 6.2.18 | 운영 의존성 |
| @neondatabase/serverless | 1.2.1 | 운영 의존성 |

`npm audit` 결과는 0건이다(운영·개발 의존성 모두).

## 결과 요약
| 항목 | 결과 | 근거 |
|---|---|---|
| Workers 로컬 런타임 | 동작 | vitest(로컬 workerd) 55개 통과. `wrangler dev --local`에서 `/health` 200, 비밀값이 없으면 인증 API 500(안전 실패). `wrangler deploy --dry-run` 번들 251 KiB / gzip 67.6 KiB |
| Firebase 인증서 형식 | `{kid: X.509 PEM}`(JWKS 아님) | workerd에서 실제 Google 응답을 조회해 확인. 모든 인증서를 `importX509`로 가져오면 RSASSA-PKCS1-v1_5 / 2048비트 / verify 키가 됨 |
| JWT 검증 | 통과·거부 모두 기대대로 | §공격 시험 |
| RS256 검증 비용(참고) | 0.064ms, `importX509` 0.129ms | 로컬 Node(V8) 반복 측정. Workers CPU 계측은 아님(workerd 안에서는 타이머가 I/O 단위로만 진행) |
| Neon `transaction()` | 설계대로 | §Neon |
| `mb_api` 실제 연결 | **미실행** | 비밀번호 미발급, LOGIN 비활성 상태 유지 |

## 공격 시험(모두 거부, 인증 실패 시 DB 호출 0회)
| 공격 | 결과 |
|---|---|
| 서명 변조 | `invalid_token` |
| 다른 키로 서명 | `invalid_token` |
| `alg:none` | `malformed_token`, 서명 자리가 있으면 `invalid_token`. 키 조회 전에 거부 |
| HS256 혼동(인증서 PEM을 HMAC 키로) | `invalid_token`. 키 조회 전에 거부 |
| 만료(30초 오차 초과) | `token_expired` |
| 미래 `iat` | `invalid_token` |
| 미래 `auth_time` | `invalid_token` |
| 잘못된 `iss` | `invalid_token` |
| 잘못된 `aud` | `invalid_token` |
| `sub` 누락·빈 값·128자 초과·숫자 | `invalid_token` |
| `auth_time` 누락·문자열·0 | `invalid_token` |
| `iat`·`exp` 누락 | `invalid_token` |
| 모르는 `kid` | 60초에 한 번만 재조회한 뒤 `invalid_token` |
| `kid` 누락 | `invalid_token` |
| 형식 오류 | `malformed_token` |
| 허용 목록 밖 UID | 403 `not_allowed` |

키 교체 시험: 새 kid가 오면 재조회해서 통과하고, 교체로 빠진 kid는 캐시가 만료된 뒤 거부된다. kid만 바꿔 붙인 서명은 거부된다.

캐시 시험:
- `max-age` 범위는 60초~24시간으로 제한하고, 값이 없으면 300초로 본다.
- 동시 요청은 한 번만 조회한다.
- 다음 응답은 키로 쓰지 않는다: JWKS 형식, PEM이 아닌 값, 1024비트 키, HTTP 500, JSON이 아닌 응답, 빈 객체.
- 갱신에 실패하면 1시간 동안 직전 키를 쓰고, 그 뒤에는 503이다.

## Neon `transaction()`(실제 개발 DB, 소유자 연결, 모든 트랜잭션 READ ONLY, SELECT만)
| 시험 | 결과 |
|---|---|
| 같은 배열의 SQL | 같은 PID·가상 트랜잭션 ID·`now()`. `transaction_read_only=on` |
| `set_config('mb.user_id', …, true)` | 배열 안에서 유지되고, 트랜잭션이 끝나면 사라짐(다음 질의·다음 트랜잭션에서 비어 있음) |
| 옵션 이름 | 설치 버전 1.2.1은 `isolationLevel`(`RepeatableRead` 확인), `readOnly`, `deferrable`. 문서마다 달랐던 `isolationMode`는 이 버전에 없음 |
| 중간 오류 | 배열 전체가 실패하고 `NeonDbError` code=22012가 나며, 앞 SQL의 결과도 돌려주지 않음 → `db_error` |
| 엄격 모드 `mb_begin_request` 미등록 UID | 28000이 나고 뒤 SQL(`pg_sleep(5)`)은 실행되지 않음 → `account_unavailable`. 비엄격 모드는 `unknown`, `mb_current_user()`는 NULL |
| 전체 경로 | workerd → 토큰 검증 → Neon → 403 `account_unavailable`(UID 미등록) |
| 연결 실패(`db.invalid`) | code 없음 → 503 `db_unavailable`, 응답에 비밀번호 없음 |

롤백으로 데이터가 되돌려지는 것(쓰기 후 되돌림)은 쓰기 금지 범위라 이번에 다시 시험하지 않았다. 2026-11-26 Dart HTTP 재현(H6)에서 확인한 결과를 근거로 한다.

## 관찰·미해결
- 존재하지 않는 호스트로 연결하면, 드라이버 내부 promise 거부를 workerd가 `uncaught exception … Network connection failed`로 한 번 더 기록한다. 우리 코드는 오류를 받아 503으로 처리하고, 기록에 주소나 비밀번호는 없다. 원인(드라이버 내부)은 미확인이다.
- 인증 미들웨어는 지시서 순서(Bearer → JWT → 허용 UID)보다 앞에서 **설정 누락을 먼저 검사**한다. 비밀값이 없으면 토큰을 해석하지 않고 실패하기 위해서다.
- CORS는 아직 없다. Flutter 웹이 다른 출처에서 호출하려면 허용 출처를 정해야 한다(다음 단계).
- 앱 밖에서 비밀번호를 재설정한 경우 ID 토큰이 최대 1시간 유효하다는 잔여 위험은 그대로다(`phase3-security.md`).

## 다음 단계(각각 별도 승인)
1. `mb_api` 비밀번호를 발급하고 `mb_db:db roles --env dev`로 LOGIN을 켠 뒤, Workers → `mb_api` 실제 연결 시험(RLS가 실제 역할에서 동작하는지).
2. Firebase 프로젝트 생성(Spark, 카드 없음 확인), 가입 차단, 사용자 1명 생성 → `users add`, `ALLOWED_UIDS`.
3. Cloudflare 계정(카드 요구 여부 확인), `wrangler secret put`, 배포.
4. CORS·요청량 제한, 포트폴리오·거래 API 설계.
5. Flutter `firebase_auth`와 API 클라이언트.
