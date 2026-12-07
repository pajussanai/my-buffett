import 'dart:io';

import 'package:postgres/postgres.dart';

/// DB 환경(개발·운영). Neon에서는 같은 프로젝트의 브랜치 두 개(dev, main)에 대응한다.
enum DbEnv { dev, prod, test }

/// `env/db.<env>.env` 파일(또는 같은 이름의 환경변수)에서 연결 문자열을 읽는다.
/// 이 파일들은 .gitignore 대상이며 앱(웹·모바일) 번들에 절대 넣지 않는다.
String loadDatabaseUrl(DbEnv env, {String? root}) {
  final key = switch (env) {
    DbEnv.dev => 'DATABASE_URL_DEV',
    DbEnv.prod => 'DATABASE_URL_PROD',
    DbEnv.test => 'DATABASE_URL_TEST',
  };
  final value = loadEnvValue(env, key, root: root);
  if (value != null) return value;
  throw StateError('$key 가 없습니다. env/db.${env.name}.env 에 넣거나 환경변수로 주세요 '
      '(예시: env/db.env.example).');
}

/// 같은 이름의 환경변수 또는 `env/db.<env>.env` 의 `KEY=값` 을 읽는다. 없으면 null.
/// 비밀값(역할 비밀번호 등)을 읽는 데도 쓰므로 값을 출력하지 않는다.
String? loadEnvValue(DbEnv env, String key, {String? root}) {
  final fromEnv = Platform.environment[key];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;

  final file = File('${root ?? findProjectRoot()}/env/db.${env.name}.env');
  if (file.existsSync()) {
    for (final line in file.readAsLinesSync()) {
      final t = line.trim();
      if (t.startsWith('#') || !t.contains('=')) continue;
      final i = t.indexOf('=');
      if (t.substring(0, i).trim() == key) {
        final v = t.substring(i + 1).trim().replaceAll(RegExp(r'''^["']|["']$'''), '');
        return v.isEmpty ? null : v;
      }
    }
  }
  return null;
}

/// 현재 위치에서 위로 올라가며 db/migrations 가 있는 폴더를 찾는다.
String findProjectRoot([String? start]) {
  var dir = Directory(start ?? Directory.current.path).absolute;
  while (true) {
    if (Directory('${dir.path}/db/migrations').existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('db/migrations 폴더를 찾지 못했습니다(프로젝트 안에서 실행하세요).');
    }
    dir = parent;
  }
}

/// 연결 문자열을 해석해 연결한다.
///
/// Neon 대시보드가 주는 문자열에는 `channel_binding=require` 가 붙는데, Dart `postgres`
/// 드라이버는 이 매개변수를 모르면 오류를 낸다. 그래서 직접 해석하고, 모르는 매개변수는
/// 무시한다(TLS는 sslmode 로 강제). 원격 호스트는 sslmode 가 없어도 TLS 를 요구한다.
Future<Connection> openDatabase(String url) {
  final uri = Uri.parse(url);
  if (uri.scheme != 'postgres' && uri.scheme != 'postgresql') {
    throw ArgumentError('postgresql:// 로 시작하는 연결 문자열이어야 합니다.');
  }
  final userInfo = uri.userInfo.split(':');
  final host = uri.host;
  final local = host == 'localhost' || host == '127.0.0.1' || host == '::1';
  final sslParam = uri.queryParameters['sslmode'];
  final sslMode = switch (sslParam) {
    'disable' => SslMode.disable,
    'verify-full' || 'verify-ca' => SslMode.verifyFull,
    'require' => SslMode.require,
    _ => local ? SslMode.disable : SslMode.verifyFull,
  };
  if (!local && sslMode == SslMode.disable) {
    throw ArgumentError('원격 DB 에 암호화 없이 연결할 수 없습니다(sslmode=disable 금지).');
  }
  return Connection.open(
    Endpoint(
      host: host,
      port: uri.hasPort ? uri.port : 5432,
      database: uri.pathSegments.isEmpty ? 'postgres' : uri.pathSegments.first,
      username: Uri.decodeComponent(userInfo.first),
      password: userInfo.length > 1 ? Uri.decodeComponent(userInfo[1]) : null,
    ),
    settings: ConnectionSettings(
      sslMode: sslMode,
      applicationName: 'my_buffet',
      // 시간대 데이터가 없는 Postgres(일부 Windows 로컬 빌드)는 ?timezone=GMT 로 맞춘다.
      timeZone: uri.queryParameters['timezone'],
      connectTimeout: const Duration(seconds: 20), // Neon 은 쉬고 있다가 깨어나는 데 몇 초 걸린다
      queryTimeout: const Duration(seconds: 60),
    ),
  );
}

/// 화면용 대상 설명: 계정·DB·지역·호스트 지문(FNV-1a). 호스트·비밀번호는 보이지 않는다.
String describeTarget(String url) {
  final uri = Uri.parse(url);
  final region = RegExp(r'\.([a-z]{2}-[a-z]+-\d)\.aws\.neon\.tech$').firstMatch(uri.host)?.group(1) ?? '-';
  var h = 0x811c9dc5;
  for (final c in uri.host.toLowerCase().codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xffffffff;
  }
  final user = Uri.decodeComponent(uri.userInfo.split(':').first);
  return '$user · DB ${uri.pathSegments.isEmpty ? '-' : uri.pathSegments.first} · 지역 $region · 호스트 지문 ${h.toRadixString(16).padLeft(8, '0')}';
}

/// 로그·화면에 연결 정보를 보여 줄 때 비밀번호를 가린다.
String redactUrl(String url) {
  final uri = Uri.parse(url);
  final user = uri.userInfo.split(':').first;
  return uri.replace(userInfo: user.isEmpty ? '' : '$user:****', query: '').toString()
      .replaceAll(RegExp(r'\?$'), '');
}
