# 나만의 버핏 | My Buffett

**Think Long. Invest Wisely.**

월급과 고정 월 투자 예산을 기준으로 보유 자산을 정확히 기록·계산하고, 매월 투자 배분안을 만들어 사용자가 검토·승인하는 개인 투자 관리 앱.
워런 버핏 또는 버크셔 해서웨이와 제휴하거나 관련된 서비스가 아니다. 앱은 매매를 실행하지 않는다.

## 구조

```
my_buffet/
├─ lib/                     Flutter 앱(웹·Android·iOS)
│  ├─ app/                  브랜드·테마·실행 환경·메뉴 틀
│  ├─ screens/              화면(대시보드·설정, 나머지는 준비 중 표시)
│  └─ widgets/              공통 위젯
├─ packages/
│  ├─ mb_core/              순수 Dart 도메인 모델(이후 계산 엔진·배분 엔진)
│  └─ mb_db/                Neon(Postgres) 접근: 연결·마이그레이션·저장소(CRUD), 명령줄
├─ db/migrations/           SQL 마이그레이션(번호순, 한 번만 적용, 바꾸지 않고 새 파일로)
├─ env/                     app.<dev|prod>.json(공개값) · db.*.env(비밀, git 제외)
├─ docs/design/             설계 문서 9개(PRD·아키텍처·DB·API·계산·AI·화면·비용·로드맵)
├─ docs/neon-setup.md       Neon 준비 절차
└─ test/                    앱 위젯 테스트
```

- **앱은 DB 비밀번호를 갖지 않는다.** 앱 → Firebase 로그인 토큰 → Cloudflare Workers(토큰 검증) → Neon(`mb_api` 역할, 행 단위 접근 제어). DB 쪽(0004·0005)은 개발 DB에 적용, Workers는 다음 단계(docs/phase3-security.md).
- `mb_db`는 명령줄·GitHub Actions·테스트 전용(dart:io).

## 실행

```
flutter run -d chrome --dart-define-from-file=env/app.dev.json     # 개발
flutter build web --dart-define-from-file=env/app.prod.json        # 운영 빌드
```

## DB

```
dart run mb_db:db check   --env dev      # 연결 확인
dart run mb_db:db status  --env dev      # 마이그레이션 상태
dart run mb_db:db migrate --env dev      # 개발 DB에 적용
dart run mb_db:db migrate --env prod     # 운영: 적용 대상·체크섬·SQL 요약만 보여 주고 멈춤
dart run mb_db:db migrate --env prod --approve <승인 코드> --backup <파일|snapshot:이름|none:이유>
```
Neon은 개발(`my-buffett-dev`)·운영(`my-buffett-prod`) 프로젝트를 따로 쓴다(docs/neon-setup.md). 운영 적용 절차는 docs/changes-2026-11-26-0003.md §4.

## 테스트

```
flutter test                              # 앱 위젯 테스트
cd packages/mb_db && dart test            # DB 통합·동시성·승인 장치 테스트(DATABASE_URL_TEST 필요, 임시 스키마에서 실행 후 삭제)
```
