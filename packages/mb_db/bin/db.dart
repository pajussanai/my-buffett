// 사용법(프로젝트 폴더에서):
//   dart run mb_db:db check   --env dev    연결 확인(서버 버전·현재 DB)
//   dart run mb_db:db status  --env dev    마이그레이션 적용 상태
//   dart run mb_db:db migrate --env dev    남은 마이그레이션 적용(개발·테스트)
//
// 운영(--env prod)은 승인 장치를 거친다(docs/prod-migration-procedure.md):
//   1) dart run mb_db:db migrate --env prod [--show-sql]
//      → 적용 대상·체크섬·SQL 요약·위험 문장·백업 안내와 승인 코드를 보여 주고, 적용하지 않는다.
//   2) 사용자가 내용을 확인하고 백업한 뒤:
//      dart run mb_db:db migrate --env prod --approve <승인 코드> --backup <파일|snapshot:이름|none:이유>
// 모든 적용·거부는 db/applied/<env>.jsonl 에 기록된다(비밀번호 제외).
//
// 역할·사용자(0005 이후, docs/phase3-security.md §7):
//   dart run mb_db:db roles --env dev
//      env/db.dev.env 의 MB_API_PASSWORD / MB_INGEST_PASSWORD 로 mb_api / mb_ingest 를 LOGIN 으로 바꾼다.
//      값이 없는 역할은 건너뛴다. 비밀번호는 출력·기록하지 않는다(24자 이상).
//   dart run mb_db:db users list|add <uid>|disable <uid>|rotate <기존uid> <새uid> --env dev
//      add 는 <uid> 대신 `-` 로 표준 입력에서 읽을 수 있고(셸 기록에 남지 않음), --dry-run 이면 점검만 한다.
//      앱 사용자(Firebase UID) 관리. 활성 사용자는 DB 가 1명으로 제한한다.
//      rotate 는 기존 UID 비활성화 → 데이터 소유자 이전 → 새 UID 등록을 한 트랜잭션으로 한다.
//   운영(--env prod)은 --confirm-prod 가 있어야 실행한다.
import 'dart:io';

import 'package:mb_db/mb_db.dart';
import 'package:postgres/postgres.dart';

String? _opt(List<String> args, String name) {
  final i = args.indexOf(name);
  return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
}

