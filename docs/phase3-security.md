# Phase 3 보안 설계: 인증 컨텍스트·역할·RLS

작성일: 2026-11-27 · 적용: 개발 DB(`my-buffett-dev`)에 0004·0005 적용 완료. 운영 미적용.
관련 파일: `db/migrations/0004_ownership.sql`, `db/migrations/0005_auth_rls.sql`, `packages/mb_db/test/security_test.dart`

## 1. 구조

```
Flutter 앱 ──(Firebase ID 토큰)──▶ Cloudflare Workers ──(mb_api, HTTP 트랜잭션)──▶ Neon
            DB 비밀번호 없음          ① RS256 서명·iss·aud·exp·sub·auth_time 검증
                                    ② 허용 UID 확인(비밀값)
                                    ③ 첫 SQL: mb_begin_request(uid, auth_time)
배치: 공용 시세 수집은 mb_ingest(사용자 표 권한 없음) · 마이그레이션은 neondb_owner
```

- 앱 경로는 `mb_api` 역할만 사용한다. 이 역할에는 BYPASSRLS가 없고, 테이블을 소유하지 않는다.
- Neon Data API와 Neon Auth는 켜지 않는다.
- Workers와 Firebase 쪽 구현은 아직 하지 않았다(다음 단계).

## 2. 신뢰 경계와 잔여 위험(UID 위임)

**DB는 Firebase 토큰을 검증하지 않는다. 신원 확인의 신뢰 경계는 Workers다.**

`mb_api` 자격(비밀번호)을 가진 쪽은 `mb_begin_request`에 임의의 UID와 `auth_time`을 넘길 수 있다. 활성 사용자가 둘 이상이면 다른 사용자로 행세할 수 있다. 이 위험은 2026-11-27 재현 테스트에서 확인했다.

DB가 막는 것은 다음과 같다.

| 방어 | 효과 |
|---|---|
| 활성 사용자 최대 1명(`app_user_one_active` 고유 색인) | 위임해도 그 1명으로만 컨텍스트가 만들어진다. 다른 사용자 침해 경로 없음 |
| 비활성·탈퇴·미등록·NULL·음수·미래(+5분 초과) `auth_time` 거부 | 등록·활성 상태가 아니면 컨텍스트가 생기지 않는다 |
| HMAC 서명 컨텍스트 | `set_config` 직접 위조, 서명 바꿔치기, 다른 트랜잭션 서명 재사용이 모두 무효 |
| `mb_private` 스키마 접근 불가 | `mb_api`·`mb_ingest`는 사용자 목록·키를 읽거나 바꿀 수 없다 |

**남는 위험(1인 앱에서 수용):** Workers가 침해되거나 `mb_api` 비밀번호가 유출되면, 그 1명의 사용자 데이터에 접근할 수 있다. 임의의 `auth_time`으로 폐기도 우회할 수 있다.

대응은 다음과 같다.
- 비밀번호는 Workers 비밀값에만 둔다.
- 유출이 의심되면 `mb_db:db roles`로 즉시 교체한다.
- 역할별 `statement_timeout`을 둔다.

**다중 사용자로 확장하기 전에 반드시** DB 쪽 토큰 검증을 도입해야 한다. 방법은 RS256을 지원하는 DB 확장을 검증하거나, DB가 검증할 수 있는 토큰 형식으로 바꾸는 것이다. 그 전에는 활성 사용자 1명 제약을 풀지 않는다.

## 3. 소유권(0004)

- 하위 테이블 6개(`plan_item`, `asset_opinion`, `evidence`, `opinion_outcome`, `manual_valuation`, `price_daily`)에 `user_id NOT NULL`을 추가했다.
  - 마이그레이션 때 부모에서 채웠고, 고아·불일치 데이터가 있으면 실패하도록 했다.
  - 삽입 때 `user_id`를 생략하면 트리거가 부모의 소유자로 채운다.
- 사용자 테이블 사이의 외래 키 19개는 모두 `(참조열, user_id)` 복합 외래 키다.
  - 모두 `ON UPDATE CASCADE`와 `DEFERRABLE INITIALLY IMMEDIATE`다.
  - NULL이 될 수 있는 참조(`txn.plan_item_id`, `evidence.asset_id`, `monthly_plan.run_id`, `plan_item.opinion_id`)는 `ON DELETE SET NULL (참조열)`로, `user_id`를 유지한다.
- 소유권만 바뀌는 갱신에서는 거래 수정 이력을 남기지 않고, 승인된 계획 잠금도 걸리지 않는다. 이를 위해 트리거 함수 2개를 교체했다.

## 4. 인증 컨텍스트(0005)

| 객체 | 역할 | 실행 권한 |
|---|---|---|
| `mb_private.app_user(uid, status, revoked_after)` | 앱 사용자(Firebase UID). `status`는 active·disabled·deleted. `revoked_after`는 정수 초 | 소유자만 |
| `mb_private.ctx_key` | HMAC 키(32바이트 난수, DB 밖으로 내보내지 않음) | 소유자만 |
| `mb_private.ctx_sig(uid)` | `hmac(uid‖pid‖트랜잭션 시작 시각)` | 소유자만 |
| `public.mb_begin_request(uid, auth_time, strict=true)` | 요청의 첫 SQL. 통과하면 `mb.user_id`와 `mb.ctx_sig`를 설정, 실패하면 빈 컨텍스트와 28000 | `mb_api` |
| `public.mb_current_user()` | 서명이 맞을 때만 uid, 아니면 NULL. RLS와 기본값이 사용 | `mb_api` |
| `public.mb_revoke_sessions(mode, iat, auth_time)` | `all`: 모든 기기 로그아웃(즉시 컨텍스트 해제). `others`: 현재 세션만 유지. 증가만 하고 현재 시각을 넘지 않음 | `mb_api` |
| `mb_private.rotate_uid(old, new)` | UID 교체(§6) | 소유자만(호출자 권한 함수) |

