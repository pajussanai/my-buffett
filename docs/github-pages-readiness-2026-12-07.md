# GitHub Pages 우선 구축 · Production 연동 준비 (2026-12-07)

## 1. 결론

- **GitHub Pages 배포 준비(코드·CI)는 끝났고, 실제 커밋·푸시·Pages 배포는 막혀 있다.**
  이 폴더는 Git 저장소가 아니다. 원격(GitHub 저장소), Git 사용자 정보, GitHub 인증(gh·자격 증명)도 없다.
  저장소 이름을 추측해 만들지 않았다. 사용자 작업은 §8에 있다.
- 환경은 세 개로 나눴다. 로컬 DEV, GitHub Pages 검증, 향후 정식 배포.
  Firebase·API 값은 소스에 적지 않고 `env/app.<환경>.json` → `--dart-define-from-file` 로만 넣는다.
- 운영 API Worker 설정을 따로 준비했다(`workers/wrangler.prod.jsonc`). 배포와 Secret 등록은 하지 않았다.
- 0008은 정적 검토만 했다. SQL 실행 검증은 **미완료**다. 안전한 로컬 PostgreSQL이 없다.
- 수집 12-05 KR 실패의 원인 범위를 좁혔다. 12-08 실행은 아직 일어나지 않아 판정하지 않았다.

## 2. 환경 분리

| 구분 | 환경 파일 | APP_ENV | APP_DEPLOY | Firebase | API_BASE_URL | 화면 표시 |
|---|---|---|---|---|---|---|
| 로컬 DEV | `env/app.dev.json` | dev | local | my-buffett-dev | `http://127.0.0.1:8787` | "개발 환경" 배지 |
| GitHub Pages 검증 | `env/app.pages.json` | prod | github-pages | my-buffett-prod | (비어 있음, API 배포 전) | "검증 환경" 배지, 설정 › 배포 위치 "GitHub Pages 검증" |
| 정식 배포(미정) | `env/app.prod.json` | prod | production | my-buffett-prod | (비어 있음) | 배지 없음 |

- 환경 파일에는 **공개값만** 둔다. 앱 번들은 누구나 열어 볼 수 있다. 값은 Firebase Web 설정과 API 주소다.
  비밀번호·DB 주소·UID·Secret은 없다. `test/env_config_test.dart` 가 이를 확인한다.
- `lib/firebase_options.dart`·`lib/app/config.dart` 에는 프로젝트 ID·키 값이 없다. `String.fromEnvironment` 만 읽는다.
  값이 비었거나 형식이 틀리면 앱은 "실행 환경 설정 오류" 화면을 보여 준다. 화면에는 키 이름만 나오고 값은 나오지 않는다.
  다른 환경으로 대신 붙지 않는다.
- Pages 번들에는 운영 Firebase 프로젝트만 들어간다. DEV 프로젝트 문자열이 없음을 빌드 검사로 확인했다.
  DEV 번들도 반대로 같은 방식으로 확인했다.
- **Pages에서 지금 되는 것:** 운영 Firebase 로그인 화면, 그리고 "서버 연결 전" 빈 화면.
  API가 없으므로 데이터를 읽거나 쓰지 않는다. 가짜 데이터도 없다.
- Firebase 승인된 도메인 목록은 OAuth 리디렉션·팝업과 이메일 링크에 적용된다. 이 앱은 이메일/비밀번호 로그인이라 목록과 무관하게 동작할 수 있다.
  그래도 운영 도메인 관리를 위해 Pages 도메인을 추가한다(§8 ⑤). 실제 동작은 Pages 배포 뒤에 확인해야 하며, **아직 미확인**이다.

## 3. GitHub Actions (`.github/workflows/pages.yml`)

```
check ──(성공 시)──▶ build ──(main 브랜치 push·수동 실행일 때만)──▶ deploy
```

| 작업 | 내용 | 권한 |
|---|---|---|
| check | 추적 파일 비밀값 검사(`tool/check-repo-secrets.mjs`)<br>`flutter analyze` / `flutter test`<br>mb_core `dart test`<br>mb_db `dart analyze` + DB 없는 0008 대조 시험<br>Worker `npm ci` / `tsc --noEmit` / `vitest run`(외부 연결 시험 제외) | contents: read |
| build | base href를 **실행 중인 저장소 이름**(`GITHUB_REPOSITORY`)에서 계산한다. `<owner>.github.io` 저장소면 `/`, 아니면 `/<저장소>/`<br>`flutter build web --release --dart-define-from-file=env/app.pages.json`<br>`tool/check-web-build.mjs` 로 확인하는 것: base href, 상대 경로, 폰트·매니페스트, 운영 프로젝트 포함·DEV 프로젝트 없음, 비밀값 형식, 하위 경로 로컬 HTTP 200<br>아티팩트 업로드(main만) | contents: read |
| deploy | `actions/deploy-pages@v4`, 환경 `github-pages` | pages: write, id-token: write (이 작업만) |

