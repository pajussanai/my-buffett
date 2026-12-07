// DB 연결·마이그레이션·CRUD 통합 테스트.
//
// 실제 데이터와 섞이지 않도록 매번 임시 스키마(mb_test_<시각>)를 만들어 그 안에서만 실행하고,
// 끝나면 스키마를 통째로 지운다. 연결 문자열: 환경변수 DATABASE_URL_TEST 또는 env/db.test.env
// (로컬 Postgres 또는 Neon dev 브랜치). 없으면 건너뛴다.
//
//   cd packages/mb_db && dart test
import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:mb_db/mb_db.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

void main() {
  String? url;
  try {
    url = loadDatabaseUrl(DbEnv.test);
  } on StateError {
    url = null;
  }

  group('DB', skip: url == null ? 'DATABASE_URL_TEST 없음 — 건너뜀' : false, () {
    late Connection conn;
    late String schema;
    late List<Migration> migrations;
    const me = 'test-user-a';
    const other = 'test-user-b';
    Decimal d(String s) => Decimal.parse(s);

    setUpAll(() async {
      conn = await openDatabase(url!);
      schema = 'mb_test_${DateTime.now().millisecondsSinceEpoch}';
      await conn.execute('create schema $schema');
      await conn.execute('set search_path to $schema, public');
      migrations = Migrator.load('${findProjectRoot()}/db/migrations');
    });

    tearDownAll(() async {
      await conn.execute('drop schema if exists $schema cascade');
      await conn.execute('drop schema if exists ${schema}_private cascade'); // 0005 비공개 스키마
      await conn.close();
    });

    test('마이그레이션: 처음엔 전부 적용, 두 번째엔 할 일 없음', () async {
      final m = Migrator(conn);
      final first = await m.migrate(migrations);
      expect(first, migrations.map((e) => e.version).toList());
      expect(await m.migrate(migrations), isEmpty);
      final st = await m.status(migrations);
      expect(st.every((s) => s.applied && !s.modified), isTrue);
      final tables = await conn.execute(Sql.named(
          "select table_name from information_schema.tables where table_schema = @s"),
          parameters: {'s': schema});
      expect(tables.map((r) => r[0]).toSet(), {
        'schema_migrations',
        // 0001
        'settings_history', 'account', 'asset', 'txn', 'txn_revision', 'data_source',
        'price_daily', 'fx_daily', 'manual_valuation', 'ingest_log',
        // 0002
        'target_allocation', 'risk_policy', 'benchmark', 'watchlist', 'analysis_run', 'evidence',
        'asset_opinion', 'opinion_outcome', 'monthly_plan', 'plan_item', 'snapshot_daily',
        'snapshot_position', 'monthly_summary',
        // 0007
        'instrument', 'instrument_price_daily',
      });
    });

    test('마이그레이션: 적용한 파일이 바뀌면 멈춘다', () async {
      final changed = [
        Migration(migrations.first.version, migrations.first.name, '${migrations.first.sql}\n-- 수정'),
        ...migrations.skip(1),
      ];
      expect(() => Migrator(conn).migrate(changed), throwsStateError);
    });

    test('월급·예산: 미설정 → 저장 → 적용 시작 월부터 유효', () async {
      final repo = SettingsRepo(conn);
      expect(await repo.forMonth(me, DateTime(2027, 1)), isNull, reason: '미설정이면 null');
      final saved = await repo.upsert(BudgetSetting(
          userId: me, effectiveMonth: DateTime(2027, 1, 15), monthlySalary: d('1000'), monthlyBudget: d('100')));
      expect(saved.effectiveMonth, DateTime(2027, 1));
      expect((await repo.forMonth(me, DateTime(2027, 3)))!.monthlyBudget, d('100'));
      expect(await repo.forMonth(me, DateTime(2026, 12)), isNull);
      // 같은 달 다시 저장하면 고친다
      await repo.upsert(saved.copyWith(monthlyBudget: d('150')));
      expect((await repo.forMonth(me, DateTime(2027, 1)))!.monthlyBudget, d('150'));
      // 다른 사용자에게는 안 보인다
      expect(await repo.forMonth(other, DateTime(2027, 3)), isNull);
      expect(await repo.delete(me, saved.id!), 1);
    });

    test('계좌 CRUD', () async {
      final repo = AccountRepo(conn);
      final a = await repo.create(const Account(
          userId: me, name: '테스트 계좌', institution: '테스트증권', type: AccountType.brokerage));
      expect(a.id, isNotNull);
      expect((await repo.get(me, a.id!))!.name, '테스트 계좌');
      expect(await repo.get(other, a.id!), isNull, reason: '다른 사용자');
      final u = await repo.update(a.copyWith(name: '이름 변경', isActive: false));
      expect(u.name, '이름 변경');
      expect(u.isActive, isFalse);
      expect((await repo.list(me)).length, 1);
      expect(await repo.delete(me, a.id!), 1);
      expect(await repo.list(me), isEmpty);
    });

    test('자산 CRUD와 중복 방지', () async {
      final repo = AssetRepo(conn);
      const x = Asset(
          userId: me, name: '테스트 ETF', symbol: 'TEST1', exchange: 'TESTX',
          currency: 'USD', assetClass: AssetClass.globalEtf);
      final a = await repo.create(x);
      expect(a.assetClass, AssetClass.globalEtf);
      await expectLater(repo.create(x), throwsA(isA<ServerException>()), reason: '같은 거래소·코드 중복');
      final u = await repo.update(a.copyWith(name: '이름 변경'));
      expect(u.name, '이름 변경');
      expect(await repo.delete(me, a.id!), 1);
    });

    test('거래 CRUD: 십진 정밀도, 수정 이력, 삭제 표시, 유형별 필수 항목', () async {
      final acc = await AccountRepo(conn).create(const Account(
          userId: me, name: '거래 테스트', institution: '테스트증권', type: AccountType.brokerage));
      final usd = await AssetRepo(conn).create(const Asset(
          userId: me, name: '테스트 해외주식', symbol: 'TST', exchange: 'TESTX',
          currency: 'USD', assetClass: AssetClass.globalStock));
      final repo = TxnRepo(conn);

      final t = await repo.create(Txn(
        userId: me,
        accountId: acc.id!,
        assetId: usd.id,
        type: TxnType.buy,
        tradeDate: DateTime(2027, 1, 5),
        quantity: d('0.123456789012345678'),
        price: d('187.33'),
        currency: 'USD',
        fee: d('0.07'),
        fxRate: d('1388.5'),
        fxRateKind: FxRateKind.actual,
      ));
      expect(t.quantity, d('0.123456789012345678'), reason: '소수 18자리까지 그대로');
      expect(t.price, d('187.33'));
      expect(t.fxRateKind, FxRateKind.actual);

      final u = await repo.update(t.copyWith(fee: d('0.10'), memo: '수수료 정정'));
      expect(u.fee, d('0.1'));
      expect(await repo.revisionCount(me, t.id!), 1, reason: '수정 전 값이 남는다');

      // 외화 거래인데 환율이 없으면 DB가 거부
      await expectLater(
        repo.create(Txn(
            userId: me, accountId: acc.id!, assetId: usd.id, type: TxnType.buy,
            tradeDate: DateTime(2027, 1, 6), quantity: d('1'), price: d('10'), currency: 'USD')),
        throwsA(isA<ServerException>()),
      );
      // 매수인데 수량이 없으면 거부
      await expectLater(
        repo.create(Txn(
            userId: me, accountId: acc.id!, assetId: usd.id, type: TxnType.buy,
            tradeDate: DateTime(2027, 1, 6), price: d('10'), currency: 'KRW')),
        throwsA(isA<ServerException>()),
      );
      // 입금(원화)
      final dep = await repo.create(Txn(
          userId: me, accountId: acc.id!, type: TxnType.deposit,
          tradeDate: DateTime(2027, 1, 2), currency: 'KRW', grossAmount: d('500')));
      expect((await repo.listByAccount(me, acc.id!)).map((e) => e.type),
          [TxnType.deposit, TxnType.buy], reason: '날짜순');

      // 거래가 있는 계좌·자산은 지울 수 없다(원본 보호)
      await expectLater(AccountRepo(conn).delete(me, acc.id!), throwsA(isA<ServerException>()));

      expect(await repo.softDelete(me, dep.id!), 1);
      expect(await repo.get(me, dep.id!), isNull);
      expect(await repo.softDelete(me, dep.id!), 0, reason: '이미 삭제됨');
    });

    test('월간 계획: 추천 합계가 예산을 넘으면 DB가 거부, 승인 후 수정 불가', () async {
      final ast = await AssetRepo(conn).create(const Asset(
          userId: me, name: '계획 테스트', symbol: 'PLN', exchange: 'TESTX',
          currency: 'KRW', assetClass: AssetClass.krEtf));
      final plan = await conn.execute(Sql.named('''
        insert into monthly_plan (user_id, plan_month, budget, method, engine_version)
        values (@u, '2027-02-01', 100, 'rules', 'test') returning id::text'''), parameters: {'u': me});
      final planId = plan.first[0] as String;

      Future<void> addItem(int amount) => conn.runTx((s) => s.execute(Sql.named('''
          insert into plan_item (plan_id, asset_id, action, recommended_amount)
          values (@p::uuid, @a::uuid, 'increase', @amt)
          on conflict (plan_id, asset_id) do update set recommended_amount = excluded.recommended_amount'''),
          parameters: {'p': planId, 'a': ast.id, 'amt': amount}));

      await expectLater(addItem(120), throwsA(isA<ServerException>()), reason: '예산 100 초과');
      await addItem(100); // 예산과 같으면 허용
      await conn.execute(Sql.named(
          "update monthly_plan set status = 'approved', approved_at = now() where id = @p::uuid"),
          parameters: {'p': planId});
      await expectLater(addItem(50), throwsA(isA<ServerException>()), reason: '승인 후 수정 불가');
    });
  });
}
