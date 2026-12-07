# Phase 5-1 mb_api 실제 연결·RLS 검증: 사전 점검과 승인 절차

작성일: 2026-11-30 · 상태: **실행 완료(2026-11-30, 승인 후). 10/10 통과, 정리 완료, mb_api는 다시 NOLOGIN.**

## 실행 결과(2026-11-30)
| 단계 | 결과 |
|---|---|
| 사전 확인 | 대상은 개발 DB(0001~0005 적용 시각 일치, DEV·TEST 같은 호스트, 운영 주소 키 없음). `env/db.dev.env`는 git 제외. 사용자 0명, 사용자 데이터 0행. 삭제 조건은 `like 'e2e-test-%'`뿐 |
| 비밀번호 | Node `crypto.randomBytes(32)`로 생성(base64url 43자). 프로세스 안에서 바로 `env/db.dev.env`에 기록(명령행·화면 출력 없음) |
| LOGIN 설정 | `mb_db:db roles --env dev`로 mb_api만 설정. mb_ingest는 건너뜀 |
| 시험 데이터 | `e2e-test-A`(active)·`e2e-test-B`(disabled), 각자 설정·계좌·자산 1행 |
| 실제 연결 시험 | **10/10 통과**(8.2초). 출력은 비밀번호 원문·연결 문자열 마스킹 필터를 거침 |
| 정리 | `cleanup --confirm` 후 시험 사용자 0, `e2e-test-` 행 0. 전체 사용자 0명(활성 0), 사용자 데이터 0행(`txn_revision` 포함) |
| 비활성화 | `ALTER ROLE mb_api NOLOGIN PASSWORD NULL`(소유자). 쓰던 비밀번호로 접속하면 `password authentication failed`. `env/db.dev.env`에서 `MB_API_PASSWORD` 줄 삭제 |
| 변하지 않은 것 | mb_ingest(NOLOGIN, 120s), `neondb_owner`, 정책·권한·마이그레이션 |

관찰: 쓰기 시험용 WebSocket `Pool`을 종료한 직후 유휴 연결이 끊기면서, workerd가 `Network connection lost`를 처리되지 않은 예외로 3번 기록했다. 시험 결과에는 영향이 없다. 운영 경로(HTTP `transaction()`)는 Pool을 쓰지 않는다. 시험 코드에서 `pool.on('error')` 처리를 추가하면 없어질 것으로 보인다(미적용).

---

아래는 실행 전(같은 날) 사전 점검과 승인 절차 기록이다.

## 1. 현재 역할·권한(개발 DB, 2026-11-30 조회)
| 항목 | mb_api | mb_ingest |
|---|---|---|
| LOGIN | **false(비밀번호 없음)** → 지금은 접속 불가 | false |
| SUPERUSER / BYPASSRLS / CREATEROLE / CREATEDB / REPLICATION / INHERIT | 모두 false | 모두 false |
| 연결 수 제한 / 만료 | 없음(-1) / 없음 | 같음 |
| 설정 | `statement_timeout=15s` | `120s` |
| 다른 역할의 구성원 | 아님 | 아님 |
| 이 역할의 구성원 | `neondb_owner`(ADMIN, SET·INHERIT 없음. PG16+에서 역할을 만들면 자동으로 생김) | 같음 |
| DB CONNECT / TEMP | true / true (PUBLIC 기본 권한) | 같음 |
| `public` CREATE / `mb_private` USAGE | false / false | false / false |
| 테이블 | 사용자 테이블 20개 S/I/U/D. 단 `txn`은 S/I/U, `txn_revision`은 S/I. `data_source`·`fx_daily`는 SELECT | `data_source`·`fx_daily`·`ingest_log` S/I/U |
| 함수 | `mb_begin_request`·`mb_current_user`·`mb_revoke_sessions`만 실행 가능 | 없음 |

