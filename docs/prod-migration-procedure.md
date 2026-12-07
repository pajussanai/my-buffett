# 운영 DB 마이그레이션 절차(승인 필수)

작성일: 2026-11-26 · 원칙: **개발 DB 검증이 끝나도 운영(main)에는 자동으로 적용하지 않는다.** 아래 보고를 사용자에게 보내고 승인을 받은 뒤에만 적용한다.

## 현재 코드 상태
- 운영에 자동으로 마이그레이션하는 장치(CI, 배포 스크립트)는 **없다.**
- `dart run mb_db:db migrate --env prod`는 승인 코드(`--approve`)와 백업(`--backup`)이 있어야 적용된다(`prod_gate.dart`). 결과는 `db/applied/prod.jsonl`에 기록된다.
- `db status`와 `migrate --env prod` 미리보기(승인 전)는 읽기 전용이다. 추적 표가 없으면 적용 0건으로 보고, 표는 실제 적용에서만 만든다(2026-12-02 보완).
- 운영 읽기 전용 점검: `dart run packages/mb_db/tool/prod_preflight.dart`, 개발·운영 스키마 비교: `tool/schema_report.dart --env dev|prod [--confirm-prod]`.

## 절차
1. **개발 검증**: 개발 DB에 적용, `dart test`(DB 통합) 통과, 앱 동작 확인.
2. **운영 상태 조회(읽기만)**: `dart run mb_db:db status --env prod` → 대기 중인 마이그레이션 번호 목록.
3. **보고서 작성 → 사용자에게 보냄**
   - 적용할 파일과 각 파일의 SHA-256(코드가 기록하는 체크섬)
   - 바뀌는 것: 새 표·열·제약·트리거·정책 목록
   - **위험 작업 표시**: `drop`, `alter ... type`, `delete`, `update`(데이터 변경), 기존 데이터가 새 제약을 어기는지(사전 점검 SQL 결과)
   - 예상 잠금·소요 시간(데이터가 작아 대부분 1초 미만이지만 표마다 행 수 기재)
   - 되돌리는 방법(아래 백업)
4. **백업 준비(보고서에 가능 여부를 함께 적음)**
   | 방법 | Free 가능 여부(공식 문서) | 비고 |
   |---|---|---|
   | 수동 스냅샷 | 가능, **1개까지** (콘솔 "Create snapshot" 또는 `neon snapshots create --branch main`) | 기존 스냅샷이 있으면 교체해야 함. 저장 요금이 Free에 붙는지 미확인 → billing-safety.md 확인 후 |
   | 시점 복원 | 기록 6시간(1GB). Free에서 "instant restore" 가능 여부는 문서끼리 어긋남 → 콘솔에서 확인 | 적용 직후 문제를 발견해야 쓸 수 있음 |
   | `pg_dump` | 가능 | **클라이언트 버전을 서버(Neon 기본 Postgres 18)와 맞춰야 함.** 지금 PC의 시험용 pg_dump는 16이라 그대로는 못 씀 → Postgres 18 클라이언트 도구 필요 |
5. **승인 대기**: 사용자가 보고서의 파일 목록·체크섬을 보고 승인.
6. **적용**: 백업 확인 → `migrate --env prod` → `status --env prod`로 전부 "적용" 확인 → 간단한 조회 점검.
7. **결과 보고**: 적용 시각, 적용 버전, 점검 결과. 문제가 있으면 백업으로 되돌릴지 사용자와 결정.
