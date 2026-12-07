import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'app/app.dart';
import 'app/config.dart';
import 'auth/auth_service.dart';
import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final config = AppConfig.fromEnvironment();
  // 실행 환경 설정이 틀리면 Firebase 도 초기화하지 않는다(앱은 설정 오류 화면만 보여 준다)
  runApp(MyBuffettApp(config: config, auth: config.problems.isEmpty ? await _initAuth() : null));
}

/// Firebase(Authentication 만) 초기화. 설정값이 없거나 지원하지 않는 플랫폼이면 null → 설정 안내 화면.
Future<AuthService?> _initAuth() async {
  final FirebaseOptions options;
  try {
    options = DefaultFirebaseOptions.currentPlatform;
  } on UnsupportedError {
    return null;
  }
  if (options.apiKey.isEmpty || options.appId.isEmpty || options.projectId.isEmpty) return null;
  await Firebase.initializeApp(options: options);
  return FirebaseAuthService(FirebaseAuth.instance);
}