- SECURITY DEFINER 함수 4개는 모두 `search_path=pg_catalog, mb_private, pg_temp`로 고정돼 있다.
- `rotate_uid`는 호출자 권한 함수이고 소유자만 실행할 수 있다.

## 2. RLS 정책
- ENABLE + FORCE가 켜진 테이블 20개, 정책 80개다. 정책 대상 역할은 `mb_api`뿐이다.
- 조건은 세 가지 형태뿐이다: `USING (user_id = (SELECT mb_current_user()))`, 같은 식의 `WITH CHECK`, 또는 둘 다.
- 조건이 잘못된 정책(`mb_current_user` 미사용)은 0개다.
- 데이터: `app_user` 0명(활성 0), `ctx_key` 1행, 사용자 데이터 0행. **보호해야 할 기존 사용자 데이터는 없다.**

## 3. 비밀번호 발급이 필요한 이유와 변경 범위
`mb_api`는 0005에서 NOLOGIN·비밀번호 없음으로 만들었기 때문에 어떤 방식으로도 접속할 수 없다. 실제 연결 시험을 하려면 다음이 필요하다.

| # | 변경 | 종류 | 되돌리기 |
|---|---|---|---|
| 1 | 무작위 비밀번호(32바이트 이상)를 로컬 `env/db.dev.env`에 `MB_API_PASSWORD=`로 저장 | 로컬 파일(git 제외 확인: `.gitignore` 51·57행) | 줄 삭제 |
| 2 | `dart run mb_db:db roles --env dev` → `ALTER ROLE mb_api WITH LOGIN PASSWORD '…'` | **역할 변경**(개발 DB). `MB_INGEST_PASSWORD`는 넣지 않아 mb_ingest는 그대로 | `ALTER ROLE mb_api NOLOGIN PASSWORD NULL` |
| 3 | `node scripts/mb-api-e2e-fixture.mjs setup --confirm` → 시험 사용자 `e2e-test-A`(활성)·`e2e-test-B`(비활성)와 각자 계좌·자산·설정 1행 | **소유자 쓰기**(시험 데이터만) | `cleanup --confirm` |
| 4 | `npm test` → `test/mb-api-real.test.ts` 10개 실행 | `mb_api` 연결. 쓰기 시험은 ROLLBACK하고, 마지막 로그아웃 시험만 `e2e-test-A`의 폐기 시각을 바꿈 | 3의 cleanup |
| 5 | `cleanup --confirm` → `e2e-test-%` 행과 시험 사용자만 삭제하고 남은 0건 확인 | 소유자 쓰기 | — |
| 6 | (선택) 시험 뒤 `mb_api`를 다시 NOLOGIN으로 | 역할 변경 | 다시 2 |

비밀번호는 `vitest.config.ts`가 실행할 때만 개발 DB 주소와 합쳐 `mb_api` 주소를 만들고, 시험 런타임 변수(`MB_API_TEST_URL`)로만 넘긴다. 파일·로그·시험 출력에는 남기지 않는다. 생성 명령의 예(값을 화면에 출력하지 않음):

```bash
# 승인 후에만. 값은 파일에만 기록된다.
/c/src/my_buffet/.tools/node/node.exe -e "const fs=require('fs'),p='env/db.dev.env';if(/^MB_API_PASSWORD=/m.test(fs.readFileSync(p,'utf8')))throw new Error('이미 있음');fs.appendFileSync(p,'\nMB_API_PASSWORD='+require('crypto').randomBytes(32).toString('base64url')+'\n');console.log('MB_API_PASSWORD 생성(값 비표시)')"
```

