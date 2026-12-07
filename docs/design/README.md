# 개인 투자 포트폴리오 매니저 — 설계 문서

작성일: 2026-11-25 · 상태: **설계 초안, 사용자 검토 대기**(구현·가입·결제 없음)

| # | 문서 | 내용 |
|---|---|---|
| 1 | [01-prd.md](01-prd.md) | 요구사항 명세, 불가능·비효율 항목과 대안 |
| 2 | [02-architecture.md](02-architecture.md) | 시스템 구조, 백엔드 후보 |
| 3 | [03-database.md](03-database.md) | 테이블 설계·관계도 |
| 4 | [04-data-apis.md](04-data-apis.md) | 금융 데이터 API 비교·추천 조합 |
| 5 | [05-performance-calculation.md](05-performance-calculation.md) | 원가·손익·TWR·XIRR·환율 효과 계산 정의 |
| 6 | [06-ai-and-allocation.md](06-ai-and-allocation.md) | AI 분석·검증, 월간 배분 알고리즘 |
| 7 | [07-screens-and-flows.md](07-screens-and-flows.md) | 화면 구성·사용자 흐름 |
| 8 | [08-cost.md](08-cost.md) | 운영비·무료 사용량·과금 위험 |
| 9 | [09-roadmap.md](09-roadmap.md) | 단계별 계획, **결정할 것** |

## 확정된 결정(2026-11-26, 개발 착수 지시서)

아래 문서의 후보 비교보다 이 결정이 우선한다.

| 항목 | 결정 |
|---|---|
| 앱 이름 | 나만의 버핏 / My Buffett, 슬로건 Think Long. Invest Wisely. |
| DB | **Neon PostgreSQL Free** — 앱은 Neon Auth + Data API(RLS), 마이그레이션·배치는 직접 연결 |
| 앱 | Flutter(웹·모바일) |
| 계산 | Dart 자체 엔진 |
| 수집 | GitHub Actions |
| 초기 AI | Claude Code |
| 유료 API·결제 수단 | 사전 승인 없이 사용·등록하지 않음 |