- 어느 단계든 실패하면 다음 작업이 실행되지 않는다(`needs`). 풀 리퀘스트는 build까지만 하고 배포하지 않는다.
- GitHub Secrets가 필요 없다. 빌드 값이 모두 공개값이다.
- `actions/checkout` 은 `persist-credentials: false` 로 쓴다.
- 동시 실행: 같은 ref 기준이다. main 배포는 중간에 취소하지 않는다.
- URL은 Flutter 기본 hash 방식(`/#/…`)이다. 그래서 Pages에서 새로고침해도 404가 나지 않는다. 404.html 우회가 필요 없다.
- CanvasKit은 gstatic CDN에서 받는다(Flutter 기본). 빌드 검사가 외부 주소로 따로 보고한다.
- 로컬 확인:
  - YAML 구문은 Dart `package:yaml` 로 파싱해 확인했다. jobs 3개, needs, 권한, deploy 조건이 맞다.
  - 실제 Actions 실행은 저장소가 없어 **미확인**이다.

## 4. 운영 API Worker 설정 (`workers/wrangler.prod.jsonc`, 배포 안 함)

- 개발 설정 `wrangler.jsonc`(my-buffett-dev, `workers_dev: false`)는 바꾸지 않았다.
- 운영 설정:
  - `FIREBASE_PROJECT_ID=my-buffett-prod`.
  - `ALLOWED_ORIGINS=""`: Pages 출처가 확정된 뒤 넣는다. 비어 있으면 CORS 헤더가 없어 브라우저 호출이 막힌다. 안전한 기본값이다.
  - `workers_dev: true`, `preview_urls: false`, 관측 꺼짐, Cron 없음.
- `workers_dev: true` 로 둔 이유: 브라우저가 호출하려면 공개 주소가 필요하다. 도메인을 고르지 않고 쓸 수 있는 무료 주소는 이것뿐이다.
  주소는 `my-buffett-api.<계정 하위 도메인>.workers.dev` 형식이다. 실제 주소는 배포 결과로만 확정한다.
  정식 도메인을 정하면 이 값을 끄고 `routes` 로 바꾼다.
- CORS `"*"` 는 두 겹으로 막혀 있다.
  - 코드: `parseOrigins` 는 `https?://호스트[:포트]` 형식만 받는다.
  - 시험: `workers/test/wrangler-prod.test.ts`.
- `npx wrangler deploy --dry-run -c wrangler.prod.jsonc` 로 번들(305.84 KiB)과 바인딩 2개만 확인했다. 업로드는 없었다.

### 4.1 운영 Secret (등록하지 않음)

| 이름 | 값의 출처 | 형식 확인 |
|---|---|---|
| `DATABASE_URL_API` | 운영 Neon, `mb_api` 역할. 주소: 운영 소유자 연결의 호스트·DB. 비밀번호: 2026-12-07 설정한 `mb_api` 비밀번호(사용자 보관) | `postgres(ql)://` 로 시작. 아니면 API가 500 `server_misconfigured` 로 실패(안전) |
| `ALLOWED_UIDS` | 운영 Firebase(my-buffett-prod) 허용 UID, 쉼표 구분. DB `app_user` 에 등록된 UID와 같아야 함 | 공백 없는 ASCII. BOM이 붙으면 첫 UID가 거부됨 |

**BOM 없이 등록하는 방법** (12-04 수집 Worker 사고와 같은 원인을 피한다):

- PowerShell 파이프(`"값" | npx wrangler secret put …`)를 **쓰지 않는다.** UTF-8 BOM이 붙는다.
- 권장: Node `spawnSync` 로 값을 바이트 그대로 표준입력에 넘긴다. 값은 화면·명령행 인자·파일 기록에 남기지 않는다.
  ```js
  // 예: 값은 git 에 없는 로컬 파일이나 프롬프트에서 읽는다
  spawnSync('npx', ['wrangler', 'secret', 'put', 'DATABASE_URL_API', '-c', 'wrangler.prod.jsonc'],
            { input: Buffer.from(value, 'utf8'), stdio: ['pipe', 'inherit', 'inherit'], shell: true });
  ```
  넣기 전에 `value.charCodeAt(0) !== 0xFEFF` 와 ASCII 여부를 확인한다.
