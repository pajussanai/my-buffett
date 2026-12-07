import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'migrator.dart';

/// 운영 DB 마이그레이션 승인 장치(docs/prod-migration-procedure.md).
///
/// 운영에서는 대기 중인 파일 목록·체크섬·SQL 요약·위험 문장을 먼저 보여 주고,
/// 사용자가 그 목록에 대한 승인 코드(`--approve`)와 백업 상태(`--backup`)를 명시해야만 적용한다.
/// 승인 코드는 대기 목록의 (번호, 체크섬)에서 만들므로, 승인 후 파일이 하나라도 바뀌거나
/// 추가되면 코드가 달라져 적용되지 않는다.
class MigrationPlan {
  MigrationPlan(this.pending) : token = approvalToken(pending);

  final List<Migration> pending;
  final String token;

  bool get isEmpty => pending.isEmpty;
  List<String> get versions => [for (final m in pending) m.version];
}

/// 대기 목록에 대한 승인 코드(SHA-256 앞 12자리)
String approvalToken(List<Migration> pending) {
  final text = pending.map((m) => '${m.version}:${m.checksum}').join('\n');
  return sha256.convert(utf8.encode(text)).toString().substring(0, 12);
}

/// SQL 에서 주석을 뺀 문장 머리(무엇을 바꾸는지 한눈에 보기 위함)
List<String> summarizeSql(String sql) {
  final noComments = sql
      .split('\n')
      .map((l) => l.contains('--') ? l.substring(0, l.indexOf('--')) : l)
      .join('\n');
  final heads = RegExp(
    r'^\s*(create(\s+or\s+replace)?\s+(unique\s+)?(table|index|function|trigger|constraint\s+trigger|view|policy|schema)\s+[^\s(]+'
    r'|alter\s+(table|database|role|function)\s+[^\s;]+(\s+(add|drop|alter|rename|set|enable|disable)\s+(constraint\s+[^\s;]+|column\s+[^\s;]+|[a-z_]+))?'
    r'|drop\s+(table|index|function|trigger|view|policy|schema|constraint)\s+[^\s;]+'
    r'|(insert\s+into|update|delete\s+from|truncate)\s+[^\s;(]+'
    r'|do\s+\$\$)',
    caseSensitive: false,
    multiLine: true,
  );
  return [for (final m in heads.allMatches(noComments)) m[0]!.trim().replaceAll(RegExp(r'\s+'), ' ')];
}

/// 데이터를 지우거나 바꿀 수 있는 위험 문장
List<String> riskyStatements(String sql) => [
      for (final s in summarizeSql(sql))
        if (RegExp(r'^(drop\s+(table|schema|column)|truncate|delete\s+from|update\s|alter\s+table\s+\S+\s+(drop\s+column|alter\s+column))',
                caseSensitive: false)
            .hasMatch(s) ||
            RegExp(r'alter table \S+ drop column', caseSensitive: false).hasMatch(s))
          s,
    ];

/// 백업 확인 값 검사. 파일 경로면 실제로 있고 비어 있지 않아야 한다.
/// `snapshot:<이름>` (Neon 콘솔·CLI 스냅샷) 또는 `none:<이유>` (백업 없이 진행함을 명시)도 받는다.
String? checkBackup(String? backup) {
  if (backup == null || backup.trim().isEmpty) {
    return '--backup 이 없습니다. 백업 파일 경로, snapshot:<스냅샷 이름>, 또는 none:<이유> 중 하나를 적으세요.';
  }
  final b = backup.trim();
  if (b.startsWith('snapshot:')) {
    return b.length > 'snapshot:'.length ? null : '스냅샷 이름이 비어 있습니다.';
  }
  if (b.startsWith('none:')) {
    return b.length > 'none:'.length + 3 ? null : '백업 없이 진행하는 이유를 적으세요(none:<이유>).';
  }
  final f = File(b);
  if (!f.existsSync()) return '백업 파일이 없습니다: $b';
  if (f.lengthSync() == 0) return '백업 파일이 비어 있습니다: $b';
  return null;
}

/// 승인 검사. 문제가 없으면 빈 목록.
List<String> checkApproval(MigrationPlan plan, {String? approve, String? backup}) => [
      if (approve == null) '--approve 가 없습니다(위에 표시한 승인 코드를 확인 후 넣으세요).',
      if (approve != null && approve != plan.token)
        '승인 코드가 지금 대기 목록과 맞지 않습니다(입력 $approve, 현재 ${plan.token}). 목록이 바뀌었을 수 있습니다.',
      ?checkBackup(backup),
    ];

/// 실행 기록(한 줄 JSON). 비밀번호·연결 문자열 전체는 남기지 않는다.
class MigrationLog {
  MigrationLog(this.file);
  final File file;

  void append(Map<String, Object?> entry) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('${jsonEncode({'at': DateTime.now().toUtc().toIso8601String(), ...entry})}\n',
        mode: FileMode.append, flush: true);
  }
}
