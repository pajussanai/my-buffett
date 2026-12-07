# Phase 7-3 데이터 공급자 조사

조사일: 2026-12-01
- **방법:** 공식 문서·약관·가격 페이지를 확인했다. 키가 필요 없는 공개 API(Frankfurter·Upbit)는 읽기 요청으로 실제 응답을 확인했다(DB 저장 없음).
- **표기:** 확인하지 못한 내용은 **[확인 필요]**로 표시했다. 가입·키 신청은 하지 않았다.
- **개발 DB 등록(2026-12-01, 0007):** `data_source`에 frankfurter·koreaexim·upbit·datagokr·krx·tiingo를 등록했다(약관 메모 포함). 키 등록과 수집은 아직 하지 않았다.
- **공용 종목 id(7-3.2):** `<거래소>:<공식 기호>`(KRX·NASDAQ·NYSE·ARCA·UPBIT). 출처별 표기(Tiingo `BRK-B`, Massive `BRK.B`)는 `source_symbol`·`alt_symbols`에 따로 둔다.
- **실제 수집 확인(2026-12-02, 개발 DB):**
  - Frankfurter: USD·JPY·EUR 1년치 각 255영업일. 주말 날짜 없음, 응답 날짜로 저장.
  - Upbit: KRW-BTC·KRW-ETH 일봉 200개 요청 → 끝난 199개 저장.
  - 재실행 시 중복 없음.
  - 공공데이터포털·Tiingo·수출입은행은 키가 없어 실제 확인 전이다.
- **원칙:** 무료 등급만 쓴다. 카드 등록이 필요하거나 유료 전환이 필요한 출처는 제외한다. 비공식 스크래핑(예: Yahoo Finance)은 약관 위반이라 쓰지 않는다.

## 요약
| 구분 | 출처 | 상태 |
|---|---|---|
| **바로 사용 가능(키 없음)** | Frankfurter(환율), Upbit(코인) | 실제 응답 확인 |
| **사용자 인증키 필요(무료)** | 공공데이터포털 금융위원회 주식시세(국내 주식·ETF), Tiingo(미국 주식·ETF), 한국수출입은행(환율, 선택), KRX Open API(국내, 선택) | 키 발급 후 실제 응답 확인 필요 |
| **무료 조건으로 쓰기 어려움** | Finnhub(일봉 유료), Alpha Vantage(하루 25회), Marketstack(월 100회), EODHD(하루 20회), Stooq(봇 차단·키 요구), Yahoo(비공식) | 제외 |

## 환율
| 항목 | **Frankfurter**(기본) | 한국수출입은행(대체·교차 확인) |
|---|---|---|
| 무료 / 키 | 무료, 키 없음 | 무료, 인증키(수출입은행 Open API에서 신청) [신청 절차·승인 시간 확인 필요] |
| 호출 제한 | 공정 사용(수치 비공개) | 하루 1,000회 |
| 갱신 | ECB 기준 환율, 영업일 중부유럽 16:00 | 영업일 11시경(KST) 고시. 그 전이나 휴일에는 빈 값 |
| 지연·과거 | 일 단위. 기간 조회 `/v1/2026-01-01..2026-11-30`, KRW는 1981년부터 | 하루 1회 호출로 그날 값(`searchdate`). 1년 백필에 약 250회 |
| 실측(2026-12-01) | `base=USD&symbols=KRW` → 11-30 1,330.89. **주말을 요청하면 직전 영업일 날짜로 응답**(저장할 때 응답 날짜 사용). 없는 통화는 404. 캐시 1일 | — (키 없음) |
| 응답 특이점 | `amount`·`base`·`date`·`rates.KRW` | `cur_unit` "JPY(100)"·"IDR(100)"은 100단위 → 1단위로 나눔. 숫자에 쉼표("1,385.5"). `result` 1=성공(3=인증 오류, 4=한도로 추정 [확인 필요]) |
| 약관 | 코드 MIT. 데이터는 ECB 조건, 보증 없음, 상업 이용 포함 무료 | 공공데이터 이용 제한 없음(data.go.kr 표기). 기관 자체 약관은 [확인 필요] |
| 주의 | v1은 "사용 중단 예정이나 계속 동작". v2는 여러 기관 혼합 환율이라 공식 고시와 다를 수 있음 → **v1(ECB) 사용**, v2 ECB 전용 경로는 추후 확인 | **옛 도메인 www.koreaexim.go.kr은 2026-04-30 종료(자기 자신으로 302 반복)** → `oapi.koreaexim.go.kr`만 사용 |
| 장애 시 대체 | 수출입은행 → 거래 환율(7-1 "추정") | 한국은행 ECOS(무료 키) |

