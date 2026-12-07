// 운영 마이그레이션 승인 장치 단위 테스트(DB 불필요)
import 'dart:io';

import 'package:mb_db/mb_db.dart';
import 'package:test/test.dart';

void main() {
  final m1 = Migration('0003', 'integrity_fixes', 'alter table asset drop constraint x;\ncreate unique index i on asset (a);');
  final m2 = Migration('0004', 'risky', 'drop table old_stuff;\ndelete from txn where x = 1;\n-- drop table ignored_in_comment');

  test('승인 코드는 대기 목록(번호·체크섬)에 묶인다', () {
    final p = MigrationPlan([m1]);
    expect(p.token, hasLength(12));
    expect(MigrationPlan([m1]).token, p.token, reason: '같은 목록이면 같은 코드');
    expect(MigrationPlan([m1, m2]).token, isNot(p.token), reason: '파일이 추가되면 바뀜');
    final edited = Migration('0003', 'integrity_fixes', '${m1.sql}\n-- 수정');
    expect(MigrationPlan([edited]).token, isNot(p.token), reason: '내용이 바뀌면 바뀜');
  });

  test('승인·백업이 없거나 틀리면 거부', () {
    final p = MigrationPlan([m1]);
    expect(checkApproval(p), hasLength(2));
    expect(checkApproval(p, approve: 'wrong', backup: 'snapshot:pre-0003').single, contains('맞지 않습니다'));
    expect(checkApproval(p, approve: p.token).single, contains('--backup'));
    expect(checkApproval(p, approve: p.token, backup: 'snapshot:'), isNotEmpty);
    expect(checkApproval(p, approve: p.token, backup: 'none:'), isNotEmpty);
    expect(checkApproval(p, approve: p.token, backup: 'C:/no/such/file.dump').single, contains('없습니다'));
  });

  test('승인 코드와 백업이 맞으면 통과', () {
    final p = MigrationPlan([m1]);
    expect(checkApproval(p, approve: p.token, backup: 'snapshot:pre-0003'), isEmpty);
    expect(checkApproval(p, approve: p.token, backup: 'none:빈 DB 첫 적용'), isEmpty);
    final dump = File('${Directory.systemTemp.createTempSync('mb').path}/b.dump')..writeAsStringSync('x');
    expect(checkApproval(p, approve: p.token, backup: dump.path), isEmpty);
    final empty = File('${dump.parent.path}/empty.dump')..writeAsStringSync('');
    expect(checkBackup(empty.path), contains('비어'));
  });

  test('SQL 요약과 위험 문장 표시(주석은 무시)', () {
    expect(summarizeSql(m1.sql), ['alter table asset drop constraint x', 'create unique index i']);
    expect(riskyStatements(m1.sql), isEmpty);
    expect(riskyStatements(m2.sql), ['drop table old_stuff', 'delete from txn']);
  });

  test('실제 0003 파일 요약에 위험 문장이 없다', () {
    final m = Migrator.load('${findProjectRoot()}/db/migrations').firstWhere((m) => m.version == '0003');
    final s = summarizeSql(m.sql);
    expect(s, contains('create unique index asset_symbol_unique'));
    expect(s, contains('alter table txn add constraint txn_account_owner_fk'));
    expect(riskyStatements(m.sql), isEmpty);
  });
}
