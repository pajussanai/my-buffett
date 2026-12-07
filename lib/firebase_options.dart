// Firebase 클라이언트 설정(공개값, Authentication 만 사용). 값은 소스에 두지 않고 빌드 값으로만 받는다.
//
//   flutter run   -d chrome --dart-define-from-file=env/app.dev.json     # 로컬 개발(DEV Firebase)
//   flutter build web       --dart-define-from-file=env/app.pages.json   # GitHub Pages 검증(운영 Firebase)
//   flutter build web       --dart-define-from-file=env/app.prod.json    # 향후 정식 배포(운영 Firebase)
//
// 필요한 키: FIREBASE_WEB_API_KEY · FIREBASE_WEB_APP_ID · FIREBASE_MESSAGING_SENDER_ID · FIREBASE_PROJECT_ID · FIREBASE_AUTH_DOMAIN
// 하나라도 없거나 형식이 틀리면 설정을 고르지 않는다 → 앱이 "Firebase 설정 전" 화면을 보여 준다(잘못된 프로젝트로 붙지 않음).
// 환경 파일과 Firebase 프로젝트의 짝(dev ↔ DEV 프로젝트, prod ↔ 운영 프로젝트)은 test/env_config_test.dart 와 CI 가 검사한다.
//
// 여기에는 공개 클라이언트 설정만 들어온다(앱 번들에 그대로 들어가는 값). 서비스 계정 JSON·Admin SDK 키·개인키는 절대 넣지 않는다.
// 주의: `flutterfire configure` 는 이 파일을 생성 파일로 덮어쓴다. 실행하지 말고, 새 값은 env/app.<환경>.json 에 넣는다.
// ignore_for_file: type=lint
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show kIsWeb;

class DefaultFirebaseOptions {
  static const _apiKey = String.fromEnvironment('FIREBASE_WEB_API_KEY');
  static const _appId = String.fromEnvironment('FIREBASE_WEB_APP_ID');
  static const _senderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  static const _projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
  static const _authDomain = String.fromEnvironment('FIREBASE_AUTH_DOMAIN');

  /// 빌드 값으로 만든 Web 설정. 값이 없거나 틀리면 UnsupportedError(main 이 설정 안내 화면으로 바꾼다).
  static FirebaseOptions get currentPlatform {
    if (!kIsWeb) throw UnsupportedError('현재는 Web 만 설정돼 있습니다.');
    return fromValues(
      apiKey: _apiKey,
      appId: _appId,
      messagingSenderId: _senderId,
      projectId: _projectId,
      authDomain: _authDomain,
    );
  }

  /// 값 검사 후 설정을 만든다(시험에서도 쓴다). 틀린 값은 이유를 담아 UnsupportedError.
  static FirebaseOptions fromValues({
    required String apiKey,
    required String appId,
    required String messagingSenderId,
    required String projectId,
    required String authDomain,
  }) {
    final problems = validate(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: messagingSenderId,
      projectId: projectId,
      authDomain: authDomain,
    );
    if (problems.isNotEmpty) throw UnsupportedError('Firebase 설정값 오류: ${problems.join(', ')}');
    return FirebaseOptions(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: messagingSenderId,
      projectId: projectId,
      authDomain: authDomain,
    );
  }

  /// 형식 검사. 문제가 있는 키 이름 목록(값은 담지 않는다).
  static List<String> validate({
    required String apiKey,
    required String appId,
    required String messagingSenderId,
    required String projectId,
    required String authDomain,
  }) =>
      [
        if (!RegExp(r'^[A-Za-z0-9_\-]{20,100}$').hasMatch(apiKey)) 'FIREBASE_WEB_API_KEY',
        if (!RegExp(r'^1:\d+:web:[0-9a-f]+$').hasMatch(appId) || !appId.startsWith('1:$messagingSenderId:'))
          'FIREBASE_WEB_APP_ID',
        if (!RegExp(r'^\d{6,20}$').hasMatch(messagingSenderId)) 'FIREBASE_MESSAGING_SENDER_ID',
        if (!RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(projectId)) 'FIREBASE_PROJECT_ID',
        if (authDomain != '$projectId.firebaseapp.com' && authDomain != '$projectId.web.app') 'FIREBASE_AUTH_DOMAIN',
      ];
}
