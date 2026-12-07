# 무료 사용 확인 절차(유료 전환 방지)

작성일: 2026-11-26 · 원칙: **유료 플랜 변경·결제 수단 등록·선불 크레딧 구매를 하지 않는다.** 이 절차는 확인만 한다.

## 1. Neon

| 확인 | 위치 | 정상 상태 |
|---|---|---|
| 현재 플랜 | 콘솔 오른쪽 위 프로필 메뉴 → 조직 선택 → **Billing** → Billing summary | **Free** |
| 결제 수단 | 같은 Billing 화면 | **등록된 카드 없음** |
| 플랜 단위 | 플랜은 **조직(organization) 단위**. 나만의 버핏 프로젝트가 든 조직을 확인 | 그 조직이 Free |
| AI Gateway 크레딧 | Billing 화면 | 구매 내역 없음(Free에서도 카드를 넣고 직접 사면 결제됨 → 사지 않음) |
| 사용량 | 프로젝트 → Usage / Billing의 사용량 | 이번 달 CU-시간이 100에 가까우면 알림(§3) |

근거(Neon 공식 문서, 2026-11-26 확인)
- "On the Free plan, there is no monthly cost", 가입에 카드 불필요 — https://neon.com/docs/introduction/plans , https://neon.com/pricing
- 한도를 넘으면 **요금이 아니라 제한**: CU-시간·전송량 초과 → 다음 달까지 컴퓨트 중지, 저장 공간 초과 → 쓰기 실패. "None of these limits delete your data." — plans 문서
- 돈이 나갈 수 있는 경로는 **사용자가 직접** ① Billing → Change plan으로 유료 플랜 변경, ② 카드를 넣고 AI Gateway 선불 크레딧 구매 — 둘 다 하지 않는다. 자동 업그레이드 규정은 문서에서 찾지 못했다(없다는 문장도 없음 → 콘솔에서 확인).
- 미확인: 수동 스냅샷 저장 요금($0.09/GB-월)이 Free에도 붙는지. 카드가 없으면 청구될 수 없지만, 스냅샷을 만들기 전에 Billing 화면 표시를 확인한다.

## 2. 함께 쓰는 다른 서비스

| 서비스 | 확인 위치 | 정상 상태 |
|---|---|---|
| GitHub(Actions, Pages) | Settings → Billing and plans → Payment information | 결제 수단 없음 → Actions 무료 사용량을 넘으면 **차단만** 됨 |
| 시세·데이터 API(Phase 5) | 각 서비스 계정의 요금제 화면 | 무료 키, 카드 없음 |
| AI | Claude Code(기존 구독) 사용, 별도 API 키 없음 | 유료 API 키를 만들지 않음 |

## 3. 정기 점검(매월 1일 + 개발이 몰리는 주)

1. Neon Billing에서 플랜 = Free, 카드 없음.
2. Neon 이번 달 CU-시간: **50 이상이면 원인 확인**(열린 트랜잭션, 개발 브랜치 장시간 사용), **80 이상이면 개발용 DB 사용을 멈춤**(운영 앱·수집이 같은 한도를 쓰는 동안 — 사용량 재산정 문서 참고).
3. GitHub 결제 수단 없음.
4. 결과를 한 줄로 기록(날짜, 플랜, CU-시간, 이상 여부).

## 4. 하지 말 것
- "Upgrade", "Change plan", "Add payment method", "Buy credits" 버튼을 누르지 않는다.
- 한도 경고가 나와도 업그레이드로 해결하지 않는다. 사용량 원인을 줄이거나 다음 달까지 기다린다. 필요하면 사용자 승인을 받는다.
