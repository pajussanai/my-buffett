# 08. 예상 운영비와 무료 사용량 비교

작성일: 2026-11-25 · 조사 기준: 각 서비스 공식 가격 페이지(2026-11-25). 미확인 표시는 구현 전 재확인.

## 1. 결론

| 구성 | 월 비용 | 카드 |
|---|---|---|
| 앱 호스팅, DB, 일일 수집, 시세·환율·지표 API | **0원** | 불필요 |
| AI 의견(월 1~5회) — 선택 | **0원**(Claude Code로 실행) 또는 **월 약 $0.1~1.5**(유료 API 선불) | 유료 API는 필요 |

AI를 빼면 전체가 무료로 돌아간다. AI는 유료 API를 쓰더라도 **소액 선불 충전 + 자동 충전 끔**으로 상한을 고정할 수 있다.

## 2. DB·백엔드

| 서비스 | 무료 한도 | 초과 시 | 카드 | 주의점 | 출처 |
|---|---|---|---|---|---|
| Supabase Free | **활성 프로젝트 2개(소유·관리하는 모든 조직 합산)**, DB 500MB | 과금 없음, 제한·일시정지 | 미확인 | **기존 2개 프로젝트가 있으면 세 번째 불가 가능성 높음.** 1주일 DB 활동 없으면 일시정지 | [가격](https://supabase.com/pricing), [FAQ](https://supabase.com/docs/guides/platform/billing-faq), [일시정지](https://supabase.com/docs/guides/platform/free-project-pausing) |
| **Firebase Spark** | Firestore 1GiB, 하루 읽기 5만·쓰기 2만, Auth 무료 | 과금 계정이 없어 과금 불가 구조 | **불필요**(확인) | 서버 함수(Cloud Functions) 사용 불가 → 배치는 GitHub Actions | [가격](https://firebase.google.com/pricing) |
| Neon Free | 프로젝트당 1GB, 월 100 CU-시간 | 정지(과금 없음) | 불필요(확인) | 로그인·접근 제어 직접 구현 | [가격](https://neon.com/pricing) |
| Cloudflare D1 + Workers | 하루 읽기 500만·쓰기 10만, 함수 CPU 10ms | 오류 반환(과금 없음) | 미확인 | 로그인 직접 구현 | [D1](https://developers.cloudflare.com/d1/platform/pricing/) |
| Turso | 5GB | 미확인 | 불필요 | 로그인·접근 제어 없음 | [가격](https://turso.tech/pricing) |
| Appwrite Cloud | 프로젝트 2개 | 동결 | 미확인 | 7일 무활동 시 일시정지(2차) | [가격](https://appwrite.io/pricing) |

데이터 크기는 수십 MB(03 문서) → 어느 것이든 용량 문제 없음. 결정 기준은 **로그인·보안을 직접 만들어야 하느냐**와 **자리(프로젝트 수)**.

## 3. 일일 수집(스케줄러)

| 서비스 | 무료 | 초과 시 | 주의점 | 출처 |
|---|---|---|---|---|
| **GitHub Actions(비공개 저장소)** | 월 $12 상당 포함(리눅스 약 2,000분 환산) | **결제 수단이 없으면 차단**(과금 없음) | 정시 지연·누락 가능 → 정시를 피하고 누락일 채우기. 우리 사용량 월 30~60분 | [과금](https://docs.github.com/en/billing/concepts/product-billing/github-actions), [예약 실행](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows) |
| GitHub Actions(공개 저장소) | 무료 | — | 60일 무활동 시 예약 실행 자동 꺼짐 | 위와 같음 |
| Supabase Cron | 함수 월 50만 회 | — | Supabase 자리가 있을 때만 | [cron](https://supabase.com/docs/guides/cron) |

## 4. 호스팅

| 서비스 | 무료 | 주의점 | 출처 |
|---|---|---|---|
| **GitHub Pages** | 사이트 1GB, 월 100GB | 무료 계정은 **공개 저장소만**. 앱 코드는 공개돼도 됨(키·데이터 없음) | [한도](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits) |
| Cloudflare Pages | 월 빌드 500회 | 비공개 저장소 배포 가능 여부 미확인 | [한도](https://developers.cloudflare.com/pages/platform/limits/) |
| Vercel Hobby | 월 100GB | 비상업, Hobby 콘텐츠 AI 학습 이용 약관 → 사용 안 함 | [Hobby](https://vercel.com/docs/plans/hobby) |

## 5. 시세·데이터 API

04 문서 추천 조합 전부 무료(키 발급만). 하루 호출 100건 이하로 각 한도의 1~10%.

## 6. AI(LLM)

### 무료 등급은 쓰지 않는다
Gemini 무료 등급 약관: 입력·출력을 제품 개선에 쓰고 **사람이 읽을 수 있으며, 민감·개인 정보를 넣지 말라**고 명시([약관](https://aistudio.google.com/docs/terms)). 보유 자산·거래는 개인 금융 정보이므로 부적합. (버터풀에서 쓰는 무료 키와도 섞지 않는다.)

### 비용(월 5회 × 입력 5만·출력 5천 토큰 가정)
| 모델 | 1M 토큰당 입력/출력 | 월 비용 | 학습 이용 | 출처 |
|---|---|---|---|---|
| Claude Sonnet 5.5 | $2 / $10 | 약 $0.75 | 기본적으로 학습에 안 씀 | [가격](https://platform.claude.com/docs/en/about-claude/pricing), [개인정보](https://privacy.claude.com/en/articles/7996868-is-my-data-used-for-model-training) |
| Claude Opus 5.5 | $4 / $20 | 약 $1.50 | 〃 | 〃 |
| Claude Haiku 5.5 | $0.10 / $0.50 | 약 $0.04 | 〃 | 〃 |
| Gemini 3.8 Flash(유료) | $0.75 / $3.75 (2027-01부터 2배) | 약 $0.28 | 유료 등급은 학습에 안 씀 | [가격](https://aistudio.google.com/docs/pricing) |
| Gemini 3.1 Pro Preview | $2 / $12 | 약 $0.80 | 〃 | 〃 |
| OpenAI gpt-5.6-terra | $2 / $12 | 약 $0.80 | opt-in 안 하면 안 씀 | [가격](https://developers.openai.com/api/docs/pricing) |

추론(thinking) 토큰까지 치면 1.5~3배가 될 수 있지만, 어느 경우든 **월 $5를 넘기 어렵다.**

### 지출 상한을 지키는 방법
| 서비스 | 방식 |
|---|---|
| Claude API | 선불 크레딧, 잔액 0이면 중단. 자동 충전은 켤 때만. 월 지출 상한 설정 가능 |
| Gemini 유료 | 신규는 선불이 기본(최소 $5). 프로젝트 지출 상한은 실험적·약 10분 지연 |
| OpenAI | 선불(최소 $5), **자동 충전이 기본으로 켜져 있으니 반드시 끔** |

### 추천
1. **3단계(AI 도입) 초기에는 사용자의 Claude Code로 월 1회 실행**: 배치가 만든 근거 묶음 파일을 Claude Code가 읽고 정해진 JSON으로 의견을 쓰면, 앱이 가져와 같은 검증을 거친다. 추가 비용·카드 없음.
2. 앱 안에서 버튼 하나로 끝내고 싶어지면 **Claude Sonnet 5.5 API에 $5 선불(자동 충전 끔)** → 월 $1 안팎이면 수개월 사용. 결제 수단 등록은 그때 사용자 승인 후.
3. 웹 검색으로 최신 뉴스를 근거에 넣는 기능은 1,000회당 약 $10(+토큰)이고 "확인된 데이터만" 원칙과 충돌 소지가 있어 보류.

## 7. 과금 위험 점검표

| 위험 | 대책 |
|---|---|
| GitHub Actions 초과 | 결제 수단 미등록 → 차단만 됨 |
| DB 초과 | 무료 플랜(과금 계정 없음) → 제한만 됨 |
| LLM 폭주(반복 호출 버그) | 선불 소액 + 자동 충전 끔 + 배치에서 월 호출 횟수 상한(예: 10회) |
| 시세 API 초과 | 무료 키라 거절만 됨. 배치가 하루 호출 수를 세서 한도의 50%에서 멈춤 |
