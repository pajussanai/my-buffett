# my-buffett-api (Cloudflare Workers)

나만의 버핏의 백엔드 API다. 현재는 **로컬 검증 단계**이며 배포하지 않았다. Firebase·Cloudflare 계정도 없다.
보안 설계는 `../docs/phase3-security.md`, 검증 기록은 `../docs/phase4-workers-local.md`를 본다.

## 구조

```
src/
  index.ts     기본 Worker: 키 캐시(isolate 전역) + createHandler
  app.ts       라우팅·인증 미들웨어·설정 검사·로그(허용 필드만)
  firebase.ts  Firebase ID 토큰 검증(jose, RS256, iss/aud/exp/iat/auth_time/sub)
  keystore.ts  Google X.509 인증서({kid: PEM}) 캐시: max-age, 모르는 kid 재조회(60초 간격), 장애 유예 1시간
  db.ts        Neon HTTP transaction(): [mb_begin_request, ...업무 SQL], 오류 → API 코드
  errors.ts    API 오류 코드·HTTP 상태
test/          vitest + @cloudflare/vitest-plugin(로컬 workerd)
  fixtures/    테스트 전용 RSA 키·자체 서명 인증서(generate.sh). 실제 Firebase 키 아님
```

## API

| 경로 | 인증 | 동작 |
|---|---|---|
| `GET /health` | 없음 | `{status:"ok"}`. DB·키 조회 없음 |
| `GET /auth/me` | 필요 | `{uid}`. DB 컨텍스트(`mb_current_user()`)로 확인 |
| `POST /auth/logout` | 필요 | 모든 기기 로그아웃: `mb_revoke_sessions('all', iat)` |
| `POST /auth/revoke-others` | 필요 | 현재 세션만 유지: `mb_revoke_sessions('others', null, auth_time)` |

인증 순서는 다음과 같다. ①~④에서 실패하면 DB를 호출하지 않는다. 요청 본문·쿼리·헤더의 `user_id`는 읽지 않는다.

1. 설정 확인
2. `Authorization: Bearer` 형식 확인
3. 서명·클레임 검증
4. 허용 UID 확인
5. Neon 트랜잭션 시작. 첫 SQL은 `mb_begin_request(uid, auth_time, true)`

오류 응답은 `{error: 코드}`만 돌려준다.

| 상태 | 코드 |
|---|---|
| 401 | `missing_token`, `malformed_token`, `invalid_token`, `token_expired`, `session_revoked` |
| 403 | `not_allowed`, `account_unavailable` |
| 500 | `server_misconfigured`, `db_error` |
| 503 | `key_source_unavailable`, `db_unavailable` |

## 설정

| 이름 | 종류 | 설명 |
|---|---|---|
| `FIREBASE_PROJECT_ID` | 변수(공개) | `wrangler.jsonc`의 vars |
| `ALLOWED_UIDS` | 비밀값 | 쉼표로 구분한 허용 UID(1인 앱: 1개) |
| `DATABASE_URL_API` | 비밀값 | `mb_api` 역할 연결 문자열(아직 발급 안 함) |

하나라도 없거나 형식이 틀리면 인증 API는 500 `server_misconfigured`로 실패한다. 이때 키 조회와 DB 호출은 하지 않는다.
로컬 실행용 비밀값은 `.dev.vars`(git 제외)에 둔다. 배포 단계에서는 `wrangler secret put`을 쓴다(아직 하지 않음).

## 실행(로컬 전용)

Node는 프로젝트 전용 휴대용 버전 `../.tools/node`(v22.12.0, git 제외)를 쓴다. 시스템 PATH는 바꾸지 않았다.

```bash
export PATH="/c/src/my_buffet/.tools/node:$PATH"
npm install --legacy-peer-deps   # npm 10.9.0 의 피어 계산 버그(edgesOut) 회피
npm test                         # vitest: 로컬 workerd 에서 실행
npm run typecheck
npm run dev                      # wrangler dev --local
```

- 실제 Neon 시험(`test/neon-real.test.ts`)은 `../env/db.test.env`의 `DATABASE_URL_TEST`가 있을 때만 실행된다. 모든 트랜잭션은 READ ONLY이고 SELECT만 쓴다.
- 실제 Firebase 인증서 시험은 Google의 공개 엔드포인트를 조회한다(계정 불필요).
- `mb_api` 실제 연결 시험(`test/mb-api-real.test.ts`)은 `env/db.dev.env`에 `MB_API_PASSWORD`가 있을 때만 실행된다.
  - 시험 데이터 준비·정리는 `scripts/mb-api-e2e-fixture.mjs`(`status` / `setup --confirm` / `cleanup --confirm`)로 한다.
  - 승인 절차는 `../docs/phase5-1-mb-api.md`를 본다.
