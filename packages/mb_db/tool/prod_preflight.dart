// 운영 DB 사전 점검(읽기 전용). 사용법(프로젝트 폴더에서): dart run packages/mb_db/tool/prod_preflight.dart
//
// - env/db.prod.env 의 DATABASE_URL_PROD 만 쓴다(기존 mb_db loadDatabaseUrl·openDatabase). 다른 주소로 대체하지 않는다.
// - 세션을 default_transaction_read_only = on 으로 두고, 모든 조회를 READ ONLY 트랜잭션 안에서 한다(쓰기 시도는 DB 가 거부).
// - `db status`·`db migrate` 는 schema_migrations 를 만들 수 있어(create table if not exists) 운영 사전 점검에 쓰지 않는다.
// - 연결 문자열·호스트 전체·비밀번호·역할 비밀번호(해시)는 출력하지 않는다. 출력은 존재 여부·개수·이름·속성뿐.
import 'dart:io';

import 'package:mb_db/mb_db.dart';
import 'package:postgres/postgres.dart';

final _ident = RegExp(r'^[a-z_][a-z0-9_]*$');

/// 호스트에서 지역 부분만(엔드포인트 id 제외). 예: ep-xxx.c-5.ap-southeast-1.aws.neon.tech → ap-southeast-1
String _region(String host) => RegExp(r'\.([a-z]{2}-[a-z]+-\d)\.aws\.neon\.tech$').firstMatch(host)?.group(1) ?? '확인 불가';

