// mb_ingest 로그인 검증(읽기 전용). 사용법(프로젝트 폴더): dart run packages/mb_db/tool/ingest_login_check.dart --env dev|prod [--confirm-prod]
// 연결: env/db.<env>.env 의 소유자 주소에서 호스트·DB·sslmode 만 가져오고, 계정은 mb_ingest, 비밀번호는 MB_INGEST_PASSWORD.
// 주소는 메모리에서만 만든다(파일·환경변수에 쓰지 않음). 비밀번호·주소·호스트는 출력하지 않는다(계정·지역·호스트 지문만).
// 모든 조회는 READ ONLY 트랜잭션. 거부돼야 하는 조회(사용자 표·mb_private)는 각각 따로 시도해 SQLSTATE 만 본다.
import 'dart:io';

import 'package:mb_db/mb_db.dart';
import 'package:postgres/postgres.dart';

const shared = ['data_source', 'fx_daily', 'ingest_log', 'instrument', 'instrument_price_daily'];
const userTables = ['account', 'asset', 'txn', 'price_daily', 'settings_history'];

Future<void> main(List<String> args) async {
  final i = args.indexOf('--env');
  final env = DbEnv.values.where((e) => i >= 0 && i + 1 < args.length && e.name == args[i + 1]).firstOrNull;
  if (env == null || env == DbEnv.test) {
    stderr.writeln('--env dev 또는 --env prod');
    exitCode = 64;
    return;
  }
  if (env == DbEnv.prod && !args.contains('--confirm-prod')) {
    stderr.writeln('운영 확인은 --confirm-prod 가 필요합니다(읽기 전용).');
    exitCode = 2;
    return;
  }
  final root = findProjectRoot();
  final owner = Uri.parse(loadDatabaseUrl(env, root: root));
  final pw = loadEnvValue(env, 'MB_INGEST_PASSWORD', root: root);
  if (pw == null) {
    stderr.writeln('MB_INGEST_PASSWORD 가 없습니다(값은 출력하지 않음).');
    exitCode = 78;
    return;
  }
  final url = owner.replace(userInfo: 'mb_ingest:${Uri.encodeComponent(pw)}').toString();
  stdout.writeln('[${env == DbEnv.prod ? '*** PRODUCTION(운영) ***' : 'dev'}] ${describeTarget(url)}');
  final Connection conn;
  try {
    conn = await openDatabase(url);
  } catch (e) {
    final code = e is ServerException ? ' SQLSTATE ${e.code}' : '';
    stderr.writeln('접속 실패(${e.runtimeType}$code)');
    exitCode = 1;
    return;
  }
  var failures = 0;
  void check(String label, bool ok) {
    stdout.writeln('${ok ? '통과' : '실패'}  $label');
    if (!ok) failures++;
  }

  Future<List<List<Object?>>> ro(String sql) => conn.runTx((s) async {
        await s.execute('set transaction read only');
        return [for (final r in await s.execute(sql)) r.toList()];
      });
  Future<String> denied(String sql) async {
    try {
      await ro(sql);
      return '허용됨';
    } on ServerException catch (e) {
      return e.code ?? '오류';
    }
  }

  try {
    stdout.writeln('접속 성공');
    final who = await ro("select current_user, session_user, (select 1), current_setting('transaction_read_only')");
    check('current_user = mb_ingest (session_user ${who[0][1]})', who[0][0] == 'mb_ingest' && who[0][1] == 'mb_ingest');
    check('SELECT 1 = 1 (READ ONLY 트랜잭션 ${who[0][3]})', who[0][2] == 1 && who[0][3] == 'on');
    final attrs = await ro("select rolcanlogin, rolsuper, rolbypassrls, rolcreaterole, rolcreatedb, rolinherit from pg_roles where rolname = current_user");
    check('역할 속성: LOGIN 예, SUPERUSER·BYPASSRLS·CREATEROLE·CREATEDB·INHERIT 아니오',
        attrs[0][0] == true && attrs[0].skip(1).every((v) => v == false));
    for (final t in shared) {
      final p = await ro("select has_table_privilege('public.$t','SELECT'), has_table_privilege('public.$t','INSERT'), "
          "has_table_privilege('public.$t','UPDATE'), has_table_privilege('public.$t','DELETE'), has_table_privilege('public.$t','TRUNCATE')");
      check('공유 표 $t: SELECT·INSERT·UPDATE 있음, DELETE·TRUNCATE 없음',
          p[0][0] == true && p[0][1] == true && p[0][2] == true && p[0][3] == false && p[0][4] == false);
    }
    final n = await ro('select count(*)::int from public.instrument');
    check('공유 표 실제 읽기(public.instrument 행 수 ${n[0][0]})', n[0][0] is int);
    for (final t in userTables) {
      final p = await ro("select has_table_privilege('public.$t','SELECT') or has_table_privilege('public.$t','INSERT') "
          "or has_table_privilege('public.$t','UPDATE') or has_table_privilege('public.$t','DELETE')");
      final d = await denied('select 1 from public.$t limit 1');
      check('사용자 표 $t: 권한 없음, 실제 조회 거부($d)', p[0][0] == false && d == '42501');
    }
    final sp = await ro("select has_schema_privilege('mb_private','USAGE'), has_schema_privilege('mb_private','CREATE'), has_schema_privilege('public','CREATE')");
    final d1 = await denied('select 1 from mb_private.app_user limit 1');
    final d2 = await denied('select 1 from mb_private.ctx_key limit 1');
    check('mb_private: USAGE·CREATE 없음, app_user 거부($d1), ctx_key 거부($d2)', sp[0][0] == false && sp[0][1] == false && d1 == '42501' && d2 == '42501');
    check('public 스키마 CREATE 없음', sp[0][2] == false);
    final d3 = await denied('select mb_begin_request(\'x\', 0, true)');
    check('요청 컨텍스트 함수 실행 거부($d3)', d3 == '42501');
    final cnt = await ro("select count(*)::int from information_schema.role_table_grants where grantee = 'mb_ingest'");
    check('mb_ingest 표 권한 수 = 15(5개 표 × 3)', cnt[0][0] == 15);
  } finally {
    await conn.close();
  }
  stdout.writeln(failures == 0 ? '\n결과: 전부 통과' : '\n결과: 실패 $failures건');
  if (failures > 0) exitCode = 1;
}
