import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:postgres/postgres.dart';

/// 마이그레이션 파일 하나(`db/migrations/NNNN_이름.sql`)
class Migration {
  Migration(this.version, this.name, this.sql)
      : checksum = sha256.convert(utf8.encode(sql.replaceAll('\r\n', '\n'))).toString();

  final String version;
  final String name;
  final String sql;
  final String checksum;
}

class MigrationStatus {
  MigrationStatus(this.migration, {this.appliedAt, this.appliedChecksum});
  final Migration migration;
  final DateTime? appliedAt;
  final String? appliedChecksum;

  bool get applied => appliedAt != null;
  bool get modified => applied && appliedChecksum != migration.checksum;
}

/// 순서대로, 한 번씩만, 파일마다 트랜잭션으로 적용한다.
/// 이미 적용한 파일을 고치면(체크섬 불일치) 멈춘다 — 고칠 내용은 새 파일로 만든다.
class Migrator {
  /// 스키마를 바꾸려면(테스트용 임시 스키마) 먼저 연결에 `set search_path` 를 실행한다.
  Migrator(this.conn);

  final Connection conn;

  static final _fileName = RegExp(r'^(\d{4})_([a-z0-9_]+)\.sql$');

  static List<Migration> load(String dir) {
    final files = Directory(dir)
        .listSync()
        .whereType<File>()
        .where((f) => _fileName.hasMatch(f.uri.pathSegments.last))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final seen = <String>{};
    return [
      for (final f in files)
        () {
          final m = _fileName.firstMatch(f.uri.pathSegments.last)!;
          if (!seen.add(m[1]!)) throw StateError('마이그레이션 번호 중복: ${m[1]}');
          return Migration(m[1]!, m[2]!, f.readAsStringSync());
        }(),
    ];
  }

  Future<void> _ensureTable() async {
    await conn.runTx((s) async {
      await s.execute('''
        create table if not exists schema_migrations (
          version     text primary key,
          name        text not null,
          checksum    text not null,
          applied_at  timestamptz not null default now()
        )''');
      // 실행 기록(2026-11-26 추가): 누가, 얼마나 걸려 적용했는지
      await s.execute('''
        alter table schema_migrations
          add column if not exists applied_by   text,
          add column if not exists execution_ms integer''');
    });
  }

  /// 적용 상태(읽기 전용). 추적 표(schema_migrations)가 없으면 만들지 않고 "적용 0건"으로 본다.
  /// 표는 실제 적용([migrate])에서만 만든다 — 운영 미리보기(`migrate --env prod` 승인 전)·`status` 가 DB 를 바꾸지 않게.
  Future<List<MigrationStatus>> status(List<Migration> migrations) async {
    final rows = await conn.runTx((s) async {
      await s.execute('set transaction read only');
      final exists = (await s.execute("select to_regclass('schema_migrations') is not null")).first[0] as bool;
      if (!exists) return const <ResultRow>[];
      return [...await s.execute('select version, checksum, applied_at from schema_migrations')];
    });
    final applied = {for (final r in rows) r[0] as String: r};
    final known = migrations.map((m) => m.version).toSet();
    final unknown = applied.keys.where((v) => !known.contains(v));
    if (unknown.isNotEmpty) {
      throw StateError('DB 에는 있지만 파일이 없는 마이그레이션: ${unknown.join(', ')}');
    }
    return [
      for (final m in migrations)
        MigrationStatus(m,
            appliedAt: applied[m.version]?[2] as DateTime?,
            appliedChecksum: applied[m.version]?[1] as String?),
    ];
  }

  /// 아직 안 한 것만 적용하고, 적용한 버전 목록을 돌려준다.
  ///
  /// [only] 를 주면 정확히 그 버전들만(승인된 목록) 적용한다. 대기 목록이 승인 때와
  /// 다르면(파일이 추가·변경됨) 아무것도 적용하지 않고 멈춘다.
  /// [onApplied] 는 파일 하나를 적용할 때마다 걸린 시간과 함께 불린다(실행 기록용).
  Future<List<String>> migrate(
    List<Migration> migrations, {
    List<String>? only,
    void Function(Migration m, Duration took)? onApplied,
  }) async {
    final st = await status(migrations);
    final changed = st.where((s) => s.modified).toList();
    if (changed.isNotEmpty) {
      throw StateError('이미 적용한 마이그레이션 파일이 바뀌었습니다: '
          '${changed.map((s) => s.migration.version).join(', ')}. 새 번호의 파일로 고치세요.');
    }
    final pending = st.where((s) => !s.applied).map((s) => s.migration).toList();
    if (only != null) {
      final want = only.join(',');
      final have = pending.map((m) => m.version).join(',');
      if (want != have) {
        throw StateError('승인한 마이그레이션($want)과 지금 대기 중인 목록($have)이 다릅니다. 다시 확인하세요.');
      }
    }
    final done = <String>[];
    if (pending.isNotEmpty) await _ensureTable(); // 추적 표는 실제 적용할 때만 만든다
    for (final m in pending) {
      final sw = Stopwatch()..start();
      await conn.runTx((tx) async {
        // 같은 DB에 마이그레이션이 동시에 돌지 않게 줄 세운다(트랜잭션이 끝나면 풀림).
        await tx.execute("select pg_advisory_xact_lock(hashtext('my_buffet.migrate'))");
        // 여러 문장이 든 파일이라 단순 질의 방식으로 실행. 실패하면 이 파일 전체가 되돌려진다.
        await tx.execute(m.sql, queryMode: QueryMode.simple);
        await tx.execute(
          Sql.named('''
            insert into schema_migrations (version, name, checksum, applied_by, execution_ms)
            values (@v, @n, @c, current_user, @ms)'''),
          parameters: {'v': m.version, 'n': m.name, 'c': m.checksum, 'ms': sw.elapsedMilliseconds},
        );
      });
      sw.stop();
      done.add(m.version);
      onApplied?.call(m, sw.elapsed);
    }
    return done;
  }
}
