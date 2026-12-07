# 04. 외부 금융 데이터 API 비교

작성일: 2026-11-25 · 조사 기준: 각 서비스 공식 페이지(2026-11-25 확인). **확인** = 공식 페이지에서 직접 확인, **2차** = 비교 글 등 간접 자료, **미확인** = 확인 못함.
필요한 수준: 하루 1번 종가. 실시간 불필요. 보유·관심 종목 수십 개.

## 1. 국내 주식·ETF 시세

| 서비스 | 데이터 | 무료 한도 | 유료 | 카드 | 제약·위험 | 출처 |
|---|---|---|---|---|---|---|
| **KRX Open API** | 주식·ETF 일별 매매정보 | 키당 하루 10,000건(확인). 이용료 명시 없음 | — | 미확인 | 인증키 신청·승인, 유효기간 1년. **비상업·제3자 제공 금지**, 출처 표시 의무. 데이터 제공 시각 미확인 | [약관](https://openapi.krx.co.kr/contents/OPP/INFO/OPPINFO005.jsp) |
| 공공데이터포털 금융위 주식시세정보 | 주식 일별 시세 | 무료, 한도 미확인 | — | 불필요 | **다음 영업일 13시 이후 갱신**(금요일분은 월요일) | [링크](https://www.data.go.kr/data/15094808/openapi.do) |
| 공공데이터포털 금융위 증권상품시세정보 | ETF·ETN 일별 시세 | 무료, 한도 미확인 | — | 불필요 | 하루 지연, 상업적 이용 금지 | [링크](https://www.data.go.kr/data/15094806/openapi.do) |
| 한국투자증권 KIS Developers | 국내·해외 시세, **본인 계좌 잔고·체결 조회** | 초당 약 20건(2차) | 미확인 | — | **한국투자증권 계좌 필요**. 조회 전용 권한 여부 미확인 | [포털](https://apiportal.koreainvestment.com) |
| 키움 REST API | 시세·잔고 | 미확인 | — | — | 키움 계좌 필요, IP 등록, 3개월 미접속 시 해지(2차) | — |

## 2. 해외 주식·ETF 시세

| 서비스 | 무료 한도 | 이력 | 재무 | 제약 | 출처 |
|---|---|---|---|---|---|
| **Tiingo Starter** | 시간당 50건, **하루 1,000건, 월 500종목**(확인) | 30년 이상 | 별도 유료 | **개인 용도만**(1인 앱이라 적합) | [가격](https://www.tiingo.com/about/pricing) |
| FMP Basic | 하루 250건, 미국 종목(2차) | 5년 | 제한적 | 공식 페이지 접근 불가로 재확인 필요 | [가격](https://site.financialmodelingprep.com/api/pricing-md) |
| Alpha Vantage | 하루 25건(확인) | — | 일부 | 너무 적음 | [링크](https://www.alphavantage.co/support/) |
| Twelve Data Basic | 하루 800건(확인) | — | 없음 | "내부·비표시 용도" 조건 → 화면 표시에 애매 | [가격](https://twelvedata.com/pricing) |
| Massive(구 Polygon) | 분당 5건, 이력 2년(2차) | 2년 | 유료 | — | [가격](https://massive.com/pricing) |
| Finnhub | 분당 60건(2차) | — | 일부 | **무료로 과거 일봉 불가**(2차) | — |
| Yahoo(yfinance) | 비공식 | — | — | 공식 API 아님, 차단·변경 위험 → 사용 안 함 | [약관](https://legal.yahoo.com/us/en/yahoo/terms/product-atos/apiforydn/index.html) |

## 3. 환율

| 서비스 | 내용 | 한도 | 비고 | 출처 |
|---|---|---|---|---|
| **한국수출입은행 환율 API** | 원화 고시 환율 | 무료, 일일 한도 미확인 | **2026-04-30부터 새 주소(oapi.koreaexim.go.kr)만 동작**. 주말·공휴일은 값 없음 → 직전 영업일로 채움 | [링크](https://www.data.go.kr/data/3068846/openapi.do) |
| Frankfurter | 중앙은행 기준환율 | 키 불필요, 쿼터 없음(속도 제한만), 상업 이용 무료(확인) | KRW 지원 직접 확인 필요. 과거 이력·백업용 | [링크](https://frankfurter.dev/) |
| 한국은행 ECOS | 원/달러 매매기준율 등 | 인증키 무료, 한도 미확인 | | [링크](https://ecos.bok.or.kr/api/) |

**환율 원칙**: 평가용 환율 출처는 하나로 고정(수출입은행 매매기준율 제안). 증권사 실제 환전 환율과 다르므로 거래 입력 때는 실제 환율을 우선한다(05 문서).

## 4. 채권·금리·거시

| 서비스 | 내용 | 한도 | 출처 |
|---|---|---|---|
| 한국은행 ECOS | 국고채 금리, 기준금리, 물가 등 | 인증키 무료, 한도 미확인 | [링크](https://ecos.bok.or.kr/api/) |
| FRED | 미국채 금리(DGS10 등), 미국 거시 지표 | API 키 필요(무료 계정), 한도 미확인 | [링크](https://fred.stlouisfed.org/docs/api/api_key.html) |
| KOSIS | 국내 통계 | 분당 200건(2차) | [링크](https://kosis.kr/openapi/devGuide/devGuide_0201List.do) |

## 5. 국내 재무(펀더멘털)

| 서비스 | 내용 | 한도 | 출처 |
|---|---|---|---|
| **OpenDART** | 공시, 전체 재무제표(2015년 이후) | 기본 하루 20,000건(확인), 개인 이용 가능 | [링크](https://opendart.fss.or.kr/guide/detail.do?apiGrpCd=DS003&apiId=2019020) |

PER·PBR 등은 DART 재무 + 우리가 수집한 종가로 **직접 계산**한다(계산 엔진).

## 6. 암호화폐

| 서비스 | 내용 | 무료 한도 | 비고 | 출처 |
|---|---|---|---|---|
| **Upbit 시세 API** | 원화 시세·일봉 | IP당 초당 10회(확인) | 키 불필요. 국내 원화 가격 기준 | [링크](https://docs.upbit.com/kr/reference/rate-limits) |
| **CoinGecko Demo** | 글로벌 가격, 시가총액, 공급량 | 월 10,000건, 분당 100건, **카드 불필요**(확인) | 이력 1년, **출처 표시 의무** | [가격](https://www.coingecko.com/en/api/pricing) |
| CoinMarketCap Basic | 가격·시총 | 월 15,000크레딧(확인) | 이력 1년 | [가격](https://coinmarketcap.com/api/pricing/) |
| **DefiLlama** | TVL, 수수료·수익, 스테이블코인 | 무료, 키 불필요(확인), 속도 한도 수치 미확인 | 암호화폐 "실사용·가치 포착" 근거 | [문서](https://api-docs.defillama.com/llms-free.txt) |
| Token Terminal, Messari | 프로토콜 재무 | **무료 API 없음** | 사용 안 함 | — |

## 7. 예금·현금성

| 서비스 | 내용 | 한도 | 출처 |
|---|---|---|---|
| 금감원 금융상품 통합비교공시 | 정기예금·적금 금리 | 인증키, 일일 한도 미확인 | [링크](https://finlife.fss.or.kr/finlife/api/fncCoApi/list.do?menuNo=700051) |

보유 예금 자체는 상품 정보(원금·이율·만기)를 사용자가 입력하고, 평가액은 경과 이자를 계산 엔진이 계산한다.

## 8. 추천 조합(모두 무료, 카드 없음)

| 용도 | 1순위 | 보조 |
|---|---|---|
| 국내 주식·ETF 종가 | KRX Open API | 공공데이터포털(하루 지연) |
| 해외 주식·ETF 종가 | Tiingo | FMP |
| 환율 | 수출입은행 | Frankfurter |
| 암호화폐 가격 | Upbit(원화) | CoinGecko(글로벌·공급량) |
| 암호화폐 지표 | DefiLlama + CoinGecko | — |
| 국내 재무 | OpenDART | — |
| 금리·거시 | ECOS(한국), FRED(미국) | KOSIS |

하루 호출량 추정: 종목 50개 기준 하루 100건 이하 → 모든 무료 한도의 1~10%.

## 9. 불가능하거나 위험한 것

1. **마이데이터**: 허가받은 사업자만 이용 가능 → 개인 앱으로 여러 금융사 자동 연동은 불가([금융위](https://fsc.go.kr/no010101/76609)). 대안은 수동 입력·CSV·본인 증권사 API.
2. **해외 종목 재무제표 무료 데이터가 부족**: Tiingo 재무는 유료, FMP 무료는 제한적. → 해외 개별 주식의 펀더멘털 항목은 대부분 "판단 불가"가 될 수 있다. 해외는 ETF 중심이면 문제가 작다.
3. **KRX·공공데이터 약관이 비상업·재배포 금지**: 본인 1명이 쓰는 지금 구조는 문제없지만, 앱을 남에게 공개·판매하면 데이터 계약이 따로 필요하다.
4. **CoinGecko 출처 표시 의무** → 앱 화면에 표시.
5. **미확인으로 남은 것**: ECOS·금감원·수출입은행 일일 한도, KIS 이용료·조회 전용 권한, DefiLlama 속도 한도, Frankfurter의 KRW 지원. 1단계 구현 첫 주에 키를 받아 직접 시험한다(키 발급은 모두 무료·카드 불필요로 알려져 있으나 그때 확인).
