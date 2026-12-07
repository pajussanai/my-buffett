// 0003 무결성·동시성 회귀 테스트(docs/review-2026-11-26.md F1·F2·F5, CU 대책).
//
// crud_test 와 같이 임시 스키마에서만 실행하고 끝나면 지운다. 연결 두 개로 같은 계획을 동시에 다룬다.
// 순서는 신호(Completer)로 정한다: 첫 트랜잭션이 행을 넣은 뒤 열린 채 잠시 기다리는 동안
// 두 번째 트랜잭션을 시작해 반드시 겹치게 한다.
//
//   DATABASE_URL_TEST=... dart test test/integrity_test.dart
import 'dart:async';

import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';
import 'package:mb_db/mb_db.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

const _repeat = 20;
const _hold = Duration(milliseconds: 150);

void main() {
  String? url;
  try {
    url = loadDatabaseUrl(DbEnv.test);
  } on StateError {
    url = null;
  }

  group('무결성·동시성(0003)', skip: url == null ? 'DATABASE_URL_TEST 없음 — 건너뜀' : false, () {
    late Connection c1;
    late Connection c2;
    late String schema;
    late List<Migration> migrations;
    const me = 'user-a';
    const other = 'user-b';
    late String assetA;
    late String assetB;
    var monthSeq = 0;
    var deadlocks = 0;

    Future<Connection> open() async {
      final c = await openDatabase(url!);
      await c.execute('set search_path to $schema, public');
      return c;
    }

    /// 계획 하나(매번 다른 달)
    Future<String> newPlan(int budget) async {
      final i = monthSeq++;
      final month = '${2030 + i ~/ 12}-${(i % 12 + 1).toString().padLeft(2, '0')}-01';
      final r = await c1.execute(Sql.named('''
        insert into monthly_plan (user_id, plan_month, budget, method, engine_version)
        values (@u, @m::date, @b, 'rules', 'test') returning id::text'''),
          parameters: {'u': me, 'm': month, 'b': budget});
      return r.first[0] as String;
    }

    Future<void> insertItem(Session s, String plan, String asset, int amount) => s.execute(
        Sql.named('''insert into plan_item (plan_id, asset_id, action, recommended_amount)
                     values (@p::uuid, @a::uuid, 'increase', @amt)'''),
        parameters: {'p': plan, 'a': asset, 'amt': amount});

    Future<({int sum, int budget, String status, int items})> planState(String plan) async {
      final r = await c1.execute(Sql.named('''
        select coalesce((select sum(recommended_amount) from plan_item where plan_id = p.id), 0)::int,
               p.budget::int, p.status,
               (select count(*) from plan_item where plan_id = p.id)::int
        from monthly_plan p where p.id = @p::uuid'''), parameters: {'p': plan});
      final row = r.first;
      return (sum: row[0] as int, budget: row[1] as int, status: row[2] as String, items: row[3] as int);
    }

    /// 실패하면 예외를, 성공하면 null 을 돌려준다(교착 상태는 따로 센다)
    Future<Object?> attempt(Future<void> Function() f) async {
      try {
        await f();
        return null;
      } on ServerException catch (e) {
        if (e.code == '40P01') deadlocks++;
        return e;
      }
    }

    /// 첫 작업(c1)이 [first]를 실행하고 트랜잭션을 연 채 기다리는 동안 둘째 작업(c2)을 시작한다.
    Future<(Object?, Object?)> race(
      Future<void> Function(Session s) first,
      Future<void> Function(Session s) second, {
      bool immediate = false,
    }) async {
      final started = Completer<void>();
      final a = attempt(() => c1.runTx((s) async {
            await first(s);
            if (immediate) await s.execute('set constraints plan_item_budget immediate');
            started.complete();
            await Future<void>.delayed(_hold);
          }));
      await started.future;
      final b = attempt(() => c2.runTx((s) => second(s)));
      return (await a, await b);
    }

    bool isCheckViolation(Object? e) => e is ServerException && e.code == '23514';

    setUpAll(() async {
      final boot = await openDatabase(url!);
      schema = 'mb_itest_${DateTime.now().millisecondsSinceEpoch}';
      await boot.execute('create schema $schema');
      await boot.close();
      c1 = await open();
      c2 = await open();
      migrations = Migrator.load('${findProjectRoot()}/db/migrations');
      await Migrator(c1).migrate(migrations);
      final assets = AssetRepo(c1);
      assetA = (await assets.create(const Asset(
              userId: me, name: 'ETF A', symbol: 'AAA', exchange: 'TESTX', currency: 'KRW', assetClass: AssetClass.krEtf)))
          .id!;
      assetB = (await assets.create(const Asset(
              userId: me, name: 'ETF B', symbol: 'BBB', exchange: 'TESTX', currency: 'KRW', assetClass: AssetClass.krEtf)))
          .id!;
    });

    tearDownAll(() async {
      await c2.close();
      await c1.execute('drop schema if exists $schema cascade');
      await c1.execute('drop schema if exists ${schema}_private cascade'); // 0005 비공개 스키마
      await c1.close();
    });

    test('0003 적용 기록: 체크섬·실행자·실행 시간', () async {
      final r = await c1.execute(
          "select checksum, applied_by, execution_ms from schema_migrations where version = '0003'");
      expect(r.first[0], migrations.firstWhere((m) => m.version == '0003').checksum);
      expect(r.first[1], isNotNull);
      expect(r.first[2], isA<int>());
    });

    for (final immediate in [false, true]) {
      test('동시 저장: 두 세션이 예산을 넘는 항목을 동시에 저장(${immediate ? '즉시 검사' : '커밋 시 검사'}) × $_repeat',
          () async {
        for (var i = 0; i < _repeat; i++) {
          final plan = await newPlan(100);
          final (ea, eb) = await race(
            (s) => insertItem(s, plan, assetA, 60),
            (s) => insertItem(s, plan, assetB, 60),
            immediate: immediate,
          );
          final st = await planState(plan);
          expect(st.sum, lessThanOrEqualTo(st.budget), reason: '반복 $i: 예산 초과 저장');
          expect([ea, eb].where((e) => e == null).length, 1, reason: '반복 $i: 정확히 하나만 성공');
          expect([ea, eb].where(isCheckViolation).length, 1, reason: '반복 $i: 하나는 예산 검사로 거부');
        }
      });
    }

    test('동시 실행: 항목 추가(80) 중에 예산을 50으로 낮춤 × $_repeat', () async {
      for (var i = 0; i < _repeat; i++) {
        final plan = await newPlan(100);
        final (ea, eb) = await race(
          (s) => insertItem(s, plan, assetA, 80),
          (s) => s.execute(Sql.named('update monthly_plan set budget = 50 where id = @p::uuid'),
              parameters: {'p': plan}),
        );
        final st = await planState(plan);
        expect(ea, isNull, reason: '먼저 시작한 항목 추가는 성공');
        expect(isCheckViolation(eb), isTrue, reason: '예산 인하는 합계 80 때문에 거부');
        expect((st.sum, st.budget), (80, 100));
      }
    });

    test('동시 실행: 예산을 50으로 낮추는 중에 항목(80) 추가 × $_repeat', () async {
      for (var i = 0; i < _repeat; i++) {
        final plan = await newPlan(100);
        final (ea, eb) = await race(
          (s) => s.execute(Sql.named('update monthly_plan set budget = 50 where id = @p::uuid'),
              parameters: {'p': plan}),
          (s) => insertItem(s, plan, assetA, 80),
        );
        final st = await planState(plan);
        expect(ea, isNull);
        expect(isCheckViolation(eb), isTrue, reason: '새 예산 50을 기준으로 거부');
        expect((st.sum, st.budget), (0, 50));
      }
    });

    test('동시 실행: 승인 중에 항목 추가 → 추가 거부 × $_repeat', () async {
      for (var i = 0; i < _repeat; i++) {
        final plan = await newPlan(100);
        final (ea, eb) = await race(
          (s) => s.execute(Sql.named(
              "update monthly_plan set status = 'approved', approved_at = now() where id = @p::uuid"),
              parameters: {'p': plan}),
          (s) => insertItem(s, plan, assetA, 10),
        );
        final st = await planState(plan);
        expect(ea, isNull);
        expect(isCheckViolation(eb), isTrue, reason: '승인된 계획에 항목 추가 불가');
        expect((st.status, st.items), ('approved', 0));
      }
    });

    test('동시 실행: 항목 추가 중에 승인 → 둘 다 성공, 이후 수정 불가 × $_repeat', () async {
      for (var i = 0; i < _repeat; i++) {
        final plan = await newPlan(100);
        final (ea, eb) = await race(
          (s) => insertItem(s, plan, assetA, 10),
          (s) => s.execute(Sql.named(
              "update monthly_plan set status = 'approved', approved_at = now() where id = @p::uuid"),
              parameters: {'p': plan}),
        );
        expect((ea, eb), (null, null));
        final st = await planState(plan);
        expect((st.status, st.items), ('approved', 1));
        final late = await attempt(() => c1.runTx((s) => insertItem(s, plan, assetB, 1)));
        expect(isCheckViolation(late), isTrue);
      }
    });

    test('예산 인하: 합계보다 낮추면 거부, 합계 이상·인상은 허용', () async {
      final plan = await newPlan(100);
      await c1.runTx((s) => insertItem(s, plan, assetA, 70));
      Future<void> setBudget(int b) => c1.execute(
          Sql.named('update monthly_plan set budget = @b where id = @p::uuid'), parameters: {'b': b, 'p': plan});
      expect(isCheckViolation(await attempt(() => setBudget(69))), isTrue);
      await setBudget(70);
      await setBudget(120);
      expect((await planState(plan)).budget, 120);
    });

    test('다른 사용자의 계좌를 참조하는 거래는 거부', () async {
      final acc = await AccountRepo(c1).create(
          const Account(userId: me, name: 'A 계좌', institution: '테스트', type: AccountType.brokerage));
      final e = await attempt(() => TxnRepo(c1).create(Txn(
          userId: other, accountId: acc.id!, type: TxnType.deposit,
          tradeDate: DateTime(2030, 1, 1), currency: 'KRW', grossAmount: Decimal.one)));
      expect(e, isA<ServerException>().having((x) => x.code, 'code', '23503'));
      // 본인 계좌는 정상
      await TxnRepo(c1).create(Txn(
          userId: me, accountId: acc.id!, type: TxnType.deposit,
          tradeDate: DateTime(2030, 1, 1), currency: 'KRW', grossAmount: Decimal.one));
    });

    test('다른 사용자의 자산을 참조하는 거래는 거부', () async {
      final otherAcc = await AccountRepo(c1).create(
          const Account(userId: other, name: 'B 계좌', institution: '테스트', type: AccountType.brokerage));
      final e = await attempt(() => TxnRepo(c1).create(Txn(
          userId: other, accountId: otherAcc.id!, assetId: assetA, type: TxnType.buy,
          tradeDate: DateTime(2030, 1, 2), quantity: Decimal.one, price: Decimal.one, currency: 'KRW')));
      expect(e, isA<ServerException>().having((x) => x.code, 'code', '23503'));
    });

    test('종목코드 없는 예금 여러 건 등록, 코드가 있으면 중복 방지', () async {
      final repo = AssetRepo(c1);
      for (final n in ['A은행 정기예금', 'B은행 정기예금', 'C은행 적금']) {
        await repo.create(Asset(userId: me, name: n, currency: 'KRW', assetClass: AssetClass.cashEquivalent));
      }
      expect((await repo.list(me)).where((a) => a.symbol == null).length, 3);
      // 같은 거래소·같은 코드는 거부, 거래소가 다르면 허용, 거래소 없음끼리도 중복 거부
      const dup = Asset(userId: me, name: '중복', symbol: 'AAA', exchange: 'TESTX', currency: 'KRW', assetClass: AssetClass.krEtf);
      expect(await attempt(() => repo.create(dup)), isA<ServerException>());
      await repo.create(const Asset(userId: me, name: '다른 거래소', symbol: 'AAA', exchange: 'OTHER', currency: 'KRW', assetClass: AssetClass.krEtf));
      await repo.create(const Asset(userId: me, name: '거래소 없음', symbol: 'ZZZ', currency: 'KRW', assetClass: AssetClass.other));
      expect(await attempt(() => repo.create(const Asset(
          userId: me, name: '거래소 없음 2', symbol: 'ZZZ', currency: 'KRW', assetClass: AssetClass.other))), isA<ServerException>());
      // 다른 사용자는 같은 코드 가능
      await repo.create(const Asset(userId: other, name: '남의 것', symbol: 'AAA', exchange: 'TESTX', currency: 'KRW', assetClass: AssetClass.krEtf));
    });

    test('트랜잭션 실패 시 전부 되돌림(앞서 넣은 계좌도 남지 않음)', () async {
      final before = (await AccountRepo(c1).list(me)).length;
      final e = await attempt(() => c1.runTx((s) async {
            final acc = await AccountRepo(s).create(
                const Account(userId: me, name: '되돌림 계좌', institution: '테스트', type: AccountType.bank));
            // 매수인데 수량 없음 → 거부
            await TxnRepo(s).create(Txn(
                userId: me, accountId: acc.id!, assetId: assetA, type: TxnType.buy,
                tradeDate: DateTime(2030, 1, 3), price: Decimal.one, currency: 'KRW'));
          }));
      expect(e, isA<ServerException>());
      expect((await AccountRepo(c1).list(me)).length, before);
    });

    test('마이그레이션 실패 시 그 파일 전체를 되돌리고 기록하지 않음', () async {
      final bad = Migration('9999', 'broken', 'create table rollback_probe (x int);\nselect * from no_such_table;');
      await expectLater(Migrator(c1).migrate([...migrations, bad]), throwsA(isA<ServerException>()));
      final probe = await c1.execute(Sql.named(
          "select count(*) from information_schema.tables where table_schema = @s and table_name = 'rollback_probe'"),
          parameters: {'s': schema});
      expect(probe.first[0], 0);
      final rec = await c1.execute("select count(*) from schema_migrations where version = '9999'");
      expect(rec.first[0], 0);
    });

    test('승인 목록과 대기 목록이 다르면 아무것도 적용하지 않음', () async {
      final extra = Migration('9998', 'extra', 'create table only_probe (x int);');
      await expectLater(
          Migrator(c1).migrate([...migrations, extra], only: ['9997']), throwsStateError);
      final probe = await c1.execute(Sql.named(
          "select count(*) from information_schema.tables where table_schema = @s and table_name = 'only_probe'"),
          parameters: {'s': schema});
      expect(probe.first[0], 0);
    });

    test('유휴 트랜잭션 제한: 새 연결의 기본값이 60초', () async {
      final c = await open();
      final r = await c.execute('show idle_in_transaction_session_timeout');
      await c.close();
      expect(r.first[0], '1min');
    });

    test('반복 검증 전체에서 교착 상태 0건', () {
      expect(deadlocks, 0);
    });
  });
}