## 4. 위험과 별도 승인이 필요한 항목
| 위험 | 내용 | 대응 |
|---|---|---|
| 인터넷 노출 | LOGIN이 켜지면 비밀번호를 가진 누구나 인터넷에서 개발 DB에 `mb_api`로 접속할 수 있다. Free 플랜에는 IP 제한이 없다 | 비밀번호 32바이트 이상, 로컬 파일에만 보관. 시험 뒤 NOLOGIN으로 되돌리는 선택지(#6). 노출되는 범위는 RLS 안의 활성 사용자 1명 데이터와 공용 표 읽기 |
| 비밀번호 전달 경로 | `ALTER ROLE … PASSWORD`는 평문으로 서버에 전달된다(Neon은 해시 입력을 지원하지 않음). `neon.forward_ddl=on`이라 역할 변경이 Neon 제어 평면으로 전달된다(접속 인증에 필요). `log_statement=none`, `log_min_duration_statement=-1`이라 Postgres 문장 로그에는 남지 않는다. Neon 내부 처리 기록은 확인할 수 없다 | 개발 DB 전용 비밀번호로 쓰고, 운영과 같은 값을 재사용하지 않는다 |
| SQL로 만든 역할의 HTTP 접속 | SQL로 만든 역할이 Neon HTTP 엔드포인트·프록시로 인증되는지는 문서 근거만 있고 실측하지 않았다 | 시험 #1(준비 상태)과 #2에서 바로 드러난다. 실패하면 원인을 보고하고 우회하지 않는다 |
| 활성 1명 제약과 시험 사용자 | `e2e-test-A`가 활성인 동안에는 실제 사용자를 등록할 수 없다. 실제 사용자가 먼저 등록돼 있으면 setup이 멈춘다(실제 사용자 상태는 바꾸지 않음) | 실제 사용자 등록 전에 시험·정리를 끝낸다. 이후 재시험이 필요하면 Neon 시험용 브랜치(별도 승인)를 검토한다 |
| TEMP 권한(PUBLIC 기본) | `mb_api`가 자기 세션에 임시 테이블을 만들 수 있다. 같은 세션에서만 보이고 다른 사용자 데이터에는 영향이 없다(낮음) | 원하면 `REVOKE TEMP ON DATABASE neondb FROM PUBLIC`(모든 역할에 영향, 별도 승인) |
| `roles` CLI 범위 | `MB_INGEST_PASSWORD`가 있으면 mb_ingest도 LOGIN이 된다 | 이번에는 `MB_API_PASSWORD`만 넣는다 |

**승인이 필요한 항목:** #1 비밀번호 생성, #2 역할 변경(LOGIN·PASSWORD), #3·#5 소유자 쓰기(시험 데이터), #6(선택) NOLOGIN 복원, (선택) TEMP 회수.

## 5. 준비한 시험(`workers/test/mb-api-real.test.ts`, 10개)
1. 준비 상태: `mb_api`로 접속, A=ok, B=disabled
2. `current_user`=`session_user`=`mb_api`, 위험 속성 없음, 다른 역할의 구성원 아님
3. 컨텍스트 없음: 사용자 테이블 0행, 삽입 거부
4. A 컨텍스트: A 행만 보임(B 행은 0)
5. A가 B 행을 수정·삭제할 수 없음(0건), 소유권 변경·B 명의 삽입 42501, 본인 삽입은 A로 채워짐(ROLLBACK)
6. 트랜잭션이 끝나면 컨텍스트가 사라짐
7. 비활성 B는 28000, 미등록 UID는 unknown, 직접 `set_config` 위조는 0행
8. 내부 접근 불가: `mb_private` 표·함수, `schema_migrations`, `ingest_log`, 공용 표 쓰기, 거래 삭제, 테이블 생성, 역할 전환(모두 42501)
9. Workers 전체 경로(`mb_api`): 인증 없음 401 / A 200 / 허용 목록 밖 403
10. (마지막) 로그아웃: 같은 토큰 401 `session_revoked`, 폐기 시각 이후 토큰 200

읽기는 운영 경로와 같은 HTTP `transaction()`을 쓴다. 쓰기는 WebSocket `Pool`의 상호작용 트랜잭션 + ROLLBACK을 쓴다. 토큰은 테스트 전용 키로 서명한다(실제 Firebase 아님).
