// 스키마 목록(읽기 전용) — DEV·운영 비교용. 사용법(프로젝트 폴더): dart run packages/mb_db/tool/schema_report.dart --env dev|prod [--confirm-prod]
// public·mb_private 의 표·열·제약·색인·함수(본문 해시)·트리거·RLS·정책·권한, 역할 속성, 확장, DB 설정, 적용 기록을
// 정렬된 한 줄씩으로 출력한다(같은 구조면 같은 출력). 데이터 행 수는 "# 행" 줄로 따로 낸다(비교에서 뺀다).
// READ ONLY 트랜잭션만 쓴다. 연결 문자열·호스트·비밀번호는 출력하지 않는다(계정·지역·호스트 지문만).
import 'dart:io';

import 'package:mb_db/mb_db.dart';

const _schemas = "('public','mb_private')";

Future<void> main(List<String> args) async {
  final i = args.indexOf('--env');
  final env = DbEnv.values.where((e) => i >= 0 && i + 1 < args.length && e.name == args[i + 1]).firstOrNull;
  if (env == null || env == DbEnv.test) {
    stderr.writeln('--env dev 또는 --env prod');
    exitCode = 64;
    return;
  }
  if (env == DbEnv.prod && !args.contains('--confirm-prod')) {
    stderr.writeln('운영 조회는 --confirm-prod 가 필요합니다(읽기 전용).');
    exitCode = 2;
    return;
  }
  final url = loadDatabaseUrl(env, root: findProjectRoot());
  stdout.writeln('# 대상 [${env == DbEnv.prod ? '*** PRODUCTION(운영) ***' : 'dev'}] ${describeTarget(url)}');
  final conn = await openDatabase(url);
  try {
    await conn.execute('set default_transaction_read_only = on');
    await conn.runTx((s) async {
      await s.execute('set transaction read only');
      final out = <String>[];
      Future<void> add(String tag, String sql) async {
        for (final r in await s.execute(sql)) {
          out.add('$tag ${r.map((v) => v ?? '∅').join(' | ')}');
        }
      }

      await add('schema', "select nspname, pg_get_userbyid(nspowner) from pg_namespace where nspname in $_schemas");
      await add('column', "select table_schema, table_name, column_name, data_type, is_nullable, coalesce(column_default,'') "
          "from information_schema.columns where table_schema in $_schemas");
      await add('constraint', "select n.nspname, c.relname, k.conname, pg_get_constraintdef(k.oid) from pg_constraint k "
          "join pg_class c on c.oid = k.conrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname in $_schemas");
      await add('index', "select schemaname, tablename, indexname, indexdef from pg_indexes where schemaname in $_schemas");
      await add('function', "select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid), p.prosecdef, "
          "coalesce(array_to_string(p.proconfig, ','), ''), md5(p.prosrc), pg_get_userbyid(p.proowner) "
          "from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in $_schemas");
      await add('trigger', "select n.nspname, c.relname, t.tgname, pg_get_triggerdef(t.oid) from pg_trigger t "
          "join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where not t.tgisinternal and n.nspname in $_schemas");
      await add('rls', "select n.nspname, c.relname, c.relrowsecurity, c.relforcerowsecurity from pg_class c "
          "join pg_namespace n on n.oid = c.relnamespace where c.relkind = 'r' and n.nspname in $_schemas");
      await add('policy', "select schemaname, tablename, policyname, permissive, array_to_string(roles, ','), cmd, coalesce(qual,''), coalesce(with_check,'') "
          "from pg_policies where schemaname in $_schemas");
      await add('grant.table', "select grantee, table_schema, table_name, privilege_type from information_schema.role_table_grants "
          "where table_schema in $_schemas and grantee in ('mb_api','mb_ingest','PUBLIC')");
      await add('grant.routine', "select grantee, routine_schema, routine_name, privilege_type from information_schema.role_routine_grants "
          "where routine_schema in $_schemas and grantee in ('mb_api','mb_ingest','PUBLIC')");
      await add('grant.sequence', "select r.rolname, n.nspname, c.relname, has_sequence_privilege(r.oid, c.oid, 'USAGE'), has_sequence_privilege(r.oid, c.oid, 'SELECT') "
          "from pg_class c join pg_namespace n on n.oid = c.relnamespace cross join pg_roles r "
          "where c.relkind = 'S' and n.nspname in $_schemas and r.rolname in ('mb_api','mb_ingest')");
      await add('grant.schema', "select r.rolname, n.nspname, has_schema_privilege(r.oid, n.oid, 'USAGE'), has_schema_privilege(r.oid, n.oid, 'CREATE') "
          "from pg_namespace n cross join pg_roles r where n.nspname in $_schemas and r.rolname in ('mb_api','mb_ingest')");
      await add('grant.schema.public', "select n.nspname, has_schema_privilege('public', n.oid, 'USAGE'), has_schema_privilege('public', n.oid, 'CREATE') "
          "from pg_namespace n where n.nspname in $_schemas");
      await add('role', "select rolname, rolcanlogin, rolsuper, rolinherit, rolcreaterole, rolcreatedb, rolreplication, rolbypassrls, "
          "coalesce(array_to_string(rolconfig, ','), ''), coalesce(rolvaliduntil::text, '') from pg_roles where rolname in ('mb_api','mb_ingest')");
      await add('role.member', "select r.rolname, m.rolname from pg_auth_members a join pg_roles r on r.oid = a.roleid join pg_roles m on m.oid = a.member "
          "where r.rolname in ('mb_api','mb_ingest') or m.rolname in ('mb_api','mb_ingest')");
      await add('extension', 'select extname, extversion, extnamespace::regnamespace::text from pg_extension');
      await add('dbsetting', "select coalesce(r.rolname, '*'), case when s.setdatabase = 0 then '*' else 'this-db' end, array_to_string(s.setconfig, ',') "
          "from pg_db_role_setting s left join pg_roles r on r.oid = s.setrole");
      final hasSm = (await s.execute("select to_regclass('public.schema_migrations') is not null")).first[0] as bool;
      if (hasSm) await add('migration', 'select version, name, checksum from public.schema_migrations');
      out.sort();
      out.forEach(stdout.writeln);

      // 데이터 행 수(비교에서 제외: "# 행")
      final tabs = await s.execute("select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace "
          "where c.relkind = 'r' and n.nspname in $_schemas order by 1, 2");
      for (final t in tabs) {
        final n = (await s.execute('select count(*)::int from "${t[0]}"."${t[1]}"')).first[0];
        stdout.writeln('# 행 ${t[0]}.${t[1]} $n');
      }
    });
  } finally {
    await conn.close();
  }
}
