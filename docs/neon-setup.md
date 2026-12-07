# Neon 준비(사용자가 직접 하는 일)

개정: 2026-11-26 — 개발·운영을 **같은 프로젝트의 브랜치**에서 **별도 프로젝트 두 개**로 바꿨다(이유: Free의 100 CU-시간은 프로젝트 안의 모든 컴퓨트가 함께 쓰므로, 개발 사용량이 운영을 멈추게 할 수 있음. docs/review-2026-11-26.md §1).

원칙: **두 프로젝트 모두 Free 플랜.** 유료 플랜 변경, 카드 등록, AI Gateway 크레딧 등 유료 기능 구매를 하지 않는다(docs/billing-safety.md). 비밀번호가 든 연결 문자열은 채팅에 붙이지 말고 아래 파일에 직접 넣는다.

## 1. 기존 프로젝트 확인
1. https://console.neon.tech 로그인(계정이 없으면 GitHub·Google·이메일로 가입, 카드 불필요).
2. **Projects 목록을 먼저 본다.** 나만의 버핏용으로 이미 만든 것이 있으면 그것을 쓰고, 다른 앱의 프로젝트는 쓰지 않는다.
3. Billing에서 조직 플랜이 **Free**이고 결제 수단이 없는지 확인한다.

## 2. 프로젝트 두 개 만들기
| 프로젝트 | 용도 | 지역·버전 |
|---|---|---|
| `my-buffett-dev` | 개발·테스트(마이그레이션 먼저 적용, 통합 테스트는 임시 스키마를 만들고 지움) | 가까운 아시아 지역, Postgres 기본값(현재 18) |
| `my-buffett-prod` | 운영(실제 자산 데이터) | dev와 **같은 지역·같은 Postgres 버전** |

- 각 프로젝트의 기본 브랜치(`main`) 하나만 쓴다. 추가 브랜치는 만들지 않는다.
- 가능하면 각 프로젝트의 컴퓨트 설정에서 자동 확장 최대값을 **0.25 CU**로 둔다(Free에서 지정 가능한지는 미확인 — 화면에 있으면 설정).
- 같은 계정·같은 조직에 만들어도 CU-시간 한도는 **프로젝트마다 따로**(각 100 CU-시간)다.

## 3. 연결 문자열을 파일에 넣기
각 프로젝트 → Connect → **Connection pooling 끔**(직접 연결) → 연결 문자열 복사.
`C:\src\my_buffet\env\` 에 다음 파일을 만든다(예시: `env/db.env.example`, git 제외 확인됨).

| 파일 | 내용 | 프로젝트 |
|---|---|---|
| `db.dev.env` | `DATABASE_URL_DEV=postgresql://...` | my-buffett-dev |
| `db.test.env` | `DATABASE_URL_TEST=postgresql://...`(dev와 같은 값) | my-buffett-dev |
| `db.prod.env` | `DATABASE_URL_PROD=postgresql://...` | **my-buffett-prod** |

## 4. 그다음(제가 실행 — 운영은 승인 후에만)
```
dart run mb_db:db check   --env dev       # 연결 확인
dart run mb_db:db migrate --env dev       # 개발 DB에 0001~0003 적용
cd packages/mb_db && dart test            # 통합·동시성·승인 장치 테스트(임시 스키마)
dart run mb_db:db migrate --env prod      # 운영: 적용 대상·체크섬·SQL 요약·백업 안내만 보여 주고 멈춤
```
운영 적용은 docs/changes-2026-11-26-0003.md §4의 승인 절차를 따른다(승인 코드 + 백업 명시가 없으면 적용되지 않음).

## 5. Free 플랜 한도(2026-11-26 공식 문서)
| 항목 | 한도 | 예상(프로젝트별) |
|---|---|---|
| 프로젝트 수 | 100개 | 2개 |
| 저장 공간 | 프로젝트당 1GB | 수십 MB |
| 컴퓨트 | **프로젝트당** 월 100 CU-시간(프로젝트 안 모든 컴퓨트 합산) | prod 약 3.4(2 CU까지 확장 시 최대 27) / dev 개발기 약 15(최대 120) |
| 쉬기 | 쿼리가 5분 없으면 쉼(Free는 고정). 트랜잭션을 연 채 둔 연결은 켜진 것으로 봄 → 0003에서 60초 제한 | |
| 데이터 전송 | 프로젝트당 월 5GB | 수백 MB 이하 |
| 복원 기록 | 6시간, 수동 스냅샷 1개 | |

넘으면 요금이 아니라 **컴퓨트가 다음 달까지 멈추거나(컴퓨트·전송) 쓰기가 막힌다(저장 공간)**. 데이터는 지워지지 않는다. 프로젝트가 나뉘어 있어 dev가 한도를 다 써도 prod는 영향받지 않는다.
출처: https://neon.com/docs/introduction/plans , https://neon.com/pricing , https://neon.com/docs/introduction/usage-metrics

## 6. 이후(Phase 3)
앱이 DB를 쓰려면 각 프로젝트에서 Neon **Auth**와 **Data API**를 켠다(Free 포함). 먼저 dev에서 docs/phase3-required-tests.md 를 모두 통과한 뒤 prod에 적용한다.
