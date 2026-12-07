import 'package:flutter_test/flutter_test.dart';
import 'package:my_buffet/app/config.dart';
import 'package:my_buffet/firebase_options.dart';

// 가상 값(실제 프로젝트 키가 아님). 형식만 실제와 같다.
const _ok = (
  apiKey: 'AIzaTestTestTestTestTestTestTestTestTe',
  appId: '1:123456789012:web:abcdef0123456789',
  sender: '123456789012',
  project: 'sample-project-dev',
  domain: 'sample-project-dev.firebaseapp.com',
);

void main() {
  group('Firebase 설정값 검사(소스에 프로젝트 값 없음, 빌드 값만)', () {
    test('형식이 맞으면 설정을 만든다', () {
      final o = DefaultFirebaseOptions.fromValues(
          apiKey: _ok.apiKey, appId: _ok.appId, messagingSenderId: _ok.sender, projectId: _ok.project, authDomain: _ok.domain);
      expect(o.projectId, _ok.project);
      expect(o.authDomain, _ok.domain);
    });

    test('빌드 값이 없으면(시험 빌드) 설정을 고르지 않는다', () {
      expect(() => DefaultFirebaseOptions.currentPlatform, throwsUnsupportedError);
    });

    test('빈 값·형식 오류·짝이 안 맞는 값은 키 이름으로 거부(값은 메시지에 없음)', () {
      List<String> v({String? apiKey, String? appId, String? sender, String? project, String? domain}) =>
          DefaultFirebaseOptions.validate(
            apiKey: apiKey ?? _ok.apiKey,
            appId: appId ?? _ok.appId,
            messagingSenderId: sender ?? _ok.sender,
            projectId: project ?? _ok.project,
            authDomain: domain ?? _ok.domain,
          );
      expect(v(), isEmpty);
      expect(v(apiKey: ''), ['FIREBASE_WEB_API_KEY']);
      expect(v(appId: '1:999:web:abc'), ['FIREBASE_WEB_APP_ID']); // 발신자 번호와 짝이 안 맞음
      expect(v(sender: 'abc'), containsAll(['FIREBASE_MESSAGING_SENDER_ID', 'FIREBASE_WEB_APP_ID']));
      expect(v(project: ''), containsAll(['FIREBASE_PROJECT_ID', 'FIREBASE_AUTH_DOMAIN']));
      expect(v(domain: 'other-project.firebaseapp.com'), ['FIREBASE_AUTH_DOMAIN']); // 다른 프로젝트 도메인
      try {
        DefaultFirebaseOptions.fromValues(
            apiKey: 'short', appId: _ok.appId, messagingSenderId: _ok.sender, projectId: _ok.project, authDomain: _ok.domain);
        fail('거부돼야 함');
      } on UnsupportedError catch (e) {
        expect(e.message, contains('FIREBASE_WEB_API_KEY'));
        expect(e.message, isNot(contains('short')));
      }
    });
  });

  group('실행 환경 설정 검사(AppConfig)', () {
    test('정상: 로컬 개발·GitHub Pages 검증·정식', () {
      expect(const AppConfig(env: 'dev', apiBaseUrl: 'http://127.0.0.1:8787').problems, isEmpty);
      expect(const AppConfig(env: 'prod', deploy: 'github-pages').problems, isEmpty);
      expect(const AppConfig(env: 'prod', deploy: 'production', apiBaseUrl: 'https://api.example.com').problems, isEmpty);
    });

    test('APP_ENV·APP_DEPLOY·API_BASE_URL 오류', () {
      expect(const AppConfig(env: 'staging').problems, ['APP_ENV']);
      expect(const AppConfig(env: 'dev', deploy: '').problems, ['APP_DEPLOY']);
      expect(const AppConfig(env: 'prod', apiBaseUrl: 'http://127.0.0.1:8787').problems, ['API_BASE_URL']); // 운영은 https 만
      for (final u in ['https://api.example.com/', 'https://api.example.com?x=1', 'ftp://x', 'https://*.example.com', 'https://a.b/#x']) {
        expect(AppConfig(env: 'prod', apiBaseUrl: u).problems, ['API_BASE_URL'], reason: u);
      }
    });

    test('표시: 개발 → "개발 환경", Pages → "검증 환경", 정식 → 없음', () {
      expect(const AppConfig(env: 'dev').badgeLabel, '개발 환경');
      expect(const AppConfig(env: 'prod', deploy: 'github-pages').badgeLabel, '검증 환경');
      expect(const AppConfig(env: 'prod', deploy: 'production').badgeLabel, isNull);
      expect(const AppConfig(env: 'prod', deploy: 'github-pages').deployLabel, 'GitHub Pages 검증');
    });
  });
}
