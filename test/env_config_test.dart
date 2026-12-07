// 환경 파일(env/app.*.json) 검사: DEV·운영 Firebase 프로젝트가 섞이지 않는지, 비밀값·전체 허용이 없는지.
// 이 파일들은 공개값만 담고 Git 에 올라간다(.gitignore 대상 아님). CI 에서도 같은 시험이 돈다.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_buffet/app/config.dart';
import 'package:my_buffet/firebase_options.dart';

Map<String, dynamic> _read(String name) => jsonDecode(File('env/$name').readAsStringSync()) as Map<String, dynamic>;

const _keys = {
  'APP_ENV', 'APP_DEPLOY', 'API_BASE_URL',
  'FIREBASE_WEB_API_KEY', 'FIREBASE_WEB_APP_ID', 'FIREBASE_MESSAGING_SENDER_ID', 'FIREBASE_PROJECT_ID', 'FIREBASE_AUTH_DOMAIN',
};

/// 파일 → (APP_ENV, APP_DEPLOY, Firebase 프로젝트)
const _expected = {
  'app.dev.json': ('dev', 'local', 'my-buffett-dev'),
  'app.pages.json': ('prod', 'github-pages', 'my-buffett-prod'),
  'app.prod.json': ('prod', 'production', 'my-buffett-prod'),
};

void main() {
  test('env 폴더의 app.*.json 은 정해진 3개뿐', () {
    final names = Directory('env').listSync().map((e) => e.uri.pathSegments.last).where((n) => n.startsWith('app.') && n.endsWith('.json')).toSet();
    expect(names, _expected.keys.toSet());
  });

  for (final MapEntry(key: file, value: (env, deploy, project)) in _expected.entries) {
    group(file, () {
      final m = _read(file);

      test('키 목록·환경·배포 위치·Firebase 프로젝트 짝', () {
        expect(m.keys.toSet(), _keys);
        expect(m['APP_ENV'], env);
        expect(m['APP_DEPLOY'], deploy);
        expect(m['FIREBASE_PROJECT_ID'], project, reason: 'DEV·운영 Firebase 가 섞이면 안 됨');
      });

      test('값 형식: Firebase 검사·실행 환경 검사 통과', () {
        expect(
          DefaultFirebaseOptions.validate(
            apiKey: m['FIREBASE_WEB_API_KEY'] as String,
            appId: m['FIREBASE_WEB_APP_ID'] as String,
            messagingSenderId: m['FIREBASE_MESSAGING_SENDER_ID'] as String,
            projectId: m['FIREBASE_PROJECT_ID'] as String,
            authDomain: m['FIREBASE_AUTH_DOMAIN'] as String,
          ),
          isEmpty,
        );
        expect(AppConfig(env: m['APP_ENV'] as String, deploy: m['APP_DEPLOY'] as String, apiBaseUrl: m['API_BASE_URL'] as String).problems,
            isEmpty);
      });

      test('비밀값·관리자 키·DB 주소·전체 허용 없음', () {
        final text = File('env/$file').readAsStringSync();
        for (final bad in [
          RegExp(r'postgres(ql)?://'), RegExp('PRIVATE KEY'), RegExp('private_key'), RegExp('client_email'),
          RegExp('gserviceaccount'), RegExp(r'"\*"'), RegExp('PASSWORD', caseSensitive: false), RegExp('SECRET', caseSensitive: false),
          RegExp('ALLOWED_UIDS'),
        ]) {
          expect(bad.hasMatch(text), isFalse, reason: '$file: ${bad.pattern}');
        }
      });
    });
  }

  test('운영 파일(pages·prod)에는 개발 프로젝트 값이 없고, 개발 파일에는 운영 값이 없다', () {
    final dev = _read('app.dev.json');
    for (final f in ['app.pages.json', 'app.prod.json']) {
      final p = _read(f);
      for (final k in ['FIREBASE_WEB_API_KEY', 'FIREBASE_WEB_APP_ID', 'FIREBASE_MESSAGING_SENDER_ID', 'FIREBASE_PROJECT_ID']) {
        expect(p[k], isNot(dev[k]), reason: '$f $k');
      }
      expect((p['API_BASE_URL'] as String).contains('127.0.0.1') || (p['API_BASE_URL'] as String).contains('localhost'), isFalse);
    }
  });

  test('소스 코드(lib)에 Firebase 프로젝트 ID·API 키를 직접 쓰지 않는다', () {
    final values = <String>{
      for (final f in _expected.keys) ...[
        _read(f)['FIREBASE_PROJECT_ID'] as String,
        _read(f)['FIREBASE_WEB_API_KEY'] as String,
        _read(f)['FIREBASE_WEB_APP_ID'] as String,
      ],
    };
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = f.readAsStringSync();
      for (final v in values) {
        expect(text.contains(v), isFalse, reason: '${f.path} 에 환경 값이 들어 있음');
      }
    }
  });

  test('운영 API 주소 형식(workers.dev https)은 Pages 설정에서 통과, http·경로 끝 /·쿼리는 설정 오류', () {
    final pages = _read('app.pages.json');
    AppConfig withApi(String url) => AppConfig(env: pages['APP_ENV'] as String, deploy: pages['APP_DEPLOY'] as String, apiBaseUrl: url);
    expect(withApi('https://my-buffett-api.example-sub.workers.dev').problems, isEmpty);
    expect(withApi('https://my-buffett-api.example-sub.workers.dev').apiConfigured, isTrue);
    for (final bad in ['http://my-buffett-api.example-sub.workers.dev', 'https://my-buffett-api.example-sub.workers.dev/', 'https://x.workers.dev?a=1', 'http://127.0.0.1:8787']) {
      expect(withApi(bad).problems, ['API_BASE_URL'], reason: bad);
    }
    // Pages 는 배포 결과로 확정된 운영 API(my-buffett-api, workers.dev) 주소만 쓴다. 앱 경로(/my-buffett/)·DEV 로컬 주소 없음
    final api = pages['API_BASE_URL'] as String;
    expect(api, 'https://my-buffett-api.pajussanai-c79.workers.dev');
    expect(withApi(api).problems, isEmpty);
    expect(api.contains('/my-buffett/'), isFalse);
    expect(api, isNot(_read('app.dev.json')['API_BASE_URL']));
  });
}