- Git Bash라면 `printf '%s' "$VAL" | npx wrangler secret put … -c wrangler.prod.jsonc` 도 된다. printf는 BOM·줄바꿈을 붙이지 않는다.
- 순서:
  1. Worker 최초 배포. Secret이 없으면 모든 인증 API가 500으로 막힌다.
  2. Secret 2개 등록.
  3. `wrangler secret list -c wrangler.prod.jsonc` 로 이름만 확인한다.
  4. 운영 계정으로 로그인해 확인한다.

## 5. Migration 0008 (`db/drafts/0008_mb_api_least_privilege.sql`, 미적용·미이동)

**정적 검토 결과:**
- 대상 표 목록 26개를 0001~0007 이 만드는 표 25개 + `schema_migrations`(Migrator가 만든다)와 대조했다. 빠지거나 남는 표가 없다.
  자체 검증 루프는 스키마의 모든 표를 목표와 비교하므로, 목록이 빠지면 바로 예외가 난다.
- 0005·0007 의 실제 GRANT 문과 대조했다. 0008 은 줄이기만 한다.
  - 줄이는 것: 사용하지 않는 표 10개 전부 회수, `txn_revision` SELECT 회수, 일부 UPDATE·DELETE 회수.
  - 새로 주는 권한은 없다.
  - 시퀀스 USAGE·함수 EXECUTE·RLS·정책은 건드리지 않는다.
- 2026-12-07 운영 DB에 직접 적용한 권한과 같은 목표다. 운영 API SQL 51개를 mb_api 로 READ ONLY EXPLAIN 해 권한 오류 0을 확인했다.

**SQL 실행 검증: 미완료.**
- 로컬 PostgreSQL·WSL 배포판이 없다.
- 개발 Neon 임시 스키마 실행은 이번 작업의 안전 기준 밖이라 하지 않았다.

**보안 시험 준비(소스 수준):** `packages/mb_db/test/security_test.dart`
- `api0008Target` 표를 추가했다. SQL `target` 과 같음을 DB 없는 시험으로 확인한다. 이 시험은 CI에서도 돈다.
- `has0008()` 은 0008 이 `db/migrations` 에 있는지 본다. **지금은 없으므로 기존 문장과 기대값이 그대로 실행된다.**
- 0008 을 옮기면 자동으로 다음을 기대한다.
  - 권한 표 = 목표 표.
  - "실제 CRUD" 는 읽을 수 있는 표만 조회한다. 회수 표는 42501 이다.
  - `txn_revision` 은 mb_api 읽기 42501, 확인은 소유자로 한다.
- 0008 이전 경로에도 권한 문자열 비교를 하나 더했다(18개 SIUD, txn SIU, txn_revision SI).
  0005 GRANT 문과 일치함을 확인했지만, **DB 시험은 이번에 실행하지 않았다.**
- `dart analyze` 는 문제 없음이다.

## 6. 수집 안정성 (읽기 전용 확인, 변경 없음)

**12-05 14:00 KR 실패 추가 근거:**
- `ingest_log` id가 연속이다. 8(12-05 09:10 crypto) 다음이 9(12-06 07:30 fx)다.
  PostgreSQL 시퀀스는 롤백돼도 값을 소비한다. 따라서 실패한 실행은 **`startRun` INSERT가 DB에 도달하기 전에 끝났다.**
- 코드 경로:
  - 키가 없으면 예외 없이 `skipped` 를 반환한다.
  - `runJob` 은 잠금 트랜잭션(`expireStale` + `startRun`)에서 23505 가 아닌 오류를 그대로 다시 던진다.
  - 그러면 `scheduledRun` 이 실패하고, Cloudflare에 `scriptThrewException` 으로 남는다.
  - CPU 2.7ms(정상 실행 9~14ms)와도 맞는다.
  - **가장 유력한 원인은 Neon HTTP 요청 실패(일시적 네트워크·컴퓨트 오류)다.** 로그가 꺼져 있어 오류 문구는 확인할 수 없다.
- 결과: KR 12-04 종가가 없다. 다음 KR 실행이 이 날짜를 채우는지는 일별 모드 설계에 달렸다.
  일별 모드는 백필하지 않으므로 빈 날짜로 남을 수 있다. 12-08 14:00 실행 뒤 확인한다.

**12-08:** 아직 실행 전이다(지금은 12-07 월요일 오전, 다음 Cron은 12-08 07:30 fx). 판정하지 않았다. 수동 실행도 하지 않았다.

**제안(적용하지 않음):**