Future<void> main(List<String> args) async {
  final command = args.isEmpty ? 'help' : args.first;
  final envName = _opt(args, '--env') ?? 'dev';
  final env = DbEnv.values.where((e) => e.name == envName).firstOrNull;
  if (env == null || !{'check', 'status', 'migrate', 'roles', 'users'}.contains(command)) {
    stdout.writeln('사용법: dart run mb_db:db <check|status|migrate|roles|users> [--env dev|prod|test]\n'
        '운영 적용: migrate --env prod --approve <승인 코드> --backup <파일|snapshot:이름|none:이유> [--show-sql]\n'
        '사용자: users list | users add <uid> | users disable <uid> | users rotate <기존uid> <새uid>');
    exitCode = 64;
    return;
  }
  if ((command == 'roles' || command == 'users') && env == DbEnv.prod && !args.contains('--confirm-prod')) {
    stderr.writeln('운영 DB 의 역할·사용자 변경은 --confirm-prod 가 있어야 합니다.');
    exitCode = 2;
    return;
  }

  final String root;
  final String url;
  try {
    root = findProjectRoot();
    url = loadDatabaseUrl(env, root: root);
  } on StateError catch (e) {
    stderr.writeln(e.message);
    exitCode = 78;
    return;
  }
  final target = redactUrl(url);
  // 화면에는 호스트를 보이지 않는다(계정·지역·호스트 지문만). 실행 기록(db/applied, git 제외)에는 기존대로 비밀번호를 가린 주소를 남긴다
  stdout.writeln('[${env == DbEnv.prod ? '*** PRODUCTION(운영) ***' : envName}] ${describeTarget(url)}');
  final log = MigrationLog(File('$root/db/applied/$envName.jsonl'));
  final operator = Platform.environment['USERNAME'] ?? Platform.environment['USER'] ?? 'unknown';

  final sw = Stopwatch()..start();
  final conn = await openDatabase(url);
  try {
    stdout.writeln('연결 ${sw.elapsedMilliseconds}ms');
    final migrations = Migrator.load('$root/db/migrations');
    switch (command) {
      case 'roles':
        await _roles(conn, env, root);
      case 'users':
        await _users(conn, args);
      case 'check':
        final r = await conn.execute('select current_database(), current_user, version(), now()');
        final row = r.first;
        stdout.writeln('DB ${row[0]} · 사용자 ${row[1]} · 서버 시각 ${row[3]}');
        stdout.writeln(row[2]);
      case 'status':
        for (final s in await Migrator(conn).status(migrations)) {
          final mark = s.modified ? '변경됨!' : (s.applied ? '적용' : '대기');
          stdout.writeln('${s.migration.version} ${s.migration.name.padRight(22)} $mark'
              '${s.appliedAt == null ? '' : ' (${s.appliedAt})'}');
        }
      case 'migrate':
        final migrator = Migrator(conn);
        final plan = MigrationPlan([
          for (final s in await migrator.status(migrations))
            if (!s.applied) s.migration,
        ]);
        if (plan.isEmpty) {
          stdout.writeln('적용할 마이그레이션 없음');
          return;
        }
        List<String>? only;
        String? approve;
        String? backup;
        if (env == DbEnv.prod) {
          approve = _opt(args, '--approve');
          backup = _opt(args, '--backup');
          _printPlan(plan, showSql: args.contains('--show-sql'), backup: backup);
          final problems = checkApproval(plan, approve: approve, backup: backup);
          if (problems.isNotEmpty) {
            stdout.writeln('\n운영 DB 에 적용하지 않았습니다:');
            for (final p in problems) {
              stdout.writeln('  - $p');
            }
            log.append({
              'env': envName, 'target': target, 'operator': operator, 'result': 'refused',
              'pending': plan.versions, 'token': plan.token, 'reasons': problems,
            });
            exitCode = 2;
            return;
          }
          only = plan.versions;
          stdout.writeln('\n승인 확인됨(코드 ${plan.token}, 백업 $backup). 적용을 시작합니다.');
        }
        final applied = <Map<String, Object?>>[];
        try {
          await migrator.migrate(migrations, only: only, onApplied: (m, took) {
            stdout.writeln('적용 ${m.version} ${m.name} (${took.inMilliseconds}ms)');
            applied.add({'version': m.version, 'name': m.name, 'checksum': m.checksum, 'ms': took.inMilliseconds});
          });
        } catch (e) {
          log.append({
            'env': envName, 'target': target, 'operator': operator, 'result': 'failed',
            'token': plan.token, 'backup': backup, 'applied': applied,
            'error': e.toString(),
          });
          stderr.writeln('실패: $e\n(실패한 파일은 통째로 되돌려졌습니다. 앞서 성공한 파일: '
              '${applied.map((a) => a['version']).join(', ')})');
          exitCode = 1;
          return;
        }
        log.append({
          'env': envName, 'target': target, 'operator': operator, 'result': 'ok',
          'token': plan.token, 'approve': approve, 'backup': backup, 'applied': applied,
        });
        stdout.writeln('완료: ${applied.map((a) => a['version']).join(', ')} · 기록 db/applied/$envName.jsonl');
    }
  } finally {
    await conn.close();
  }
}

/// mb_api / mb_ingest 에 LOGIN 과 비밀번호를 준다. ALTER ROLE 은 바인드 변수를 받지 않으므로
/// 문자열 리터럴로 넣되(작은따옴표 이중화) 화면·기록에는 남기지 않는다.
Future<void> _roles(Connection conn, DbEnv env, String root) async {
  for (final (role, key) in [('mb_api', 'MB_API_PASSWORD'), ('mb_ingest', 'MB_INGEST_PASSWORD')]) {
    final exists = (await conn.execute(Sql.named('select count(*) from pg_roles where rolname = @r'),
            parameters: {'r': role}))
        .first[0] as int;
    if (exists == 0) {
      stderr.writeln('$role 역할이 없습니다(0005 를 먼저 적용).');
      exitCode = 1;
      continue;
    }
    final pw = loadEnvValue(env, key, root: root);
    if (pw == null) {
      stdout.writeln('$role: $key 없음 → 건너뜀(NOLOGIN 유지)');
      continue;
    }
    if (pw.length < 24) {
      stderr.writeln('$role: 비밀번호가 너무 짧습니다(24자 이상) → 건너뜀');
      exitCode = 1;
      continue;
    }
    final literal = "'${pw.replaceAll("'", "''")}'";
    await conn.execute('alter role $role with login password $literal', queryMode: QueryMode.simple);
    stdout.writeln('$role: LOGIN 설정 완료(비밀번호는 표시하지 않음)');
  }
}