참고: [frankfurter.dev](https://frankfurter.dev/) · [v1](https://frankfurter.dev/v1/) · [라이선스](https://frankfurter.dev/license/) · [data.go.kr 수출입은행 환율](https://www.data.go.kr/data/3068846/openapi.do)

## 암호화폐 — Upbit 시세 API(기본)
| 항목 | 내용 |
|---|---|
| 무료 / 키 | 무료, **시세 조회는 키 불필요** |
| 호출 제한 | 그룹(일봉 등)별 IP당 초당 10회. 응답 헤더 `Remaining-Req: group=candles; sec=9`(실측). 초과하면 429. 브라우저(Origin 헤더) 호출은 10초에 1회 → **서버에서만 호출** |
| 일봉 기준 | **KST 09:00 ~ 다음날 09:00**(`candle_date_time_kst` T09:00). 오늘 봉은 진행 중이라 값이 바뀐다 → **끝난 봉만 저장** |
| 과거 | `count`(최대 200)와 `to`로 과거 조회. 거래 없는 날은 빠짐 |
| 실측 | `KRW-BTC` 일봉 응답 확인. 없는 마켓은 404 `Code not found` |
| 약관 | 데이터 저작권은 두나무에 있다. 무단 재가공·판매·재배포 금지, 개인 조회 용도로만 사용 [개인 용도 명시 조항 확인 필요] |
| 대체 | 빗썸 공개 API(키 없음) [수집 전 확인] |

참고: [호출 제한](https://docs.upbit.com/kr/reference/rate-limits) · [일봉](https://docs.upbit.com/kr/reference/list-candles-days) · [이용약관](https://upbit.com/open_api_agreement)

## 국내 주식·ETF
| 항목 | **공공데이터포털 금융위원회 주식시세**(기본) | KRX 정보데이터시스템 Open API(대체) |
|---|---|---|
| 무료 / 키 | 무료, data.go.kr 인증키(serviceKey). 자동 승인 가능성 높음 [확인 필요] | 무료. 회원 가입 → 인증키 신청(관리자 승인) → **서비스별 이용 신청(각각 승인)**. 키 유효 1년, 12개월 미사용 시 삭제될 수 있음 |
| 호출 제한 | 개발 계정 하루 1만 회(운영 10만 회) | 키당 하루 1만 회 |
| 갱신·지연 | **다음 영업일 13시 이후 제공**(금요일 자료는 월요일) | 일별 확정 자료(다음 영업일) [제공 시각 확인 필요] |
| 단일 종목 조회 | 가능: `likeSrtnCd=005930`(부분 일치 → 앱에서 정확히 일치하는 것만 사용), `isinCd=KR7005930003`(정확 일치), 기간 `beginBasDt`·`endBasDt` | 시장 전체를 하루 1회 받음(`basDd`). 경로 `stk_bydd_trd`·`ksq_bydd_trd`·`etf_bydd_trd` [제3자 코드 기준, 확인 필요] |
| 경로 | `apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2`. ETF는 `GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2` (활용신청 요청주소 기준, 실제 응답 확인 전) | `AUTH_KEY` 헤더 |
| 약관 | **공공누리 4유형: 출처 표시·비상업·변경 금지**, 제3자 재배포 금지 | 비상업·유료 제공 금지, 제3자 제공 금지, 왜곡 금지, 화면에 "KRX 통계정보" 표시 |
| 삼성전자(005930) | 키 발급 후 조회 가능(단축코드·ISIN) | 시장 전체 응답 안에서 코드로 찾음 |
| 대체 | KRX Open API → 직접 입력 가격 | 공공데이터포털 |

- **판단:** 1인 비상업 앱은 두 약관 범위 안이다. 화면에 출처를 표시한다.
- 국내 주식은 공공데이터포털을 기본 출처로 한다. 키 발급이 간단하고 종목 단위로 조회할 수 있다.

참고: [주식시세](https://www.data.go.kr/data/15094808/openapi.do) · [증권상품시세](https://www.data.go.kr/data/15094806/openapi.do) · [KRX 약관](https://openapi.krx.co.kr/contents/OPP/INFO/OPPINFO005.jsp) · [KRX 이용 절차](https://openapi.krx.co.kr/contents/OPP/INFO/OPPINFO003.jsp)

## 미국 주식·ETF
| 출처 | 무료 / 키 | 무료 한도 | 일별 종가·과거 | 기호 | 약관 | 판단 |
|---|---|---|---|---|---|---|
| **Tiingo** Starter | $0, 키 [카드 요구 여부 확인 필요] | 시간당 50, 하루 1,000, 월 500종목 | 미국 동부 17:30경 준비(20시까지 정정), 30년 이상, 수정 전·후 종가 | `BRK-B`, `SPY` | 개인·내부 용도만, 재배포·타인 표시 금지 | **기본** |
| Massive(옛 Polygon) Basic | $0, 키 | 분당 5회 | 일별 2년 | [BRK.B 확인 필요] | 개인 비전문 용도 | **대체** |
| Twelve Data Basic | $0, 키 | 분당 8, 하루 800 | `/eod` | [확인 필요] | **내부 비표시 용도** — 앱 화면 표시와 충돌 가능 | 보류 |
| Alpha Vantage | 무료 키 | **하루 25회**, 최근 100행 | | | | 제외(한도) |
| Finnhub | 무료 | 분당 60 | **일봉은 무료 등급에 없음** | | | 제외 |
| Marketstack | 무료 | **월 100회** | 1년 | | 비상업 | 제외 |
| EODHD | 무료(카드 없음) | **하루 20회** | 1년 | `AAPL.US` | 개인 | 제외(한도) |
| Stooq | 가입 없음 | — | | | 공식 약관 없음 | 제외(현재 봇 차단·CAPTCHA 키 요구) |

- **판단:** 5~20종목이면 Tiingo로 충분하다(하루 1회 × 종목 수).
- 출처마다 기호 형식이 달라서(`BRK-B` vs `BRK.B`) 대체 출처용 기호는 `instrument.alt_symbols`에 둔다.
- 종가는 **수정 전(raw) 종가**를 쓴다. 원가와 직접 입력 가격과 같은 기준이다. 분할은 거래(`split`)로 반영한다.

참고: [Tiingo 가격](https://www.tiingo.com/about/pricing) · [Tiingo EOD](https://www.tiingo.com/documentation/end-of-day) · [Massive](https://massive.com/stocks) · [Finnhub 일봉](https://github.com/finnhubio/Finnhub-API/issues/546) · [Twelve Data](https://twelvedata.com/pricing)

## 실행 환경(Cloudflare Workers 무료 플랜) 제약
| 항목 | 값 | 설계 반영 |
|---|---|---|
| Cron Trigger | 계정당 5개, UTC 기준, 변경 반영에 최대 15분 | 작업 4개(환율·코인·국내·미국) |
| CPU 시간 | **호출당 10ms**(외부 응답 대기는 제외, JSON 해석은 포함) | 작업당 처리량을 작게 유지. 해석은 필요한 필드만 |
| 외부 호출 | **호출당 50회**(Neon HTTP 질의도 포함) | 작업별로 나누고 DB 질의는 묶어서 4~5회로 |
| 시간 | Cron 1회 최대 15분 | 재시도 대기 합계를 1분 안으로 |
| Secret | `wrangler secret put`은 **즉시 배포**. `wrangler versions secret put`은 배포하지 않음. 로컬은 `.dev.vars` | 키 등록은 배포 승인 단계에서 |
| 로컬 시험 | `wrangler dev --test-scheduled` → `/cdn-cgi/local/scheduled?cron=…` | 로컬 실행으로 먼저 검증 |

참고: [한도](https://developers.cloudflare.com/workers/platform/limits/) · [Cron](https://developers.cloudflare.com/workers/configuration/cron-triggers/) · [Secret](https://developers.cloudflare.com/workers/configuration/secrets/) · [Wrangler](https://developers.cloudflare.com/workers/wrangler/commands/workers/)

## 사용자 인증키 발급 절차(필요한 것만)
| 키 | 절차 | 필수 |
|---|---|---|
| 공공데이터포털 | data.go.kr 가입 → "금융위원회_주식시세정보"(15094808) 활용 신청 → 마이페이지에서 일반 인증키(Encoding/Decoding) 확인. ETF가 있으면 "증권상품시세정보"(15094806)도 신청 | 국내 주식을 자동 수집하려면 필수 |
| Tiingo | tiingo.com 무료 가입 → API 메뉴에서 토큰 확인. **카드를 요구하면 중단하고 알려 주세요** | 미국 주식을 자동 수집하려면 필수 |
| 한국수출입은행 | 수출입은행 Open API 페이지에서 인증키 신청 | 선택(환율 교차 확인) |
| KRX Open API | 회원 가입 → 인증키 신청 → "유가증권·코스닥·ETF 일별매매정보" 서비스별 신청(각각 승인) | 선택(국내 대체) |

키는 채팅이나 파일로 보내지 말고, 구현 단계에서 안내하는 방법(로컬 `.dev.vars`, 배포 시 Workers Secret)으로만 넣는다.

### 7-3.4b 실제 확인(2026-12-02)
- **Tiingo:** 키(헤더 `Authorization: Token`)로 AAPL·SPY 정상 응답, 1년 일별 종가를 저장했다. 필드는 설계 문서 §13. 없는 종목은 404 `detail`. 카드 요구 없이 무료 키로 동작했다(사용자 발급).
- **공공데이터포털:** 인증키는 인식됐다(인증 오류가 아님). 그러나 `.../GetStockSecuritiesInfoService_V2/getStockPriceInfo`와 `.../GetSecuritiesProductInfoService_V2/getETFPriceInfo`가 `NO_OPENAPI_SERVICE_ERROR(12, 서비스 없음·폐기)`를 돌려줬다.
  - 공식 페이지의 End Point(서비스 경로)는 같지만, 오퍼레이션 영문 이름은 페이지에 표시되지 않는다.
  - **사용자 확인 필요:** data.go.kr 마이페이지 → 활용신청 현황 → 각 API 상세의 "요청주소"(또는 미리보기 요청 URL)에서 `?` 앞 경로만(키 제외) 알려 주시면 그 경로로 다시 확인한다.

### 7-3.4 기준 발급·사용 안내(2026-12-02)
| 키 | 발급 절차 | 무료 조건(조사 기준) | 넣는 곳(다음 단계) |
|---|---|---|---|
| 공공데이터포털 `DATAGOKR_KEY` | 1) data.go.kr 회원 가입<br>2) "금융위원회_주식시세정보"(15094808) 활용 신청<br>3) ETF가 있으면 "금융위원회_증권상품시세정보"(15094806)도 신청<br>4) 마이페이지 → 개발계정에서 **일반 인증키** 확인(Encoding·Decoding 중 아무 것이나, 앱이 한 번만 인코딩한다) | 무료. 개발계정 하루 1만 회. 다음 영업일 13시 이후 제공. 공공누리 4유형(출처 표시·비상업·변경 금지·재배포 금지) | 로컬 시험: `workers/.dev.vars`의 `DATAGOKR_KEY=` / 배포: `wrangler versions secret put DATAGOKR_KEY -c wrangler.ingest.jsonc` |
| Tiingo `TIINGO_KEY` | 1) tiingo.com 무료 가입(Starter)<br>2) Account → API → Token 확인<br>**카드 등록을 요구하면 중단하고 알려 주세요**(그러면 Massive Basic으로 바꿈) | 무료 Starter: 시간당 50·하루 1,000회, 월 500종목. 개인·내부 용도만, 재배포·타인 표시 금지 | 같은 방식으로 `TIINGO_KEY` |

- 키를 받은 뒤에도 채팅·문서·커밋에 붙여 넣지 않는다. 키를 넣을 때는 안내에 따라 직접 파일·명령에 입력한다.
- 실제 응답으로 확인할 것: data.go.kr V2 경로·ETF 연산 이름·필드 이름(`basDt`·`srtnCd`·`clpr`), 결과 코드(특히 휴장일 03), Tiingo 401 응답 형식.
