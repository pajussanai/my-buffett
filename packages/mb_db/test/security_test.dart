// Phase 3 보안 테스트(0004 소유권 일치, 0005 인증 컨텍스트·역할·RLS). docs/phase3-security.md
//
// 매번 임시 스키마(mb_stest_<시각>)에 0001~0005 를 적용하고(0005 는 비공개 스키마 <스키마>_private 를 만든다),
// 각 테스트는 한 트랜잭션 안에서 실행한 뒤 예외로 되돌린다. mb_api·mb_ingest 로 바꾸기 위한 역할 구성원
// 부여도 그 트랜잭션 안에서만 한다. 끝나면 두 스키마를 지운다. 마지막 테스트는 실제 public 스키마의
// 적용 상태를 읽기만 한다(0005 가 적용된 DB 에서만).
//
//   cd packages/mb_db && dart test test/security_test.dart
import 'dart:io';

import 'package:mb_db/mb_db.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

/// 0004 이후 user_id 가 있는 사용자 데이터 표 20개
const userTables = [
  'settings_history', 'account', 'asset', 'analysis_run', 'monthly_plan', 'target_allocation',
  'risk_policy', 'snapshot_daily', 'monthly_summary', 'txn', 'txn_revision', 'benchmark', 'watchlist',
  'snapshot_position', 'plan_item', 'asset_opinion', 'evidence', 'opinion_outcome', 'manual_valuation',
  'price_daily',
];

/// 0004 복합 외래키: 표.이름 → (참조 표, 열, ON DELETE, SET NULL 대상 열)
const expectedFks = <String, (String, List<String>, String, List<String>?)>{
  'txn.txn_account_owner_fk': ('account', ['account_id', 'user_id'], 'r', null),
  'txn.txn_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'r', null),
  'txn.txn_plan_item_owner_fk': ('plan_item', ['plan_item_id', 'user_id'], 'n', ['plan_item_id']),
  'txn_revision.txn_revision_txn_owner_fk': ('txn', ['txn_id', 'user_id'], 'c', null),
  'price_daily.price_daily_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'c', null),
  'manual_valuation.manual_valuation_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'c', null),
  'benchmark.benchmark_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'c', null),
  'watchlist.watchlist_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'c', null),
  'evidence.evidence_run_owner_fk': ('analysis_run', ['run_id', 'user_id'], 'c', null),
  'evidence.evidence_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'n', ['asset_id']),
  'asset_opinion.asset_opinion_run_owner_fk': ('analysis_run', ['run_id', 'user_id'], 'c', null),
  'asset_opinion.asset_opinion_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'c', null),
  'opinion_outcome.opinion_outcome_opinion_owner_fk': ('asset_opinion', ['opinion_id', 'user_id'], 'c', null),
  'monthly_plan.monthly_plan_run_owner_fk': ('analysis_run', ['run_id', 'user_id'], 'n', ['run_id']),
  'plan_item.plan_item_plan_owner_fk': ('monthly_plan', ['plan_id', 'user_id'], 'c', null),
  'plan_item.plan_item_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'r', null),
  'plan_item.plan_item_opinion_owner_fk': ('asset_opinion', ['opinion_id', 'user_id'], 'n', ['opinion_id']),
  'snapshot_position.snapshot_position_account_owner_fk': ('account', ['account_id', 'user_id'], 'c', null),
  'snapshot_position.snapshot_position_asset_owner_fk': ('asset', ['asset_id', 'user_id'], 'c', null),
};

/// 0008(mb_api 최소 권한, 현재 db/drafts 초안) 목표 권한. S=SELECT I=INSERT U=UPDATE D=DELETE, '' = 없음.
/// db/drafts/0008_mb_api_least_privilege.sql 의 target 과 같아야 한다. 0008 이 db/migrations 에 들어오면
/// 아래 시험들이 이 표를 기대값으로 쓴다(그 전에는 0005·0007 의 넓은 권한을 기대한다).
const api0008Target = <String, String>{
  'account': 'SIUD', 'asset': 'SIUD', 'plan_item': 'SIUD',
  'txn': 'SIU',
  'price_daily': 'SIU', 'settings_history': 'SIU', 'risk_policy': 'SIU', 'monthly_plan': 'SIU',
  'target_allocation': 'SID',
  'txn_revision': 'I',
  'data_source': 'S', 'fx_daily': 'S', 'instrument': 'S', 'instrument_price_daily': 'S',
  'analysis_run': '', 'asset_opinion': '', 'benchmark': '', 'evidence': '', 'manual_valuation': '',
  'monthly_summary': '', 'opinion_outcome': '', 'snapshot_daily': '', 'snapshot_position': '', 'watchlist': '',
  'ingest_log': '', 'schema_migrations': '',
};

/// 0008 이 적용 대상(db/migrations)에 있는가. 임시 스키마에는 db/migrations 전체가 적용된다.
bool has0008() => Migrator.load('${findProjectRoot()}/db/migrations').any((m) => m.version == '0008');

class _Rollback implements Exception {}