- SECURITY DEFINER 함수는 모두 `search_path = pg_catalog, mb_private, pg_temp`로 고정했다. 확장 함수는 `public.hmac`처럼 스키마 이름을 붙여 호출한다.
- 앱 스키마에서 이후 만드는 함수는 PUBLIC 실행 권한을 기본으로 회수한다.
- **폐기 규칙:** `auth_time <= revoked_after`이면 거부한다.
  - 로그아웃은 `revoked_after = max(현재 초, 로그아웃 토큰의 iat)`로 기록한다.
  - 같은 초에 다시 로그인하면 거부된다. 앱은 로그아웃 후 로그인 버튼을 1초 지연한다.
  - 갱신으로 새로 받은 ID 토큰도 `auth_time`이 그대로라 거부된다.

## 5. 역할과 RLS(0005)

| 역할 | 속성 | 권한 |
|---|---|---|
| `neondb_owner` | 소유자, BYPASSRLS | 마이그레이션, 관리(CLI) |
| `mb_api` | NOLOGIN(비밀번호는 CLI로), NOBYPASSRLS, NOINHERIT, 다른 역할의 구성원 아님, 소유 객체 없음, `statement_timeout=15s` | 사용자 테이블 20개 S/I/U/D. 단 `txn`은 DELETE 없음(삭제 표시만), `txn_revision`은 S/I만. `data_source`·`fx_daily`는 읽기만. 함수 3개 실행 |
| `mb_ingest` | 위와 같은 속성, `statement_timeout=120s` | `data_source`·`fx_daily`·`ingest_log` 읽기·쓰기. **사용자 테이블과 컨텍스트 함수 권한 없음** |

- 사용자 테이블 20개 모두 `ENABLE` + `FORCE ROW LEVEL SECURITY`다.
- 정책은 명령별 4개(`to mb_api`), 조건은 `user_id = (select mb_current_user())`다.
- `user_id`의 기본값은 `mb_current_user()`이므로, 클라이언트가 보낸 `user_id`는 WITH CHECK에서 거부된다.
- 0005 마지막의 자체 검증이 "`user_id`가 있는 모든 테이블 = RLS 목록이고 FORCE가 켜져 있음"을 확인한다. 어긋나면 파일 전체를 되돌린다.
- 소유자(`neondb_owner`)는 BYPASSRLS라 FORCE도 적용되지 않는다. 그래서 `mb_db` 저장소·배치는 RLS 밖에서 실행되며, 이것이 기존 테스트 28개가 그대로 통과하는 이유다.

## 6. 사용자 등록·교체(CLI)

```
dart run mb_db:db users list   --env dev            # UID 앞 6자만 표시
dart run mb_db:db users add <uid> --env dev         # 활성 등록(이미 활성 1명이면 DB 가 거부)
dart run mb_db:db users disable <uid> --env dev     # 비활성 + 폐기 시각
dart run mb_db:db users rotate <기존uid> <새uid> --env dev
dart run mb_db:db roles --env dev                   # env/db.dev.env 의 MB_API_PASSWORD·MB_INGEST_PASSWORD → LOGIN
```

**UID 교체·계정 복구 순서.** DB에서 기존 UID를 먼저 끊으므로 중간 단계는 모두 "접근 불가" 쪽으로 실패한다.

1. Firebase 콘솔에서 새 사용자를 만들고 새 UID를 확인한다.
2. `users rotate <기존> <새>`를 실행한다. 한 트랜잭션에서 다음을 처리한다.
   - 기존 UID 비활성화와 폐기
   - 사용자 테이블 20개의 소유자 이전(연쇄 갱신, 검사는 끝에서)
   - 새 UID 활성 등록
   - 어느 단계든 실패하면 전부 되돌린다(테스트로 확인).
3. Workers의 `ALLOWED_UIDS`를 새 UID로 바꾼다. 그 전까지 새 UID는 Workers에서 403이다.
4. Firebase에서 기존 사용자를 비활성화하거나 삭제한다.

## 7. 테스트(`packages/mb_db/test/security_test.dart`, 13개)

매번 새 임시 스키마에 0001~0005를 적용하고, 각 테스트를 한 트랜잭션 안에서 실행한 뒤 되돌린다.

다루는 항목:
- 복합 외래 키 19개의 정의
- 교차 사용자 참조 20건
- NULL 허용 외래 키 삭제 동작
- UID 교체의 연쇄 이전과 실패 시 롤백
- 활성 1명 제약
- `mb_begin_request` 입력 검증
- HMAC 위조·재사용
- 역할·함수 권한 분리
- RLS 범위
- `mb_api` CRUD와 트리거
- 로그아웃·세션 폐기
- 실제 `public` 적용 상태(읽기 전용)

## 8. 갱신이 필요한 기존 문서(이 문서가 우선)

다음 문서는 Neon Auth와 Data API를 전제로 쓰여 있다. Workers 구현 단계에서 함께 고친다. 검토 기록 문서는 고치지 않는다.

- `docs/phase3-required-tests.md`: Firebase·Workers 기준으로 다시 작성
- `docs/neon-setup.md` §6
- `docs/design/02-architecture.md` §1·§4·§5
- `docs/design/README.md`
- `docs/design/08-cost.md`
- `docs/design/09-roadmap.md`
- (2026-11-30 Phase 5-2에서 `lib/app/config.dart`·설정 화면 문구는 갱신 완료)
