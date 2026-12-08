# CLAUDE.md — My Buffett(나만의 버핏) 작업 안내

Claude Code 가 이 저장소에서 새 세션을 시작할 때 먼저 읽는 파일이다. **작업 이력·현재 상태·남은 작업은 [docs/handoff-2026-12-08.md](docs/handoff-2026-12-08.md)** 에 있다(PC 를 바꿔도 이 문서로 이어서 작업한다).

## 프로젝트

개인 투자 관리 앱. 월급·고정 월 투자 예산 기준으로 보유 자산을 기록·평가하고, 다음 달 배분안(정보 제공용)을 만든다. 앱은 매매를 실행하지 않는다.

- 구조(확정, 바꾸지 않음): **Flutter Web(GitHub Pages) → Firebase Authentication(ID 토큰) → Cloudflare Workers API → Neon PostgreSQL**
- 운영 사이트: https://pajussanai.github.io/my-buffett/ (main 푸시 → `.github/workflows/pages.yml` 이 검사·빌드·배포)
- 운영 API Worker: `my-buffett-api` → https://my-buffett-api.pajussanai-c79.workers.dev (`workers/wrangler.prod.jsonc`)
- 수집 Worker: `my-buffett-ingest`(Cron 4개: fx·us·kr·crypto), 운영 Neon 에 `mb_ingest` 역할로 쓴다
- Firebase: 운영 `my-buffett-prod`, 개발 `my-buffett-dev`
- Neon: 운영·개발 프로젝트 분리. API 는 `mb_api`(최소 권한 + RLS), 수집은 `mb_ingest`. Migration 0001~0007 적용(운영·개발)

## 폴더

| 경로 | 내용 |
|---|---|
| `lib/` | Flutter 앱(화면 `screens/`, 상태 `data/`, API `api/`) |
| `packages/mb_core/` | 순수 Dart 계산 엔진: 포트폴리오(`portfolio.dart`), 성과(`performance.dart`), 배분(`allocation.dart`), 분석·제안(`analysis.dart`) |
| `packages/mb_db/` | DB 명령줄·마이그레이션·보안 시험 |
| `workers/` | Workers(TypeScript): API(`src/app.ts` 등), 수집(`src/ingest/`), 운영 스크립트(`scripts/`) |
| `db/migrations/` | SQL 마이그레이션(번호순, 적용한 파일은 고치지 않는다) |
| `env/` | `app.*.json`(공개값, 커밋됨) · `db.*.env`(비밀, **git 제외** — PC 마다 따로 둔다) |
| `docs/` | 단계별 설계·검증 보고서 |

## 명령(검증 세트 — 커밋 전 모두 통과)

```
node tool/check-repo-secrets.mjs                      # 추적 파일 비밀값 검사
flutter analyze && flutter test                       # 앱
(cd packages/mb_core && dart analyze && dart test)    # 계산 엔진
(cd packages/mb_db && dart analyze)                   # DB 패키지(DB 연결 시험은 별도)
(cd workers && npx tsc --noEmit -p . && npx vitest run)   # Workers(실제 연결 시험 *-real 은 기본 제외)
flutter build web --release --dart-define-from-file=env/app.pages.json --base-href /my-buffett/
node tool/check-web-build.mjs build/web --base-href /my-buffett/ --project my-buffett-prod --forbid-project my-buffett-dev
```

Windows Git Bash 에서 `/my-buffett/` 같은 인자는 경로로 바뀌므로 `MSYS_NO_PATHCONV=1` 을 앞에 붙인다.

읽기 전용 운영 점검: `node workers/scripts/ops-status.mjs prod` · `node workers/scripts/ops-status.mjs ingest 2026-12-08` · `node workers/scripts/ops-status.mjs dev`

## 반드시 지킬 규칙(사용자 지시, 매 작업 공통)

1. **운영 DB 는 읽기 전용으로만 본다.** 운영에 시험 계좌·자산·거래를 만들지 않고, 운영 데이터 수정·삭제를 하지 않는다.
2. **DB 스키마 변경·Migration 추가·실행은 승인 없이 하지 않는다.** Migration 0008 은 별도 승인 전까지 실행하지 않는다.
3. **비밀값을 출력·로그·커밋하지 않는다**: 비밀번호, 연결 문자열, 전체 DB 호스트, 토큰, Secret 값. UID 는 길이만 보여 준다. 사용자 이메일 등 개인정보를 문서·외부 요청에 쓰지 않는다.
4. **PowerShell 파이프로 Secret 을 넘기지 않는다**(BOM 이 붙는다). Node `Buffer` 로 표준 입력에 넘긴다(`workers/scripts/prod-secrets.mjs` 참고).
5. 운영 Worker 배포, 운영 Secret 등록, Firebase 인증·보안 설정 변경, Cron 수동 실행, 수집 수동 실행, 외부 시세 API 호출, 유료 플랜 전환은 **사용자 승인 후에만**.
6. Firebase → Neon Auth 이전 등 인증 구조를 바꾸지 않는다. 새 프로젝트·별도 Worker 를 임의로 만들지 않는다.
7. 강제 푸시 금지. 저장소는 **공개**이므로 비밀·개인정보가 들어간 파일을 커밋하지 않는다.
8. DEV 시험 데이터는 식별 접두어(`E2E-`)를 쓰고, 기존 DEV 데이터를 지우거나 덮어쓰지 않는다. 정리는 `workers/scripts/e2e-data-cleanup.mjs`·`e2e-plan-cleanup.mjs`(먼저 `status`).
9. 실행 기록이 확인되지 않으면 성공·실패를 추측하지 말고 "미확인"으로 보고한다.
10. 계산은 `mb_core` 엔진 하나로 한다. 화면마다 계산을 따로 만들지 않는다(대시보드·투자 분석·월간 계획 값이 같아야 한다).

## 보고 방식

사용자는 한국어로 지시하고, 단계별 지시서마다 **최종 보고 항목과 순서**를 정해 준다. 그 순서대로 보고하고, 승인이 필요한 일은 실행하지 않고 "승인 대기"로 분리한다.