void main() {
  // DB 없이 실행: 시험의 0008 기대값이 SQL(초안 또는 옮긴 마이그레이션)의 target 과 같은지
  test('0008 목표 권한 표: 시험 기대값 = SQL target', () {
    final root = findProjectRoot();
    final file = [
      File('$root/db/migrations/0008_mb_api_least_privilege.sql'),
      File('$root/db/drafts/0008_mb_api_least_privilege.sql'),
    ].firstWhere((f) => f.existsSync());
    final body = RegExp(r'target constant jsonb := jsonb_build_object\(([\s\S]*?)\);').firstMatch(file.readAsStringSync())!.group(1)!;
    final sqlTarget = {for (final m in RegExp(r"'([a-z_]+)',\s*'([SIUD]*)'").allMatches(body)) m.group(1)!: m.group(2)!};
    expect(sqlTarget, api0008Target);
    expect(api0008Target.keys.toSet().containsAll(userTables), isTrue);
  });

  String? url;
  try {
    url = loadDatabaseUrl(DbEnv.test);
  } on StateError {
    url = null;
  }

  group('보안(0004·0005)', skip: url == null ? 'DATABASE_URL_TEST 없음 — 건너뜀' : false, () {
    late Connection conn;
    late String schema;
    late String priv;

    setUpAll(() async {
      conn = await openDatabase(url!);
      schema = 'mb_stest_${DateTime.now().millisecondsSinceEpoch}';
      priv = '${schema}_private';
      await conn.execute('create schema $schema');
      await conn.execute('set search_path to $schema, public');
      await Migrator(conn).migrate(Migrator.load('${findProjectRoot()}/db/migrations'));
    });

    tearDownAll(() async {
      await conn.execute('drop schema if exists $schema cascade');
      await conn.execute('drop schema if exists $priv cascade');
      await conn.close();
    });

    /// 한 트랜잭션 안에서 실행하고 무조건 되돌린다.
    Future<T> rolledBack<T>(Future<T> Function(TxSession tx) body) async {
      late T out;
      try {
        await conn.runTx((tx) async {
          await tx.execute('grant mb_api, mb_ingest to current_user'); // 역할 전환용(되돌려짐)
          out = await body(tx);
          throw _Rollback();
        });
      } on _Rollback {
        // 항상 여기로 온다
      }
      return out;
    }

    Future<Object?> one(TxSession tx, String sql, [Map<String, Object?>? p]) async =>
        (await tx.execute(p == null ? sql : Sql.named(sql), parameters: p)).first.first;
    Future<String> id(TxSession tx, String sql, [Map<String, Object?>? p]) async => (await one(tx, sql, p)) as String;

    /// 실패해야 하는 문장. 저장점으로 감싸 트랜잭션을 계속 쓴다. SQLSTATE 를 돌려준다.
    Future<String> fails(TxSession tx, String sql, [Map<String, Object?>? p]) async {
      await tx.execute('savepoint chk');
      try {
        await tx.execute(p == null ? sql : Sql.named(sql), parameters: p);
      } on ServerException catch (e) {
        await tx.execute('rollback to savepoint chk');
        return e.code ?? '?';
      }
      await tx.execute('rollback to savepoint chk');
      fail('성공하면 안 되는 문장이 성공함: $sql');
    }

    Future<void> asApi(TxSession tx) => tx.execute('set local role mb_api');
    Future<void> asIngest(TxSession tx) => tx.execute('set local role mb_ingest');
    Future<void> asOwner(TxSession tx) => tx.execute('reset role');
    Future<Object?> begin(TxSession tx, String? uid, int? authTime) =>
        one(tx, 'select mb_begin_request(@u, @t, false)', {'u': uid, 't': authTime});
    Future<void> addUser(TxSession tx, String uid, String status, [int revokedAfter = 0]) => tx.execute(
        Sql.named('insert into $priv.app_user (uid, status, revoked_after) values (@u, @s, @r)'),
        parameters: {'u': uid, 's': status, 'r': revokedAfter});
    int nowSec() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

    /// 사용자 [u] 의 데이터를 20개 표 모두에 한 행 이상 만든다(소유자 권한).
    Future<Map<String, String>> seedGraph(TxSession tx, String u, {bool approved = false}) async {
      await tx.execute("insert into data_source (id, name, kind) values ('t', 't', 'price') on conflict do nothing");
      final p = {'u': u};
      final ids = <String, String>{};
      await tx.execute(Sql.named("insert into settings_history (user_id, effective_month) values (@u, '2026-01-01')"), parameters: p);
      ids['account'] = await id(tx, "insert into account (user_id, name, institution, account_type) values (@u, 'a', 'b', 'bank') returning id::text", p);
      ids['asset'] = await id(tx, "insert into asset (user_id, name, currency, asset_class) values (@u, 'x', 'KRW', 'kr_etf') returning id::text", p);
      ids['run'] = await id(tx, "insert into analysis_run (user_id, plan_month, runner, prompt_version, input_hash, input_bundle, status) "
          "values (@u, '2026-12-01', 'none', 'v', 'h', '{}', 'validated') returning id::text", p);
      ids['opinion'] = await id(tx, "insert into asset_opinion (run_id, asset_id, action, factor_scores, data_coverage, rationale) "
          "values (@r::uuid, @a::uuid, 'maintain', '{}', 0.5, 'r') returning id::text", {'r': ids['run'], 'a': ids['asset']});
      await tx.execute(Sql.named("insert into evidence (id, run_id, kind, asset_id, key, value, as_of, source_id) "
          "values ('E1', @r::uuid, 'k', @a::uuid, 'k', 'v', '2026-11-01', 't')"), parameters: {'r': ids['run'], 'a': ids['asset']});
      await tx.execute(Sql.named('insert into opinion_outcome (opinion_id, horizon_months) values (@o::uuid, 1)'), parameters: {'o': ids['opinion']});
      ids['plan'] = await id(tx, "insert into monthly_plan (user_id, plan_month, budget, method, engine_version, run_id) "
          "values (@u, '2026-12-01', 100, 'rules', 't', @r::uuid) returning id::text", {'u': u, 'r': ids['run']});
      ids['item'] = await id(tx, "insert into plan_item (plan_id, asset_id, action, recommended_amount, opinion_id) "
          "values (@p::uuid, @a::uuid, 'increase', 10, @o::uuid) returning id::text", {'p': ids['plan'], 'a': ids['asset'], 'o': ids['opinion']});
      ids['txn'] = await id(tx, "insert into txn (user_id, account_id, asset_id, txn_type, trade_date, quantity, price, currency, plan_item_id) "
          "values (@u, @ac::uuid, @a::uuid, 'buy', '2026-11-02', 1, 1, 'KRW', @i::uuid) returning id::text",
          {'u': u, 'ac': ids['account'], 'a': ids['asset'], 'i': ids['item']});
      await tx.execute(Sql.named("update txn set memo = 'm' where id = @t::uuid"), parameters: {'t': ids['txn']}); // → txn_revision
      await tx.execute(Sql.named("insert into target_allocation (user_id, effective_month, asset_class, target_weight) values (@u, '2026-01-01', 'kr_etf', 0.5)"), parameters: p);
      await tx.execute(Sql.named("insert into risk_policy (user_id, effective_month) values (@u, '2026-01-01')"), parameters: p);
      await tx.execute(Sql.named("insert into benchmark (user_id, asset_class, asset_id) values (@u, 'kr_etf', @a::uuid)"), parameters: {'u': u, 'a': ids['asset']});
      await tx.execute(Sql.named('insert into watchlist (user_id, asset_id) values (@u, @a::uuid)'), parameters: {'u': u, 'a': ids['asset']});
      await tx.execute(Sql.named("insert into snapshot_daily (user_id, snap_date, total_value, cash_value, invested_value, external_flow, net_contribution, engine_version) "
          "values (@u, '2026-11-02', 0, 0, 0, 0, 0, 't')"), parameters: p);
      await tx.execute(Sql.named("insert into snapshot_position (user_id, snap_date, account_id, asset_id, quantity, cost_local, cost_krw) "
          "values (@u, '2026-11-02', @ac::uuid, @a::uuid, 1, 1, 1)"), parameters: {'u': u, 'ac': ids['account'], 'a': ids['asset']});
      await tx.execute(Sql.named("insert into monthly_summary (user_id, month, engine_version) values (@u, '2026-11-01', 't')"), parameters: p);
      await tx.execute(Sql.named("insert into manual_valuation (asset_id, valuation_date, value, currency) values (@a::uuid, '2026-11-02', 1, 'KRW')"), parameters: {'a': ids['asset']});
      await tx.execute(Sql.named("insert into price_daily (asset_id, price_date, close, currency, source_id, as_of) values (@a::uuid, '2026-11-02', 1, 'KRW', 't', now())"), parameters: {'a': ids['asset']});
      if (approved) {
        await tx.execute(Sql.named("update monthly_plan set status = 'approved', approved_at = now() where id = @p::uuid"), parameters: {'p': ids['plan']});
      }
      return ids;
    }

    Future<Map<String, int>> countsFor(TxSession tx, String u) async => {
          for (final t in userTables)
            t: (await one(tx, 'select count(*)::int from $t where user_id = @u', {'u': u})) as int,
        };

    // ───────────────────────── 0004 ─────────────────────────
    test('0004 복합 외래키 전체: 19개, 모두 (참조열, user_id)·ON UPDATE CASCADE·DEFERRABLE, ON DELETE·SET NULL 열 일치, 사용자 표 사이 단일 외래키 없음', () async {
      final rows = await rolledBack((tx) async => tx.execute(Sql.named('''
        select cl.relname::text, con.conname::text, rf.relname::text, con.confupdtype::text, con.confdeltype::text,
               con.condeferrable, con.condeferred,
               (select array_agg(a.attname::text order by k.ord) from unnest(con.conkey) with ordinality k(n, ord)
                  join pg_attribute a on a.attrelid = con.conrelid and a.attnum = k.n),
               (select array_agg(a.attname::text) from unnest(con.confdelsetcols) k(n)
                  join pg_attribute a on a.attrelid = con.conrelid and a.attnum = k.n)
          from pg_constraint con join pg_class cl on cl.oid = con.conrelid join pg_class rf on rf.oid = con.confrelid
         where con.contype = 'f' and con.connamespace = @s::regnamespace and rf.relname not in ('data_source', 'instrument') -- 공용 표 참조 제외(0007 은 별도 시험)
          '''),
          parameters: {'s': schema}));
      final actual = {for (final r in rows) '${r[0]}.${r[1]}': r};
      expect(actual.keys.toSet(), expectedFks.keys.toSet(), reason: '사용자 표 사이 외래키 목록');
      for (final e in expectedFks.entries) {
        final r = actual[e.key]!;
        expect(r[2], e.value.$1, reason: '${e.key} 참조 표');
        expect(r[3], 'c', reason: '${e.key} ON UPDATE CASCADE');
        expect(r[4], e.value.$3, reason: '${e.key} ON DELETE');
        expect(r[5], isTrue, reason: '${e.key} DEFERRABLE');
        expect(r[6], isFalse, reason: '${e.key} INITIALLY IMMEDIATE');
        expect(r[7], e.value.$2, reason: '${e.key} 열');
        expect(r[8], e.value.$4, reason: '${e.key} SET NULL 대상 열');
      }
    });

    test('0004 교차 사용자 참조: 19개 외래키 각각 다른 사용자의 부모를 가리키면 23503, 소유자 자동 채움도 우회 못 함', () async {
      final r = await rolledBack((tx) async {
        final a = await seedGraph(tx, 'A');
        final b = await seedGraph(tx, 'B');
        final assetB2 = await id(tx, "insert into asset (user_id, name, currency, asset_class) values ('B', 'y', 'KRW', 'bond') returning id::text");
        final cases = <String, (String, Map<String, Object?>)>{
          'txn→account': ("insert into txn (user_id, account_id, txn_type, trade_date, currency, gross_amount) values ('B', @x::uuid, 'deposit', '2026-11-03', 'KRW', 1)", {'x': a['account']}),
          'txn→asset': ("insert into txn (user_id, account_id, asset_id, txn_type, trade_date, quantity, price, currency) values ('B', @ac::uuid, @x::uuid, 'buy', '2026-11-03', 1, 1, 'KRW')", {'ac': b['account'], 'x': a['asset']}),
          'txn→plan_item': ("insert into txn (user_id, account_id, txn_type, trade_date, currency, gross_amount, plan_item_id) values ('B', @ac::uuid, 'deposit', '2026-11-03', 'KRW', 1, @x::uuid)", {'ac': b['account'], 'x': a['item']}),
          'txn_revision→txn': ("insert into txn_revision (txn_id, user_id, before_row) values (@x::uuid, 'B', '{}')", {'x': a['txn']}),
          'price_daily→asset': ("insert into price_daily (user_id, asset_id, price_date, close, currency, source_id, as_of) values ('B', @x::uuid, '2026-11-09', 1, 'KRW', 't', now())", {'x': a['asset']}),
          'manual_valuation→asset': ("insert into manual_valuation (user_id, asset_id, valuation_date, value, currency) values ('B', @x::uuid, '2026-11-09', 1, 'KRW')", {'x': a['asset']}),
          'benchmark→asset': ("insert into benchmark (user_id, asset_class, asset_id) values ('B', 'bond', @x::uuid)", {'x': a['asset']}),
          'watchlist→asset': ("insert into watchlist (user_id, asset_id) values ('B', @x::uuid)", {'x': a['asset']}),
          'evidence→run': ("insert into evidence (id, user_id, run_id, kind, key, value, as_of, source_id) values ('E9', 'B', @x::uuid, 'k', 'k', 'v', '2026-11-01', 't')", {'x': a['run']}),
          'evidence→asset': ("insert into evidence (id, user_id, run_id, kind, asset_id, key, value, as_of, source_id) values ('E9', 'B', @r::uuid, 'k', @x::uuid, 'k', 'v', '2026-11-01', 't')", {'r': b['run'], 'x': a['asset']}),
          'asset_opinion→run': ("insert into asset_opinion (user_id, run_id, asset_id, action, factor_scores, data_coverage, rationale) values ('B', @x::uuid, @as::uuid, 'maintain', '{}', 0.5, 'r')", {'x': a['run'], 'as': b['asset']}),
          'asset_opinion→asset': ("insert into asset_opinion (user_id, run_id, asset_id, action, factor_scores, data_coverage, rationale) values ('B', @r::uuid, @x::uuid, 'maintain', '{}', 0.5, 'r')", {'r': b['run'], 'x': a['asset']}),
          'opinion_outcome→opinion': ("insert into opinion_outcome (user_id, opinion_id, horizon_months) values ('B', @x::uuid, 3)", {'x': a['opinion']}),
          'monthly_plan→run': ("insert into monthly_plan (user_id, plan_month, budget, method, engine_version, run_id) values ('B', '2027-01-01', 1, 'rules', 't', @x::uuid)", {'x': a['run']}),
          'plan_item→plan': ("insert into plan_item (user_id, plan_id, asset_id, action, recommended_amount) values ('B', @x::uuid, @as::uuid, 'increase', 1)", {'x': a['plan'], 'as': assetB2}),
          'plan_item→asset': ("insert into plan_item (user_id, plan_id, asset_id, action, recommended_amount) values ('B', @p::uuid, @x::uuid, 'increase', 1)", {'p': b['plan'], 'x': a['asset']}),
          'plan_item→opinion': ("insert into plan_item (user_id, plan_id, asset_id, action, recommended_amount, opinion_id) values ('B', @p::uuid, @as::uuid, 'increase', 1, @x::uuid)", {'p': b['plan'], 'as': assetB2, 'x': a['opinion']}),
          'snapshot_position→account': ("insert into snapshot_position (user_id, snap_date, account_id, asset_id, quantity, cost_local, cost_krw) values ('B', '2026-11-09', @x::uuid, @as::uuid, 1, 1, 1)", {'x': a['account'], 'as': b['asset']}),
          'snapshot_position→asset': ("insert into snapshot_position (user_id, snap_date, account_id, asset_id, quantity, cost_local, cost_krw) values ('B', '2026-11-09', @ac::uuid, @x::uuid, 1, 1, 1)", {'ac': b['account'], 'x': a['asset']}),
          // user_id 를 주지 않으면 계획(A)의 소유자로 채워지지만, 자산이 B 것이면 외래키가 거부
          'plan_item 자동채움→asset': ("insert into plan_item (plan_id, asset_id, action, recommended_amount) values (@p::uuid, @x::uuid, 'increase', 1)", {'p': a['plan'], 'x': assetB2}),
        };
        return {for (final c in cases.entries) c.key: await fails(tx, c.value.$1, c.value.$2)};
      });
      for (final e in r.entries) {
        expect(e.value, '23503', reason: e.key);
      }
      expect(r.length, 20);
    });

    test('0004 NULL 허용 외래키 삭제: 참조 열만 NULL, user_id 유지, 하위 CASCADE', () async {
      final r = await rolledBack((tx) async {
        final a = await seedGraph(tx, 'A');
        final out = <String, Object?>{};
        // evidence.asset_id: 근거만 참조하는 자산 삭제
        final assetX = await id(tx, "insert into asset (user_id, name, currency, asset_class) values ('A', 'only-evidence', 'KRW', 'bond') returning id::text");
        await tx.execute(Sql.named("insert into evidence (id, run_id, kind, asset_id, key, value, as_of, source_id) values ('E2', @r::uuid, 'k', @x::uuid, 'k', 'v', '2026-11-01', 't')"),
            parameters: {'r': a['run'], 'x': assetX});
        await tx.execute(Sql.named('delete from asset where id = @x::uuid'), parameters: {'x': assetX});
        out['evidence'] = (await tx.execute("select asset_id is null, user_id from evidence where id = 'E2'")).first;
        // plan_item.opinion_id: 의견 삭제 → 항목의 opinion_id 만 NULL, 결과(opinion_outcome)는 CASCADE 삭제
        await tx.execute(Sql.named('delete from asset_opinion where id = @o::uuid'), parameters: {'o': a['opinion']});
        out['plan_item'] = (await tx.execute(Sql.named('select opinion_id is null, user_id from plan_item where id = @i::uuid'), parameters: {'i': a['item']})).first;
        out['outcome'] = await one(tx, 'select count(*)::int from opinion_outcome');
        // txn.plan_item_id: 계획 항목 삭제 → 거래의 plan_item_id 만 NULL
        await tx.execute(Sql.named('delete from plan_item where id = @i::uuid'), parameters: {'i': a['item']});
        out['txn'] = (await tx.execute(Sql.named('select plan_item_id is null, user_id from txn where id = @t::uuid'), parameters: {'t': a['txn']})).first;
        // monthly_plan.run_id: 분석 실행 삭제 → 계획의 run_id 만 NULL, 근거는 CASCADE 삭제
        await tx.execute(Sql.named('delete from analysis_run where id = @r::uuid'), parameters: {'r': a['run']});
        out['plan'] = (await tx.execute(Sql.named('select run_id is null, user_id from monthly_plan where id = @p::uuid'), parameters: {'p': a['plan']})).first;
        out['evidenceLeft'] = await one(tx, 'select count(*)::int from evidence');
        return out;
      });
      for (final k in ['evidence', 'plan_item', 'txn', 'plan']) {
        expect(r[k], [true, 'A'], reason: k);
      }
      expect(r['outcome'], 0);
      expect(r['evidenceLeft'], 0);
    });

    test('UID 교체(rotate_uid): 20개 표 소유권 CASCADE 이전, 다른 사용자 불변, 수정 이력 추가 없음, 승인된 계획도 이전, app_user 상태 전환', () async {
      final r = await rolledBack((tx) async {
        await seedGraph(tx, 'A', approved: true);
        await seedGraph(tx, 'B');
        await addUser(tx, 'A', 'active');
        final beforeA = await countsFor(tx, 'A');
        final beforeB = await countsFor(tx, 'B');
        final moved = await one(tx, "select $priv.rotate_uid('A', 'A2')");
        return {
          'beforeA': beforeA, 'beforeB': beforeB, 'moved': moved,
          'afterA': await countsFor(tx, 'A'), 'afterA2': await countsFor(tx, 'A2'), 'afterB': await countsFor(tx, 'B'),
          'users': {for (final x in await tx.execute("select uid, status, revoked_after > 0 from $priv.app_user")) x[0]: [x[1], x[2]]},
          'approved': await one(tx, "select status from monthly_plan where user_id = 'A2'"),
        };
      });
      final beforeA = r['beforeA'] as Map<String, int>;
      expect(beforeA.values.every((n) => n >= 1), isTrue, reason: '20개 표 모두 시험 데이터 있음: $beforeA');
      expect(r['afterA'], {for (final t in userTables) t: 0}, reason: '기존 UID 행 0');
      expect(r['afterA2'], beforeA, reason: '새 UID 로 그대로 이전(수정 이력 추가 없음 포함)');
      expect(r['afterB'], r['beforeB'], reason: '다른 사용자 불변');
      expect(r['moved'], beforeA.values.reduce((a, b) => a + b));
      expect(r['users'], {'A': ['disabled', true], 'A2': ['active', false]});
      expect(r['approved'], 'approved');
    });

    test('UID 교체 실패 시 전체 롤백: 데이터 이전 후 마지막 등록 단계 실패 / 사전 검사 실패', () async {
      final r = await rolledBack((tx) async {
        await seedGraph(tx, 'A');
        await addUser(tx, 'A', 'active');
        await addUser(tx, 'D', 'deleted');
        final before = await countsFor(tx, 'A');
        // 빈 UID: 사전 검사는 통과 → 모든 표 이전 → 마지막 app_user 등록에서 CHECK 위반 → 함수 전체 되돌림
        final lateFail = await fails(tx, "select $priv.rotate_uid('A', '')");
        await tx.execute('set constraints all immediate');
        final afterLate = await countsFor(tx, 'A');
        final emptyOwner = await countsFor(tx, '');
        final stateLate = await one(tx, "select status || ':' || revoked_after from $priv.app_user where uid = 'A'");
        final existing = await fails(tx, "select $priv.rotate_uid('A', 'D')");
        final missing = await fails(tx, "select $priv.rotate_uid('Z', 'N')");
        return (before, lateFail, afterLate, emptyOwner, stateLate, existing, missing);
      });
      expect(r.$2, '23514', reason: '마지막 단계 실패');
      expect(r.$3, r.$1, reason: '데이터 소유자 원상태');
      expect(r.$4.values.every((n) => n == 0), isTrue);
      expect(r.$5, 'active:0', reason: '기존 UID 비활성화도 되돌려짐');
      expect(r.$6, '22023');
      expect(r.$7, '22023');
    });

    // ───────────────────────── 0005 ─────────────────────────
    test('활성 UID 1개: 두 번째 활성 등록·비활성 재활성화 23505, 비활성·탈퇴는 여럿 허용, 잘못된 UID 거부', () async {
      final r = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active');
        await addUser(tx, 'B', 'disabled');
        await addUser(tx, 'C', 'disabled');
        await addUser(tx, 'D', 'deleted');
        return (
          await fails(tx, "insert into $priv.app_user (uid, status) values ('X', 'active')"),
          await fails(tx, "update $priv.app_user set status = 'active' where uid = 'B'"),
          await fails(tx, "insert into $priv.app_user (uid, status) values ('', 'disabled')"),
          await fails(tx, "insert into $priv.app_user (uid, status) values ('Y', 'admin')"),
          await fails(tx, "insert into $priv.app_user (uid, status, revoked_after) values ('Y', 'disabled', -1)"),
          await one(tx, "select count(*)::int from $priv.app_user where status = 'active'"),
        );
      });
      expect([r.$1, r.$2], ['23505', '23505']);
      expect([r.$3, r.$4, r.$5], ['23514', '23514', '23514']);
      expect(r.$6, 1);
    });

    test('mb_begin_request: 비활성·탈퇴·미등록·빈 값·NULL·음수·미래 auth_time·폐기 경계 거부, 엄격 모드 28000', () async {
      final r = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active', 1000);
        await addUser(tx, 'B', 'disabled');
        await addUser(tx, 'C', 'deleted');
        await asApi(tx);
        final out = <String, Object?>{};
        for (final (k, uid, t) in [
          ('disabled', 'B', 9999), ('deleted', 'C', 9999), ('unknown', 'X', 9999), ('empty', '', 9999),
          ('nullUid', null, 9999), ('nullTime', 'A', null), ('negative', 'A', -1), ('future', 'A', nowSec() + 3600),
          ('sameSecond', 'A', 1000), ('ok', 'A', 1001),
        ]) {
          out[k] = await begin(tx, uid, t);
          out['$k.ctx'] = await one(tx, 'select mb_current_user()');
        }
        out['strict'] = await fails(tx, "select mb_begin_request('B', 9999)");
        out['skew'] = await begin(tx, 'A', nowSec() + 200); // 5분 이내 시계 오차 허용
        return out;
      });
      expect(r['disabled'], 'disabled');
      expect(r['deleted'], 'deleted');
      expect(r['unknown'], 'unknown');
      expect(r['empty'], 'unknown');
      expect([r['nullUid'], r['nullTime'], r['negative'], r['future']], everyElement('invalid'));
      expect(r['sameSecond'], 'revoked');
      expect(r['ok'], 'ok');
      for (final k in ['disabled', 'deleted', 'unknown', 'empty', 'nullUid', 'nullTime', 'negative', 'future', 'sameSecond']) {
        expect(r['$k.ctx'], isNull, reason: k);
      }
      expect(r['ok.ctx'], 'A');
      expect(r['strict'], '28000');
      expect(r['skew'], 'ok');
    });

    test('HMAC 컨텍스트 위조 방어: 직접 set_config, 서명 바꿔치기, 다른 트랜잭션 서명 재사용 모두 무효', () async {
      final sigA = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active');
        await asApi(tx);
        expect(await begin(tx, 'A', 1001), 'ok');
        return await one(tx, "select current_setting('mb.ctx_sig')") as String;
      });
      final r = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active');
        await seedGraph(tx, 'A');
        await asApi(tx);
        final out = <String, Object?>{};
        await tx.execute(Sql.named("select set_config('mb.user_id', 'A', true), set_config('mb.ctx_sig', @s, true)"), parameters: {'s': sigA});
        out['replay'] = await one(tx, 'select mb_current_user()');
        out['replayRows'] = await one(tx, 'select count(*)::int from account');
        await tx.execute("select set_config('mb.ctx_sig', repeat('0', 64), true)");
        out['forged'] = await one(tx, 'select mb_current_user()');
        expect(await begin(tx, 'A', 1001), 'ok');
        await tx.execute("select set_config('mb.user_id', 'B', true)");
        out['swap'] = await one(tx, 'select mb_current_user()');
        out['swapInsert'] = await fails(tx, "insert into account (name, institution, account_type) values ('x', 'y', 'bank')");
        return out;
      });
      expect(r['replay'], isNull);
      expect(r['replayRows'], 0);
      expect(r['forged'], isNull);
      expect(r['swap'], isNull);
      expect(r['swapInsert'], anyOf('42501', '23502'));
    });

    test('권한 분리: 비공개 스키마·키·서명·교체 함수 접근 불가, mb_ingest 는 사용자 표·컨텍스트 함수 없음, 역할 속성·함수 보안 설정', () async {
      final r = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active');
        final out = <String, Object?>{};
        for (final role in ['mb_api', 'mb_ingest']) {
          out['$role.usage'] = await one(tx, "select has_schema_privilege('$role', '$priv', 'USAGE')");
          out['$role.sig'] = await one(tx, "select has_function_privilege('$role', '$priv.ctx_sig(text)', 'EXECUTE')");
          out['$role.rotate'] = await one(tx, "select has_function_privilege('$role', '$priv.rotate_uid(text,text)', 'EXECUTE')");
          for (final f in ['mb_begin_request(text,bigint,boolean)', 'mb_current_user()', 'mb_revoke_sessions(text,bigint,bigint)']) {
            out['$role.exec.$f'] = await one(tx, "select has_function_privilege('$role', '$schema.$f', 'EXECUTE')");
          }
          out['$role.attrs'] = (await tx.execute(
              "select rolsuper, rolbypassrls, rolcreaterole, rolcreatedb, rolreplication, rolinherit from pg_roles where rolname = '$role'")).first;
          out['$role.memberOf'] = await one(tx,
              "select count(*)::int from pg_auth_members m join pg_roles r on r.oid = m.member where r.rolname = '$role'");
          out['$role.owns'] = await one(tx, "select count(*)::int from pg_class where relowner = '$role'::regrole");
        }
        out['public.exec.begin'] = await one(tx,
            "select bool_or(acl.grantee = 0) from pg_proc p, aclexplode(p.proacl) acl where p.oid = '$schema.mb_begin_request(text,bigint,boolean)'::regprocedure");
        final ingestPrivs = <String>[];
        for (final t in userTables) {
          for (final p in ['SELECT', 'INSERT', 'UPDATE', 'DELETE']) {
            if (await one(tx, "select has_table_privilege('mb_ingest', '$schema.$t', '$p')") == true) ingestPrivs.add('$t.$p');
          }
        }
        out['ingestPrivs'] = ingestPrivs;
        out['api.txnDelete'] = await one(tx, "select has_table_privilege('mb_api', '$schema.txn', 'DELETE')");
        out['api.revUpdate'] = await one(tx, "select has_table_privilege('mb_api', '$schema.txn_revision', 'UPDATE')");
        out['api.revDelete'] = await one(tx, "select has_table_privilege('mb_api', '$schema.txn_revision', 'DELETE')");
        for (final t in ['schema_migrations', 'ingest_log']) {
          out['api.$t'] = await one(tx, "select has_table_privilege('mb_api', '$schema.$t', 'SELECT')");
        }
        for (final t in ['data_source', 'fx_daily']) {
          out['api.$t'] = await one(tx, "select has_table_privilege('mb_api', '$schema.$t', 'SELECT') and not has_table_privilege('mb_api', '$schema.$t', 'INSERT')");
        }
        out['ingest.schema_migrations'] = await one(tx, "select has_table_privilege('mb_ingest', '$schema.schema_migrations', 'SELECT')");
        // mb_api 표 권한 전체(0008 이 들어오면 목표 표와 비교)
        out['api.privs'] = {
          for (final t in api0008Target.keys)
            t: [
              for (final (c, p) in [('S', 'SELECT'), ('I', 'INSERT'), ('U', 'UPDATE'), ('D', 'DELETE'), ('T', 'TRUNCATE'), ('R', 'REFERENCES'), ('G', 'TRIGGER')])
                if (await one(tx, "select has_table_privilege('mb_api', '$schema.$t', '$p')") == true) c,
            ].join(),
        };
        // SECURITY DEFINER 함수는 search_path 가 고정되어야 하고, 교체 함수는 호출자 권한(소유자만 실행)
        out['secdef'] = {
          for (final x in await tx.execute(Sql.named('''
              select p.proname::text, p.prosecdef, coalesce(array_to_string(p.proconfig, ';'), '')
                from pg_proc p where p.pronamespace in (@s::regnamespace, @p::regnamespace)
                 and p.proname in ('ctx_sig', 'mb_begin_request', 'mb_current_user', 'mb_revoke_sessions', 'rotate_uid')'''),
              parameters: {'s': schema, 'p': priv}))
            x[0]: [x[1], x[2]],
        };
        // 실제 동작
        for (final (who, sw) in [('api', asApi), ('ingest', asIngest)]) {
          await sw(tx);
          out['$who.readKey'] = await fails(tx, 'select k from $priv.ctx_key');
          out['$who.readUsers'] = await fails(tx, 'select * from $priv.app_user');
          out['$who.reactivate'] = await fails(tx, 'update $priv.app_user set revoked_after = 0');
          out['$who.callSig'] = await fails(tx, "select $priv.ctx_sig('A')");
          out['$who.rotate'] = await fails(tx, "select $priv.rotate_uid('A', 'Z')");
          await asOwner(tx);
        }
        await asIngest(tx);
        out['ingest.selUser'] = await fails(tx, 'select count(*) from account');
        out['ingest.begin'] = await fails(tx, "select mb_begin_request('A', 1001, false)");
        await tx.execute("select set_config('mb.user_id', 'A', true)");
        out['ingest.selForged'] = await fails(tx, 'select count(*) from txn');
        out['ingest.writeLog'] = await one(tx, "insert into ingest_log (job, status) values ('security_test', 'ok') returning 1");
        out['ingest.writeFx'] = await one(tx,
            "insert into data_source (id, name, kind) values ('fxsrc', 'fx', 'fx') returning 1");
        return out;
      });
      for (final role in ['mb_api', 'mb_ingest']) {
        expect(r['$role.usage'], false, reason: '$role 비공개 스키마 USAGE');
        expect(r['$role.sig'], false);
        expect(r['$role.rotate'], false);
        expect(r['$role.attrs'], [false, false, false, false, false, false], reason: '$role 속성');
        expect(r['$role.memberOf'], 0, reason: '$role 다른 역할 구성원 아님');
        expect(r['$role.owns'], 0, reason: '$role 소유 객체 없음');
      }
      for (final f in ['mb_begin_request(text,bigint,boolean)', 'mb_current_user()', 'mb_revoke_sessions(text,bigint,bigint)']) {
        expect(r['mb_api.exec.$f'], true, reason: f);
        expect(r['mb_ingest.exec.$f'], false, reason: f);
      }
      expect(r['public.exec.begin'], isNot(true), reason: 'PUBLIC 실행 권한 없음');
      expect(r['ingestPrivs'], isEmpty);
      expect([r['api.txnDelete'], r['api.revUpdate'], r['api.revDelete']], [false, false, false]);
      expect([r['api.schema_migrations'], r['api.ingest_log'], r['ingest.schema_migrations']], [false, false, false]);
      expect([r['api.data_source'], r['api.fx_daily']], [true, true]);
      if (has0008()) {
        expect(r['api.privs'], api0008Target, reason: '0008 목표 권한');
      } else {
        final privs = r['api.privs'] as Map;
        expect(privs['txn'], 'SIU');
        expect(privs['txn_revision'], 'SI');
        for (final t in userTables.where((t) => t != 'txn' && t != 'txn_revision')) {
          expect(privs[t], 'SIUD', reason: '0005 $t');
        }
      }
      final secdef = r['secdef'] as Map;
      for (final f in ['ctx_sig', 'mb_begin_request', 'mb_current_user', 'mb_revoke_sessions']) {
        expect(secdef[f][0], true, reason: '$f SECURITY DEFINER');
        expect(secdef[f][1], 'search_path=pg_catalog, $priv, pg_temp', reason: '$f search_path 고정');
      }
      expect(secdef['rotate_uid'][0], false, reason: '교체 함수는 호출자 권한');
      for (final who in ['api', 'ingest']) {
        for (final k in ['readKey', 'readUsers', 'reactivate', 'callSig', 'rotate']) {
          expect(r['$who.$k'], '42501', reason: '$who.$k');
        }
      }
      expect([r['ingest.selUser'], r['ingest.begin'], r['ingest.selForged']], ['42501', '42501', '42501']);
      expect([r['ingest.writeLog'], r['ingest.writeFx']], [1, 1]);
    });

    test('0007 공용 시세: mb_api 읽기만, mb_ingest 읽기·추가·수정(삭제·사용자 표 없음), RLS 없음, 중복·통화·가격·실행 중복 제약', () async {
      final r = await rolledBack((tx) async {
        final out = <String, Object?>{};
        for (final t in ['instrument', 'instrument_price_daily']) {
          for (final role in ['mb_api', 'mb_ingest']) {
            for (final p in ['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) {
              out['$role.$t.$p'] = await one(tx, "select has_table_privilege('$role', '$schema.$t', '$p')");
            }
          }
          out['rls.$t'] = await one(tx, "select relrowsecurity or relforcerowsecurity from pg_class where oid = '$schema.$t'::regclass");
          out['public.$t'] = await one(tx, "select has_table_privilege('public', '$schema.$t', 'SELECT')");
        }
        out['sources'] = (await tx.execute('select id from data_source order by id')).map((x) => x[0]).toList();
        // asset → instrument: 단일 열 외래키(공용 표 참조), 종목이 지워지면 연결만 NULL
        out['assetFk'] = (await tx.execute(Sql.named(
            "select rf.relname::text, con.confdeltype::text, array_length(con.conkey, 1) from pg_constraint con join pg_class rf on rf.oid = con.confrelid "
            "where con.conrelid = (@s || '.asset')::regclass and con.contype = 'f' and rf.relname = 'instrument'"), parameters: {'s': schema})).first.toList();
        out['assetCol'] = await one(tx,
            "select is_nullable from information_schema.columns where table_schema = '$schema' and table_name = 'asset' and column_name = 'instrument_id'");
        // mb_ingest 로 실제 동작(되돌림): 종목·시세 쓰기, 삭제 거부, 사용자 표 거부
        const ins = 'insert into instrument_price_daily (instrument_id, price_date, close, currency, source_id, as_of) values ';
        await asIngest(tx);
        out['ingest.ins'] = await one(tx,
            "insert into instrument (id, name, kind, currency, source_id, source_symbol) values ('KRX:005930', '삼성전자', 'stock', 'KRW', 'datagokr', '005930') returning 1");
        out['ingest.price'] = await one(tx, "$ins('KRX:005930', '2026-11-27', 75000, 'KRW', 'datagokr', now()) returning 1");
        out['ingest.dup'] = await fails(tx, "$ins('KRX:005930', '2026-11-27', 76000, 'KRW', 'datagokr', now())");
        out['ingest.upsert'] = await one(tx,
            "$ins('KRX:005930', '2026-11-27', 75500, 'KRW', 'datagokr', now()) on conflict (instrument_id, price_date, source_id) do update set close = excluded.close returning close = 75500");
        out['ingest.badCurrency'] = await fails(tx, "$ins('KRX:005930', '2026-11-28', 1, 'krw', 'datagokr', now())");
        out['ingest.zero'] = await fails(tx, "$ins('KRX:005930', '2026-11-28', 0, 'KRW', 'datagokr', now())");
        out['ingest.badId'] = await fails(tx,
            "insert into instrument (id, name, kind, currency, source_id, source_symbol) values ('삼성', 'x', 'stock', 'KRW', 'datagokr', 'x')");
        out['ingest.badSource'] = await fails(tx,
            "insert into instrument (id, name, kind, currency, source_id, source_symbol) values ('US:AAPL', 'Apple', 'stock', 'USD', 'nope', 'AAPL')");
        out['ingest.delete'] = await fails(tx, "delete from instrument_price_daily where instrument_id = 'KRX:005930'");
        out['ingest.asset'] = await fails(tx, 'select count(*) from asset');
        out['ingest.run1'] = await one(tx, "insert into ingest_log (job, status) values ('kr', 'running') returning 1");
        out['ingest.run2'] = await fails(tx, "insert into ingest_log (job, status) values ('kr', 'running')");
        out['ingest.runOther'] = await one(tx, "insert into ingest_log (job, status) values ('us', 'running') returning 1");
        // mb_api: 읽기만
        await asApi(tx);
        out['api.read'] = await one(tx, 'select count(*)::int from instrument_price_daily');
        out['api.write'] = await fails(tx, "$ins('KRX:005930', '2026-11-30', 1, 'KRW', 'datagokr', now())");
        out['api.update'] = await fails(tx, 'update instrument set is_active = false');
        await asOwner(tx);
        return out;
      });
      for (final t in ['instrument', 'instrument_price_daily']) {
        expect([for (final p in ['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) r['mb_api.$t.$p']], [true, false, false, false, false], reason: 'mb_api $t');
        expect([for (final p in ['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) r['mb_ingest.$t.$p']], [true, true, true, false, false], reason: 'mb_ingest $t');
        expect(r['rls.$t'], false, reason: '공용 시장 데이터는 RLS 없음');
        expect(r['public.$t'], false, reason: 'PUBLIC 권한 없음');
      }
      expect(r['sources'], ['datagokr', 'frankfurter', 'koreaexim', 'krx', 'manual', 'tiingo', 'upbit']);
      expect(r['assetCol'], 'YES');
      expect(r['assetFk'], ['instrument', 'n', 1]);
      expect([r['ingest.ins'], r['ingest.price'], r['ingest.upsert']], [1, 1, true]);
      expect([r['ingest.dup'], r['ingest.badCurrency'], r['ingest.zero'], r['ingest.badId'], r['ingest.badSource']], ['23505', '23514', '23514', '23514', '23503']);
      expect([r['ingest.delete'], r['ingest.asset']], ['42501', '42501']);
      expect([r['ingest.run1'], r['ingest.run2'], r['ingest.runOther']], [1, '23505', 1]);
      expect([r['api.read'], r['api.write'], r['api.update']], [1, '42501', '42501']);
    });

    test('RLS 범위: user_id 가 있는 표 = 20개 전부 ENABLE+FORCE, 정책 80개(명령별 4개), 공용·시스템 표는 RLS 없음', () async {
      final r = await rolledBack((tx) async => {
            'tables': {
              for (final x in await tx.execute(Sql.named('''
                  select c.relname::text, c.relrowsecurity and c.relforcerowsecurity from pg_class c
                   where c.relnamespace = @s::regnamespace and c.relkind = 'r'
                     and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'user_id' and not a.attisdropped)'''),
                  parameters: {'s': schema}))
                x[0]: x[1],
            },
            'policies': {
              for (final x in await tx.execute(Sql.named(
                  "select tablename::text, string_agg(cmd || ':' || array_to_string(roles, ','), ' ' order by cmd) from pg_policies where schemaname = @s group by 1"),
                  parameters: {'s': schema}))
                x[0]: x[1],
            },
            'noRls': await one(tx, '''
                select string_agg(relname::text, ',' order by relname) from pg_class
                 where relnamespace = '$schema'::regnamespace and relkind = 'r' and not relrowsecurity'''),
          });
      final tables = r['tables'] as Map;
      expect(tables.keys.toSet(), userTables.toSet());
      expect(tables.values.every((v) => v == true), isTrue, reason: '$tables');
      final policies = r['policies'] as Map;
      expect(policies.keys.toSet(), userTables.toSet());
      for (final t in userTables) {
        expect(policies[t], 'DELETE:mb_api INSERT:mb_api SELECT:mb_api UPDATE:mb_api', reason: t);
      }
      expect(r['noRls'], 'data_source,fx_daily,ingest_log,instrument,instrument_price_daily,schema_migrations'); // 0007 공용 시장 데이터 포함
    });

    test('mb_api 실제 CRUD: 본인만 조회·수정·삭제, 위조·타인 참조 거부, 수정 이력·예산 검사 트리거가 RLS 아래에서 동작', () async {
      final r = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active', 1000);
        final b = await seedGraph(tx, 'B');
        await asApi(tx);
        expect(await begin(tx, 'A', 1001), 'ok');
        final out = <String, Object?>{};
        out['settingsOwner'] = await one(tx, "insert into settings_history (effective_month, monthly_budget) values ('2026-11-01', 100) returning user_id");
        final acc = await id(tx, "insert into account (name, institution, account_type) values ('a', 'bank', 'bank') returning id::text");
        final asset = await id(tx, "insert into asset (name, currency, asset_class) values ('cash', 'KRW', 'cash_equivalent') returning id::text");
        // 0008 뒤에는 mb_api 가 읽을 수 있는 표만 조회하고, 회수한 표는 읽기 거부(42501)를 확인한다.
        final lp = has0008();
        final readable = lp ? userTables.where((t) => api0008Target[t]!.contains('S')).toList() : userTables;
        out['visible'] = {for (final t in readable) t: await one(tx, "select count(*)::int from $t where user_id <> 'A'")};
        if (lp) {
          out['revokedRead'] = {
            for (final t in userTables.where((t) => !readable.contains(t))) t: await fails(tx, 'select count(*) from $t'),
          };
        }
        out['updB'] = (await tx.execute(Sql.named("update account set name = 'x' where id = @b::uuid"), parameters: {'b': b['account']})).affectedRows;
        out['delB'] = (await tx.execute(Sql.named('delete from asset where id = @b::uuid'), parameters: {'b': b['asset']})).affectedRows;
        out['moveToB'] = await fails(tx, "update account set user_id = 'B'");
        out['forge'] = await fails(tx, "insert into account (user_id, name, institution, account_type) values ('B', 'f', 'bank', 'bank')");
        out['txnOnB'] = await fails(tx,
            "insert into txn (account_id, txn_type, trade_date, currency, gross_amount) values (@b::uuid, 'deposit', '2026-11-02', 'KRW', 1)", {'b': b['account']});
        final t = await id(tx,
            "insert into txn (account_id, txn_type, trade_date, currency, gross_amount) values (@a::uuid, 'deposit', '2026-11-02', 'KRW', 1) returning id::text", {'a': acc});
        await tx.execute(Sql.named("update txn set memo = 'm', deleted_at = now() where id = @t::uuid"), parameters: {'t': t});
        if (lp) {
          // 0008: mb_api 는 이력을 읽지 못한다(삽입은 트리거). 확인은 소유자로 하고 다시 mb_api 로 돌아간다(요청 컨텍스트는 트랜잭션 설정이라 유지).
          out['revRead'] = await fails(tx, 'select count(*) from txn_revision');
          await asOwner(tx);
          out['revisions'] = await one(tx, 'select count(*)::int from txn_revision');
          out['revisionOwner'] = await one(tx, 'select user_id from txn_revision');
          await asApi(tx);
        } else {
          out['revisions'] = await one(tx, 'select count(*)::int from txn_revision');
          out['revisionOwner'] = await one(tx, 'select user_id from txn_revision');
        }
        out['txnDelete'] = await fails(tx, 'delete from txn');
        out['revUpdate'] = await fails(tx, "update txn_revision set before_row = '{}'");
        final plan = await id(tx, "insert into monthly_plan (plan_month, budget, method, engine_version) values ('2026-12-01', 100, 'rules', 't') returning id::text");
        await tx.execute(Sql.named("insert into plan_item (plan_id, asset_id, action, recommended_amount) values (@p::uuid, @s::uuid, 'increase', 60)"),
            parameters: {'p': plan, 's': asset});
        out['itemOwner'] = await one(tx, 'select user_id from plan_item');
        await tx.execute('savepoint budget');
        try {
          await tx.execute('update plan_item set recommended_amount = 160');
          await tx.execute('set constraints all immediate');
          out['budget'] = 'no error';
        } on ServerException catch (e) {
          out['budget'] = e.code;
        }
        await tx.execute('rollback to savepoint budget');
        out['pubRead'] = await one(tx, 'select count(*)::int >= 0 from fx_daily');
        out['pubWrite'] = await fails(tx, "insert into data_source (id, name, kind) values ('z', 'z', 'price')");
        out['sysRead'] = await fails(tx, 'select count(*) from schema_migrations');
        return out;
      });
      expect(r['settingsOwner'], 'A');
      expect((r['visible'] as Map).values.every((n) => n == 0), isTrue, reason: '${r['visible']}');
      if (has0008()) {
        expect((r['revokedRead'] as Map).values.toSet(), {'42501'}, reason: '${r['revokedRead']}');
        expect((r['revokedRead'] as Map).keys.toSet(),
            userTables.where((t) => !api0008Target[t]!.contains('S')).toSet());
        expect(r['revRead'], '42501');
      }
      expect([r['updB'], r['delB']], [0, 0]);
      expect(r['moveToB'], '42501');
      expect(r['forge'], '42501');
      expect(r['txnOnB'], '23503');
      expect(r['revisions'], 1);
      expect(r['revisionOwner'], 'A');
      expect(r['txnDelete'], '42501');
      expect(r['revUpdate'], '42501');
      expect(r['itemOwner'], 'A');
      expect(r['budget'], '23514');
      expect(r['pubRead'], true);
      expect(r['pubWrite'], '42501');
      expect(r['sysRead'], '42501');
    });

    test('로그아웃·세션 폐기: all 은 즉시 컨텍스트 해제·이전 토큰 거부·1초 뒤 재로그인 허용, others 는 현재 세션 유지, 감소 불가·미래 값 제한·컨텍스트 없으면 거부', () async {
      final r = await rolledBack((tx) async {
        await addUser(tx, 'A', 'active', 1000);
        await seedGraph(tx, 'A');
        await asApi(tx);
        final out = <String, Object?>{};
        out['noCtx'] = await fails(tx, "select mb_revoke_sessions('all')");
        expect(await begin(tx, 'A', 1001), 'ok');
        out['badMode'] = await fails(tx, "select mb_revoke_sessions('x')");
        final rev = await one(tx, "select mb_revoke_sessions('all', @i)", {'i': 1001}) as int;
        out['revWithinNow'] = (rev - nowSec()).abs() <= 5;
        out['ctxAfter'] = await one(tx, 'select mb_current_user()');
        out['rowsAfter'] = await one(tx, 'select count(*)::int from account');
        out['insAfter'] = await fails(tx, "insert into account (name, institution, account_type) values ('z', 'bank', 'bank')");
        out['updAfter'] = (await tx.execute("update account set name = 'z'")).affectedRows;
        out['delAfter'] = (await tx.execute('delete from asset')).affectedRows;
        out['oldToken'] = await begin(tx, 'A', 1001);
        out['sameSecond'] = await begin(tx, 'A', rev);
        out['relogin'] = await begin(tx, 'A', rev + 1);
        out['reloginRows'] = await one(tx, 'select count(*)::int from account');
        // others: 현재 세션(auth_time = rev+1) 유지, 그 전 세션 차단
        out['others'] = await one(tx, "select mb_revoke_sessions('others', null, @t)", {'t': rev + 1});
        out['current'] = await begin(tx, 'A', rev + 1);
        // 감소 불가: 예전 auth_time 으로 others → 그대로
        out['lower'] = await one(tx, "select mb_revoke_sessions('others', null, 5)");
        // 미래 iat 로 자기 계정을 잠그지 못함(서버 현재 시각으로 제한)
        out['futureIat'] = await one(tx, "select mb_revoke_sessions('all', @i)", {'i': nowSec() + 86400}) as int;
        return (out, rev);
      });
      final out = r.$1;
      expect(out['noCtx'], '28000');
      expect(out['revWithinNow'], true);
      expect(out['ctxAfter'], isNull, reason: 'all 직후 같은 트랜잭션 컨텍스트 해제');
      expect(out['rowsAfter'], 0);
      expect(out['insAfter'], anyOf('42501', '23502'));
      expect([out['updAfter'], out['delAfter']], [0, 0]);
      expect([out['oldToken'], out['sameSecond']], ['revoked', 'revoked']);
      expect(out['relogin'], 'ok');
      expect(out['reloginRows'], 1);
      expect(out['others'], r.$2, reason: 'rev+1-1 = rev (증가 없음)');
      expect(out['current'], 'ok');
      expect(out['lower'], r.$2, reason: '감소하지 않음');
      expect((out['futureIat'] as int) <= nowSec() + 5, isTrue, reason: '미래 iat 는 현재 시각으로 제한');
      expect(out['badMode'], '22023');
    });

    test('실제 public 스키마 적용 상태(읽기 전용): 0004·0005 체크섬, 비공개 스키마, 활성 사용자 ≤ 1, 20개 표 RLS+FORCE, 역할 속성', () async {
      final applied = await conn.execute(
          "select version, checksum from public.schema_migrations where version in ('0004', '0005') order by 1");
      if (applied.length < 2) {
        markTestSkipped('public 에 0005 미적용');
        return;
      }
      final files = {for (final m in Migrator.load('${findProjectRoot()}/db/migrations')) m.version: m.checksum};
      for (final row in applied) {
        expect(row[1], files[row[0]], reason: '${row[0]} 체크섬');
      }
      final st = (await conn.execute('''select
          (select count(*)::int from pg_namespace where nspname = 'mb_private'),
          (select count(*)::int from mb_private.app_user where status = 'active') <= 1,
          (select count(*)::int from mb_private.ctx_key),
          (select count(*)::int from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
             and c.relrowsecurity and c.relforcerowsecurity),
          (select count(*)::int from pg_policies where schemaname = 'public'),
          (select bool_and(not rolbypassrls and not rolsuper) from pg_roles where rolname in ('mb_api', 'mb_ingest')),
          (select count(*)::int from pg_roles where rolname in ('mb_api', 'mb_ingest'))''')).first;
      expect(st, [1, true, 1, 20, 80, true, 2]);
    });
  });
}