1. **기록 전 실패 감지**
   - `scheduledRun` 을 try/catch 로 감싼다. 실패 시 오류 종류만 남긴다. 주소·키는 남기지 않는다.
   - 그다음 같은 오류로 실패 기록을 시도한다. DB가 응답하지 않으면 기록도 실패하므로 아래 2·3이 필요하다.
2. **잠금 트랜잭션 재시도:** 23505 가 아닌 네트워크 오류에 한해 1~2회, 짧은 대기로 재시도한다. 외부 공급자 호출은 아직 하지 않은 시점이라 중복 호출 위험이 없다.
3. **빠진 실행 감지:**
   - 다음 실행 시작 때 직전 예정 시각(작업 표 기준)의 `ingest_log` 가 없으면 `missed` 행을 남긴다.
   - 또는 PC 관리 스크립트 `status` 가 예정 대비 누락을 표시하게 한다.
   - 앱 대시보드의 데이터 기준일 표시는 이미 있다.
4. **관측:**
   - Workers Logs를 수집 Worker에만 켜는 방안을 검토한다. 무료 플랜 포함 범위(일일 이벤트 한도·보존 기간)는 켜기 전에 확인한다.
   - 이번에는 지시대로 켜지 않았다.
5. **CPU:**
   - 무료 플랜 기준 10ms를 8회 중 5회 넘었다. 지금까지 실패는 없지만 여유가 없다.
   - 후보: 응답 파싱·검증 경량화(필요한 필드만), DB 트랜잭션 병합으로 왕복 수 줄이기, 실행당 대상 수 축소(10 → 5).
   - 변경 후 같은 GraphQL 지표로 비교한다.

## 7. 앱 기능 점검 (구현 / 미구현 구분)

| 메뉴 | 상태 | 데이터 |
|---|---|---|
| 로그인·로그아웃·세션 폐기 | 구현 | Firebase(환경별) |
| 대시보드(평가액·데이터 기준일) | 구현 | API(실데이터) |
| 포트폴리오(계좌·자산·종목 연결·자산 상세) | 구현 | API |
| 거래 내역(입력·수정·삭제 표시·이력) | 구현 | API |
| 성과 분석(7-1) | 구현 | API(시세·환율 이력) |
| 월간 계획·투자 설정(7-2: 월급·예산·목표 비중·위험·승인·실행) | 구현 | API |
| **투자 분석** | **미구현**: "준비 중" 안내 화면만 있음 | 없음 |
| 설정 › 월급과 투자 예산 카드 | **미연결**: 고정 "미설정" 표시이고 안내 문구가 낡음("Phase 3에서 연결"). 실제 입력은 월간 계획 › 투자 설정에 있음 | 없음 |

- 모의(가짜) 데이터는 앱 코드에 없다. API 주소가 비어 있으면(Pages) 저장소 객체를 만들지 않는다. 각 화면은 "서버 연결 전" 빈 상태를 보여 준다.
- 위 "구현"은 DEV 환경에서 시험과 e2e로 확인된 기능이다. **운영(Pages)에서는 API 배포 전이라 어느 데이터 기능도 아직 동작하지 않는다.**

## 8. 사용자 작업 (순서대로)

1. GitHub 저장소를 만든다(공개 여부 선택).
   - 저장소 이름이 Pages 주소를 정한다.
     - `<owner>.github.io` 이면 `https://<owner>.github.io/`
     - 그 외에는 `https://<owner>.github.io/<저장소>/`
   - GitHub Free에서 비공개 저장소는 Pages를 쓸 수 없다. 공개 저장소로 하거나 유료 플랜이 필요하다.
     **유료 전환은 하지 않는다**는 원칙대로라면 공개 저장소다. 공개해도 되는 파일만 추적되는지는 비밀값 검사(§9)로 확인했다.
2. 이 폴더에서 Git 사용자 정보(`git config user.name`·`user.email`)를 정하고 GitHub 인증을 한다. `gh auth login` 또는 자격 증명 관리자를 쓴다.
3. 이 단계를 알려 주면 `git init` → `main` 커밋 → 원격 추가 → 푸시를 진행한다. 커밋 전에 `node tool/check-repo-secrets.mjs` 를 다시 돌린다.
4. 저장소 Settings → Pages → Source = **GitHub Actions**. 그 뒤 main 푸시 하나로 check → build → deploy 가 돈다.
5. Pages 출처(`https://<owner>.github.io`)가 확정되면 다음을 한다.
   - Firebase 운영 프로젝트 › Authentication › Settings › 승인된 도메인에 `<owner>.github.io` 를 추가한다.
   - `workers/wrangler.prod.jsonc` 의 `ALLOWED_ORIGINS` 에 출처를 넣는다(경로 없이).