Future<void> _users(Connection conn, List<String> args) async {
  final i = args.indexOf('users');
  final rest = args.sublist(i + 1).where((a) => !a.startsWith('--') && !const {'dev', 'prod', 'test'}.contains(a)).toList();
  final sub = rest.isEmpty ? 'list' : rest.first;
  // 앱 설정 화면(UID 확인)과 같은 형식: 앞 6자…뒤 4자 (길이)
  String mask(String uid) =>
      uid.length <= 10 ? '***(${uid.length}자)' : '${uid.substring(0, 6)}…${uid.substring(uid.length - 4)} (${uid.length}자)';
  switch (sub) {
    case 'list':
      final r = await conn.execute(
          'select uid, status, revoked_after, updated_at from mb_private.app_user order by created_at');
      if (r.isEmpty) stdout.writeln('등록된 사용자 없음');
      for (final row in r) {
        stdout.writeln('${mask(row[0] as String)} ${row[1]} 폐기시각=${row[2]} 갱신=${row[3]}');
      }
    case 'add' when rest.length == 2:
      // `-` 이면 표준 입력에서 UID 를 읽는다(명령 인수·셸 기록에 UID 를 남기지 않기 위해).
      //   예: powershell.exe -NoProfile -Command Get-Clipboard | dart run mb_db:db users add - --dry-run --env dev
      final uid = rest[1] == '-' ? (stdin.readLineSync() ?? '').replaceAll('﻿', '').trim() : rest[1];
      final dryRun = args.contains('--dry-run');
      // 표준 입력(클립보드)에 다른 내용이 있을 수 있으므로 UID 형식일 때만 가린 값을 보여 준다
      if (uid.isNotEmpty && uid.length <= 128 && RegExp(r'^[\x21-\x7E]+$').hasMatch(uid)) {
        stdout.writeln('대상 UID: ${mask(uid)}  — 앱 설정 화면·Firebase Console 값과 앞 6자·뒤 4자·길이가 같은지 확인하세요');
      } else {
        stdout.writeln('대상 UID: (UID 형식이 아니라 표시하지 않음)');
      }
      final problems = await _checkAddUser(conn, uid);
      if (problems.isNotEmpty) {
        stdout.writeln('사전 점검 실패(등록하지 않음):');
        for (final p in problems) {
          stdout.writeln('  - $p');
        }
        exitCode = 2;
        return;
      }
      if (dryRun) {
        stdout.writeln('사전 점검 통과. --dry-run 이라 등록하지 않았습니다.');
        return;
      }
      try {
        await conn.runTx((tx) => tx.execute(
            Sql.named("insert into mb_private.app_user (uid, status) values (@u, 'active')"),
            parameters: {'u': uid}));
      } on ServerException catch (e) {
        // 23505: 이미 등록됐거나 활성 사용자가 있음(app_user_one_active) — 점검과 등록 사이에 바뀐 경우
        stderr.writeln('등록 실패: ${e.code} ${e.message}');
        exitCode = 1;
        return;
      }
      stdout.writeln('등록: ${mask(uid)} (active)');
    case 'disable' when rest.length == 2:
      final r = await conn.execute(
          Sql.named("update mb_private.app_user set status = 'disabled', "
              'revoked_after = greatest(revoked_after, extract(epoch from now())::bigint), updated_at = now() '
              'where uid = @u'),
          parameters: {'u': rest[1]});
      stdout.writeln('비활성화: ${mask(rest[1])} (${r.affectedRows}건)');
    case 'rotate' when rest.length == 3:
      final r = await conn.runTx((tx) => tx.execute(Sql.named('select mb_private.rotate_uid(@o, @n)'),
          parameters: {'o': rest[1], 'n': rest[2]}));
      stdout.writeln('교체: ${mask(rest[1])} → ${mask(rest[2])}, 이전된 행 ${r.first[0]}개');
    default:
      stderr.writeln('사용법: users list | users add <uid> | users disable <uid> | users rotate <기존uid> <새uid>');
      exitCode = 64;
  }
}

