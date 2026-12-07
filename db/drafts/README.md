# db/drafts — 승인 전 마이그레이션 초안

여기에 있는 SQL은 **적용 대상이 아니다.** `Migrator`와 통합 테스트는 `db/migrations/`만 읽는다.

승인되면 다음 순서로 적용한다.
1. 파일을 `db/migrations/`로 옮긴다(번호 유지).
2. 영향받는 테스트 기대값을 고친다(파일 머리 주석의 "테스트" 항목).
3. `dart test`(임시 스키마)를 통과시킨다.
4. `dart run mb_db:db migrate --env dev`로 적용한다.

| 파일 | 내용 | 상태 |
|---|---|---|
| `0007_public_instruments.sql` | 공용 종목·시세 표, `asset.instrument_id`, 수집 출처 6개, `ingest_log` 실행 중복 방지 색인, 권한(`mb_api` 읽기·`mb_ingest` 쓰기) | **2026-12-01 `db/migrations/`로 이동, 개발 DB 적용 완료**(이 폴더에는 남은 초안 없음) |