Future<void> main() async {
  final root = findProjectRoot();
  final String url;
  try {
    url = loadDatabaseUrl(DbEnv.prod, root: root);
  } on StateError {
    stderr.writeln('중단: env/db.prod.env 의 DATABASE_URL_PROD 가 비어 있습니다(값은 출력하지 않음).');
    exitCode = 78;
    return;
  }
  final u = Uri.parse(url);
  final devUrl = loadEnvValue(DbEnv.dev, 'DATABASE_URL_DEV', root: root);
  final devHost = devUrl == null ? null : Uri.tryParse(devUrl)?.host;
  stdout.writeln('=== *** PRODUCTION(운영) DB 읽기 전용 사전 점검 *** ===');
  stdout.writeln('연결정보 파일: env/db.prod.env · 변수 DATABASE_URL_PROD(값은 출력하지 않음)');
  stdout.writeln('형식: ${u.scheme} · 계정 ${Uri.decodeComponent(u.userInfo.split(':').first)} · DB ${u.pathSegments.firstOrNull ?? '-'}'
      ' · 지역 ${_region(u.host)} · 풀러 주소 ${u.host.contains('-pooler') ? '예' : '아니오'}'
      ' · sslmode ${u.queryParameters['sslmode'] ?? '(없음 → 인증서 검증)'}');
  if (devHost != null && devHost.toLowerCase() == u.host.toLowerCase()) {
    stderr.writeln('중단: 운영 주소의 호스트가 개발(DATABASE_URL_DEV)과 같습니다. 연결하지 않았습니다.');
    exitCode = 2;
    return;
  }
  stdout.writeln('개발 DB 와 호스트 다름: ${devHost == null ? '개발 주소 없음' : '예'} · 개발과 같은 지역: '
      '${devHost == null ? '-' : (_region(devHost) == _region(u.host) ? '예' : '아니오')}');

  final sw = Stopwatch()..start();
  final Connection conn;
  try {
    conn = await openDatabase(url);
  } catch (e) {
    // 드라이버 오류 원문에 주소가 섞일 수 있어 종류만
    stderr.writeln('중단: 연결 실패(${e.runtimeType}). 다른 주소로 대체하지 않습니다.');
    exitCode = 1;
    return;
  }
  try {
    stdout.writeln('연결 성공 ${sw.elapsedMilliseconds}ms');
    await conn.execute('set default_transaction_read_only = on'); // 세션 설정(DB 변경 아님)
    await conn.runTx((s) async {
      await s.execute('set transaction read only');
      Future<List<List<Object?>>> q(String sql) async => [for (final r in await s.execute(sql)) r.toList()];
      void line(String t) => stdout.writeln(t);

      final ro = await q("select current_setting('transaction_read_only'), current_setting('default_transaction_read_only')");
      line('\n[읽기 전용] transaction_read_only=${ro[0][0]} · default_transaction_read_only=${ro[0][1]}');

      line('\n[1. DB 기본 정보]');
      final b = await q("select current_database(), current_user, session_user, current_setting('server_version'), "
          "current_setting('server_version_num'), current_setting('server_encoding'), current_setting('TimeZone'), "
          "(select datcollate from pg_database where datname = current_database()), now()::text");
      line('DB ${b[0][0]} · current_user ${b[0][1]} · session_user ${b[0][2]}');
      line('PostgreSQL ${b[0][3]} (server_version_num ${b[0][4]}) · 인코딩 ${b[0][5]} · 시간대 ${b[0][6]} · 정렬 ${b[0][7]} · 서버 시각 ${b[0][8]}');
      final v = await q('select version()');
      line('version(): ${v[0][0]}');
      final ssl = await q('select ssl, version, cipher from pg_stat_ssl where pid = pg_backend_pid()');
      line('SSL: ${ssl.isEmpty ? '확인 불가' : '${ssl[0][0]} · ${ssl[0][1]} · ${ssl[0][2]}'}');
      final dbo = await q('select pg_get_userbyid(datdba), pg_database_size(current_database()) from pg_database where datname = current_database()');
      line('DB 소유자 ${dbo[0][0]} · 크기 ${(dbo[0][1] as int) ~/ 1024} KiB');
      final dbs = await q("select datname from pg_database where not datistemplate order by 1");
      line('데이터베이스 목록: ${dbs.map((r) => r[0]).join(', ')}');

      line('\n[2. 스키마·객체]');
      final sch = await q("select n.nspname, pg_get_userbyid(n.nspowner) from pg_namespace n "
          "where n.nspname not like 'pg\\_%' and n.nspname <> 'information_schema' order by 1");
      line('스키마: ${sch.map((r) => '${r[0]}(소유 ${r[1]})').join(', ')}');
      final objs = await q("select c.relkind::text, count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace "
          "where n.nspname not like 'pg\\_%' and n.nspname <> 'information_schema' group by 1 order by 1");
      line('사용자 스키마 객체(relkind별): ${objs.isEmpty ? '없음' : objs.map((r) => '${r[0]}=${r[1]}').join(', ')}'
          ' (r 표·i 색인·S 시퀀스·v 뷰·m 구체화 뷰·p 분할 표)');
      final tabs = await q("select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace "
          "where c.relkind in ('r','p') and n.nspname not like 'pg\\_%' and n.nspname <> 'information_schema' order by 1, 2");
      line('표 ${tabs.length}개${tabs.isEmpty ? '' : ':'}');
      var totalRows = 0;
      for (final t in tabs) {
        final sn = t[0] as String, tn = t[1] as String;
        if (!_ident.hasMatch(sn) || !_ident.hasMatch(tn)) {
          line('  $sn.$tn  (이름 형식이 달라 행 수를 세지 않음)');
          continue;
        }
        final n = (await q('select count(*)::int from "$sn"."$tn"'))[0][0] as int;
        totalRows += n;
        line('  $sn.$tn  행 $n');
      }
      line('표 행 합계: $totalRows');
      final fns = await q("select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
          "where n.nspname not like 'pg\\_%' and n.nspname <> 'information_schema'");
      final pol = await q('select count(*)::int from pg_policies');
      final trg = await q('select count(*)::int from pg_trigger where not tgisinternal');
      line('함수 ${fns[0][0]} · RLS 정책 ${pol[0][0]} · 트리거 ${trg[0][0]}');
      final ext = await q('select extname, extversion from pg_extension order by 1');
      line('설치된 확장: ${ext.map((r) => '${r[0]} ${r[1]}').join(', ')}');
      final avail = await q("select name, default_version, installed_version from pg_available_extensions where name = 'pgcrypto'");
      line('pgcrypto(0005 필요): ${avail.isEmpty ? '사용 불가' : '사용 가능 ${avail[0][1]} · 설치 ${avail[0][2] ?? '안 됨'}'}');
      final sm = await q("select to_regclass('public.schema_migrations')::text");
      line('schema_migrations: ${sm[0][0] ?? '없음(마이그레이션 기록 없음)'}');
      if (sm[0][0] != null) {
        for (final r in await q('select version, name, checksum, applied_at::text from schema_migrations order by version')) {
          line('  ${r[0]} ${r[1]} ${(r[2] as String).substring(0, 12)} ${r[3]}');
        }
      }

      line('\n[3. 역할·권한]');
      final roles = await q("select rolname, rolcanlogin, rolsuper, rolinherit, rolcreaterole, rolcreatedb, rolreplication, rolbypassrls, rolconnlimit "
          "from pg_roles where rolname not like 'pg\\_%' order by 1");
      for (final r in roles) {
        line('  ${r[0]}: LOGIN=${r[1]} SUPERUSER=${r[2]} INHERIT=${r[3]} CREATEROLE=${r[4]} CREATEDB=${r[5]} REPLICATION=${r[6]} BYPASSRLS=${r[7]} 연결한도=${r[8]}');
      }
      for (final name in ['mb_api', 'mb_ingest']) {
        line('$name 존재: ${roles.any((r) => r[0] == name) ? '예' : '아니오'}');
      }
      final mem = await q("select r.rolname, m.rolname from pg_auth_members a join pg_roles r on r.oid = a.roleid "
          "join pg_roles m on m.oid = a.member where m.rolname = current_user or m.rolname in ('mb_api','mb_ingest') "
          "or r.rolname in ('mb_api','mb_ingest') order by 2, 1");
      line('역할 구성원(역할 ← 구성원): ${mem.isEmpty ? '없음' : mem.map((r) => '${r[0]} ← ${r[1]}').join(', ')}');
      final cu = await q("select has_database_privilege(current_user, current_database(), 'CREATE'), "
          "has_schema_privilege(current_user, 'public', 'CREATE'), has_schema_privilege(current_user, 'public', 'USAGE')");
      line('현재 계정 권한: DB CREATE=${cu[0][0]} · public CREATE=${cu[0][1]} · public USAGE=${cu[0][2]}');
      final grants = await q("select grantee, table_schema, count(*)::int from information_schema.role_table_grants "
          "where grantee in ('mb_api','mb_ingest','PUBLIC') and table_schema not in ('pg_catalog','information_schema') group by 1, 2 order by 1, 2");
      line('mb_api·mb_ingest·PUBLIC 의 표 권한: ${grants.isEmpty ? '없음' : grants.map((r) => '${r[0]}@${r[1]}=${r[2]}').join(', ')}');
      final settings = await q("select coalesce(r.rolname, '(모든 역할)'), coalesce(d.datname, '(모든 DB)'), array_to_string(s.setconfig, '; ') "
          "from pg_db_role_setting s left join pg_roles r on r.oid = s.setrole left join pg_database d on d.oid = s.setdatabase order by 1, 2");
      line('역할·DB 설정: ${settings.isEmpty ? '없음' : settings.map((r) => '${r[0]}/${r[1]}: ${r[2]}').join(' | ')}');
    });
    stdout.writeln('\n완료: 읽기 전용 조회만 했습니다(변경 없음).');
  } catch (e) {
    final code = e is ServerException ? ' SQLSTATE ${e.code}' : '';
    stderr.writeln('중단: 조회 실패(${e.runtimeType}$code)');
    exitCode = 1;
  } finally {
    await conn.close();
  }
}
