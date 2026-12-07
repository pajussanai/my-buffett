import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../api/api_client.dart';
import '../auth/auth_gate.dart';
import '../auth/auth_service.dart';
import 'brand.dart';
import 'config.dart';
import 'theme.dart';

class MyBuffettApp extends StatelessWidget {
  const MyBuffettApp({super.key, required this.config, required this.auth, this.api});

  final AppConfig config;

  /// 로그인 기능. null 이면 Firebase 설정 전 → 설정 안내 화면(로그인·데이터 화면에 들어가지 않음).
  final AuthService? auth;

  /// 시험용 주입
  final ApiClient? api;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: Brand.webTitle,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        locale: const Locale('ko', 'KR'),
        supportedLocales: const [Locale('ko', 'KR'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: config.problems.isNotEmpty
            ? FirebaseSetupScreen(problems: config.problems)
            : auth == null
                ? const FirebaseSetupScreen()
                : AuthGate(config: config, auth: auth!, api: api),
      );
}
