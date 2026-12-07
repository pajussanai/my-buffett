-- 0007 공용 종목·시세(Phase 7-3 초안, 2026-12-01 개정) — 승인 전 db/drafts 에만 둔다(db/migrations 로 옮겨야 적용 대상이 된다)
--
-- 이유: 자동 시세 수집(mb_ingest)은 사용자 표(price_daily 등)에 접근하지 못하게 설계했다(0005, 권한 분리).
--       그래서 수집한 시세는 사용자와 무관한 공용 표에 두고, 사용자 자산은 instrument_id 로 연결해 읽는다.
--       평가(앱 계산): 직접 입력 가격(price_daily)과 연결된 공용 시세 중 "더 최근 날짜"를 쓰고, 같은 날이면 직접 입력을 우선한다.
-- 영향: 표 2개 추가, asset 에 NULL 허용 열 1개(기존 행 NULL → 동작 변화 없음), data_source 6행, ingest_log 부분 고유 색인 1개.
--       기존 RLS·권한·데이터 변경 없음. 공용 표라 RLS 를 걸지 않는다(시장 데이터, 사용자 정보 없음).
-- 주의: 공용 표에 어떤 종목이 등록됐는지는 모든 사용자에게 보인다(1인 앱에서는 문제 없음, 다중 사용자 전 재검토).
-- 테스트: 적용 시 packages/mb_db/test/crud_test.dart 의 "표 목록" 기대값에 instrument·instrument_price_daily 를 더한다.
--         0005 자체 검증(user_id 있는 표 = RLS 목록)은 영향 없음(두 표에는 user_id 가 없다).
-- 개정(2026-12-01, 첫 초안 대비 최소 변경):
--   1) data_source: 국내 주식 기본 출처를 공공데이터포털(datagokr)로 추가, 미국 주식 tiingo 추가, 약관 메모 갱신
--   2) instrument.alt_symbols(대체 출처별 기호, 예: {"massive":"BRK.B"}), 통화 형식 검사
--   3) ingest_log: 같은 작업이 동시에 두 번 돌지 않도록 'running' 행은 작업당 하나
--   4) instrument_price_daily 통화 형식 검사

create table instrument (
  id             text primary key check (id ~ '^[A-Z0-9]+:[A-Za-z0-9._-]+$'),  -- 예: KRX:005930, UPBIT:KRW-BTC, US:BRK-B
  name           text not null check (length(name) between 1 and 100),
  kind           text not null check (kind in ('stock', 'etf', 'bond', 'crypto', 'other')),
  currency       char(3) not null check (currency ~ '^[A-Z]{3}$'),
  source_id      text not null references data_source(id),
  source_symbol  text not null,                                               -- 기본 출처에서 쓰는 코드(예: 005930, KRW-BTC, BRK-B)
  alt_symbols    jsonb not null default '{}'::jsonb,                         -- 대체 출처별 코드
  is_active      boolean not null default true,                              -- false 면 수집 중단(이력은 보존)
  created_at     timestamptz not null default now()
);
comment on table instrument is '공용 종목(시장 데이터, 수집 대상 목록). 사용자 정보 없음. 쓰기는 mb_ingest·소유자만';

create table instrument_price_daily (
  instrument_id  text not null references instrument(id) on delete cascade,
  price_date     date not null,                                               -- 거래소 기준 영업일(코인은 KST 09:00 시작 일봉의 날짜)
  close          numeric(38, 18) not null check (close > 0),                  -- 1단위(1주·1코인) 종가, 수정 전(raw)
  currency       char(3) not null check (currency ~ '^[A-Z]{3}$'),
  source_id      text not null references data_source(id),
  as_of          timestamptz not null,                                        -- 데이터 기준 시각(장 마감·봉 종료)
  fetched_at     timestamptz not null default now(),                          -- 수집(또는 정정 반영) 시각
  primary key (instrument_id, price_date, source_id)
);
create index instrument_price_daily_date on instrument_price_daily (price_date);

alter table asset add column instrument_id text references instrument(id) on delete set null;
create index asset_instrument on asset (instrument_id) where instrument_id is not null;

-- 수집 실행 중복 방지: 작업(job)당 실행 중 행은 하나. 두 번째 시작은 고유 위반(23505) → 그 실행은 건너뛴다
create unique index ingest_log_one_running on ingest_log (job) where status = 'running';

-- 수집 출처(2026-12-01 조사: docs/phase7-3-data-sources.md)
insert into data_source (id, name, kind, url, terms_note) values
  ('frankfurter', 'Frankfurter(ECB 기준 환율)', 'fx',    'https://api.frankfurter.dev', '키 불필요, 공정 사용 제한(수치 비공개), ECB 기준 환율(중부유럽 16:00), 영업일만'),
  ('koreaexim',   '한국수출입은행 현재환율',      'fx',    'https://oapi.koreaexim.go.kr', '무료 인증키, 하루 1,000회, 영업일 11시경 고시, 공공데이터 이용 제한 없음'),
  ('upbit',       'Upbit 시세 API',             'price', 'https://api.upbit.com',      '키 불필요, 그룹별 초당 10회, 무단 재가공·판매 금지(개인 조회 용도)'),
  ('datagokr',    '공공데이터포털 금융위원회 주식시세', 'price', 'https://apis.data.go.kr', '무료 인증키, 하루 1만 회(개발), 다음 영업일 13시 이후 제공, 공공누리 4유형(출처 표시·비상업·변경 금지)'),
  ('krx',         'KRX 정보데이터시스템 Open API', 'price', 'https://openapi.krx.co.kr',  '무료 인증키(회원 가입·서비스별 승인), 하루 1만 회, 비상업·제3자 제공 금지, "KRX 통계정보" 출처 표시'),
  ('tiingo',      'Tiingo 미국 주식 일별 종가',   'price', 'https://api.tiingo.com',     '무료 키, 시간당 50·하루 1,000회, 개인·내부 용도만, 재배포 금지')
on conflict (id) do nothing;

-- 권한: 앱(mb_api)은 읽기만, 수집(mb_ingest)은 공용 표 읽기·쓰기(삭제 없음). 사용자 표 권한은 그대로(없음).
revoke all on instrument, instrument_price_daily from public;
grant select on instrument, instrument_price_daily to mb_api;
grant select, insert, update on instrument, instrument_price_daily to mb_ingest;
-- asset.instrument_id 연결은 기존 mb_api 의 asset UPDATE 권한과 RLS 로 사용자 본인 자산에만 가능하다(추가 권한 없음).
