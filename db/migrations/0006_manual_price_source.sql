-- 0006 수동 시세 출처(Phase 6) — 승인 전 미적용
--
-- 이유: price_daily.source_id 는 data_source(id) 외래키라, 사용자가 확인한 가격을 넣으려면 출처 행이 필요하다.
--       mb_api 는 data_source 에 쓰기 권한이 없다(공용 표, 읽기만). 그래서 소유자 마이그레이션으로 한 행만 넣는다.
-- 영향: 공용 표 data_source 에 1행 추가. 스키마·권한·RLS·기존 데이터 변경 없음. 다시 실행해도 같다.
-- 되돌리기: 이 출처를 쓰는 price_daily 행이 없을 때 delete from data_source where id = 'manual';
insert into data_source (id, name, kind, url, terms_note)
values ('manual', '사용자 직접 입력', 'price', null, '사용자가 증권사 앱 등에서 확인해 입력한 가격(자동 수집 아님)')
on conflict (id) do nothing;