6. (승인 시) 운영 API Worker 배포 → Secret 2개 등록(§4.1). 그다음:
   - `env/app.pages.json` 의 `API_BASE_URL` 에 배포된 `workers.dev` 주소를 넣는다.
   - main 푸시로 Pages를 다시 배포한다.

## 9. 시험

| 명령 | 결과 |
|---|---|
| `flutter analyze` | 문제 없음 |
| `flutter test` | 68 통과 |
| `cd packages/mb_core && dart test` | 39 통과 |
| `cd packages/mb_db && dart analyze` | 문제 없음 |
| `dart test test/security_test.dart --plain-name "0008 목표 권한 표"` | 1 통과(DB 없음) |
| `cd workers && npx tsc --noEmit -p .` | 오류 0 |
| `cd workers && npx vitest run` | 13 파일, 186 통과(외부 연결 시험은 설정상 제외) |
| `flutter build web --release --dart-define-from-file=env/app.pages.json --base-href /subpath-check/` + `node tool/check-web-build.mjs … --project my-buffett-prod --forbid-project my-buffett-dev` | 통과(참조 7, 폰트 1, HTTP 200 14) |
| `node tool/check-repo-secrets.mjs --git-dir <임시>` | 추적 대상 261, 내용 검사 233, 로컬 실제 값 대조 7, 통과 |
| `npx wrangler deploy --dry-run -c wrangler.prod.jsonc` | 번들 성공, 업로드 없음 |
| `security_test.dart` DB 시험, mb_db 통합 시험, 실제 연결 시험 | **실행 안 함**(DB 필요) |

참고: 로컬 `build/web` 에 예전 빌드가 일부만 남아 있어 첫 검사가 실패했다(manifest 없음). `build/web` 을 지우고 다시 빌드하니 통과했다. CI는 매번 깨끗한 체크아웃이라 해당 없다.

## 10. 향후 정식 배포 구조 (지금 고르지 않음)

| 항목 | GitHub Pages 검증 | 정식 배포(향후) |
|---|---|---|
| 앱 주소 | `https://<owner>.github.io[/<저장소>]/` | 정식 호스팅·도메인(미정) |
| 빌드 | `--dart-define-from-file=env/app.pages.json --base-href <저장소 경로>` | `env/app.prod.json`, base href = 호스팅 경로(보통 `/`) |
| Firebase | my-buffett-prod, 승인된 도메인 `<owner>.github.io` | 같은 프로젝트에 정식 도메인 추가. 검증이 끝나면 `github.io` 제거 검토 |
| API | `my-buffett-api` (`wrangler.prod.jsonc`, workers.dev) | 같은 Worker에 정식 API 도메인(`routes`), `workers_dev: false` |
| CORS | `ALLOWED_ORIGINS=https://<owner>.github.io` | 정식 앱 출처 추가 → 검증 출처 제거 |
| `API_BASE_URL` | workers.dev 주소 | 정식 API 주소 |
| 배지 | "검증 환경" | 없음 |

**정식 전환 때 바꿀 곳:**
- `env/app.prod.json` (`API_BASE_URL`)
- Firebase 승인된 도메인
- `wrangler.prod.jsonc` (`ALLOWED_ORIGINS`, `routes`, `workers_dev`)
- 호스팅 배포 작업. 같은 check 작업을 재사용하고, build의 환경 파일과 base href만 바꾼다.

**보안 점검표(전환 전):**
- CORS 정확한 출처만, `*` 없음.
- 앱 번들에 DB 주소·Secret 없음(빌드 검사).
- DEV 프로젝트 문자열 없음.
- `ALLOWED_UIDS` 와 DB `app_user` 가 일치함.
- `mb_api` 최소 권한(0008).
- Secret BOM 없음.
- 관리자 경로(`/admin`)는 수집 Worker에만 있고 공개 주소가 없음.
- Firebase 승인된 도메인에 불필요한 도메인이 없음.

## 11. 운영 변경

이번 작업에서 운영(Firebase·Neon·Cloudflare·GitHub) 설정·데이터·권한은 **바꾸지 않았다.**
- Worker 배포·Secret 등록·수동 실행·외부 API 호출을 하지 않았다.
- 0008 은 적용하지 않았고 이동하지도 않았다.
- 새 DB·브랜치·유료 자원을 만들지 않았다.
- `wrangler --dry-run` 은 로컬 번들만 만든다.