/// 사용자 등록 전 점검(읽기 전용 트랜잭션). 문제 목록을 돌려준다(비어 있으면 통과).
/// 값은 출력하지 않는다(호출한 쪽이 가린 형태로만 출력).
Future<List<String>> _checkAddUser(Connection conn, String uid) async {
  final problems = <String>[];
  if (uid.isEmpty || uid.length > 128) problems.add('UID 길이는 1~128자여야 합니다(현재 ${uid.length}자)');
  if (!RegExp(r'^[\x21-\x7E]+$').hasMatch(uid)) problems.add('UID 에 공백·제어 문자·비ASCII 문자가 있습니다');
  if (uid.startsWith('e2e-test-')) problems.add('시험용 접두어(e2e-test-)는 실제 사용자로 등록할 수 없습니다');
  if (problems.isEmpty && !RegExp(r'^[A-Za-z0-9]{28}$').hasMatch(uid)) {
    stdout.writeln('  참고: 일반적인 Firebase UID(영숫자 28자) 형식이 아닙니다. Console 값과 다시 비교하세요.');
  }
  final r = await conn.runTx((tx) async {
    await tx.execute('set transaction read only');
    return tx.execute(Sql.named('''
      select (select count(*) from mb_private.app_user where uid = @u)::int,
             (select count(*) from mb_private.app_user where status = 'active')::int,
             (select count(*) from mb_private.app_user where uid like 'e2e-test-%')::int,
             (select string_agg(version, ',' order by version) from public.schema_migrations)'''),
        parameters: {'u': uid});
  });
  final row = r.first;
  stdout.writeln('  DB 점검: 같은 UID ${row[0]}건 · 활성 사용자 ${row[1]}명 · 시험 사용자 ${row[2]}명 · 마이그레이션 ${row[3]}');
  if ((row[0] as int) > 0) problems.add('이미 등록된 UID 입니다');
  if ((row[1] as int) > 0) problems.add('활성 사용자가 이미 있습니다(활성 1명 제약). 기존 사용자를 바꾸려면 users rotate 를 쓰세요');
  if ((row[2] as int) > 0) problems.add('시험 사용자(e2e-test-)가 남아 있습니다. 먼저 정리하세요');
  if (!(row[3] as String? ?? '').contains('0005')) problems.add('0005 가 적용되지 않은 DB 입니다');
  return problems;
}

void _printPlan(MigrationPlan plan, {required bool showSql, String? backup}) {
  stdout.writeln('\n운영 DB 적용 대상 ${plan.pending.length}개');
  for (final m in plan.pending) {
    stdout.writeln('\n■ ${m.version}_${m.name}.sql');
    stdout.writeln('  체크섬 ${m.checksum}');
    stdout.writeln('  변경 내용:');
    for (final s in summarizeSql(m.sql)) {
      stdout.writeln('    · $s');
    }
    final risky = riskyStatements(m.sql);
    stdout.writeln(risky.isEmpty ? '  위험 문장(데이터 삭제·변경): 없음' : '  ⚠ 위험 문장(데이터 삭제·변경):');
    for (final s in risky) {
      stdout.writeln('    ! $s');
    }
    if (showSql) stdout.writeln('  ---- SQL ----\n${m.sql}\n  -------------');
  }
  stdout.writeln('\n백업: ${backup ?? '확인 안 됨'}');
  stdout.writeln('  Free 플랜: 수동 스냅샷 1개(콘솔 Create snapshot 또는 neon snapshots create --branch main),'
      ' 복원 기록 6시간, pg_dump 는 서버와 같은 버전의 클라이언트 필요');
  stdout.writeln('\n승인 코드: ${plan.token}  (위 목록·체크섬에만 유효)');
  stdout.writeln('적용하려면: dart run mb_db:db migrate --env prod --approve ${plan.token} '
      '--backup <백업 파일|snapshot:이름|none:이유>');
}
