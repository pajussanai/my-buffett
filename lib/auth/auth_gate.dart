import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app/config.dart';
import '../app/shell.dart';
import '../app/theme.dart';
import '../screens/login_screen.dart';
import '../widgets/common.dart';
import 'auth_service.dart';

/// 로그인한 사용자의 세션: 화면이 쓰는 사용자·API·로그아웃
class Session {
  const Session({required this.user, required this.auth, required this.api, required this.signOut});
  final AppUser user;
  final AuthService auth;
  final ApiClient api;

  /// 로그아웃. [revokeServer] 면 먼저 서버에서 모든 기기 세션을 폐기(POST /auth/logout)한 뒤
  /// Firebase 세션을 끝낸다. 서버 폐기가 실패해도 이 기기에서는 로그아웃한다.
  final Future<void> Function({bool revokeServer}) signOut;
}

/// 인증 상태에 따라 화면을 나눈다.
///   상태 확인 중 → 대기 화면, 로그아웃 → 로그인 화면, 로그인 → 기존 앱 화면(AppShell).
/// Firebase 로그인만으로 데이터에 접근할 수는 없다: 데이터는 Workers 가 허용 UID·DB 등록을 확인한 뒤에만 준다.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key, required this.config, required this.auth, this.api});

  final AppConfig config;
  final AuthService auth;

  /// 시험용 주입. 없으면 설정의 API 주소로 만든다.
  final ApiClient? api;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final ApiClient _api = widget.api ?? ApiClient(baseUrl: widget.config.apiBaseUrl, auth: widget.auth);
  late final Stream<AppUser?> _states = widget.auth.authStateChanges();
  DateTime? _cooldownUntil;
  String? _notice;

  Future<void> _signOut({bool revokeServer = true}) async {
    String? notice;
    if (revokeServer && _api.isConfigured) {
      try {
        await _api.logoutAllDevices();
      } on ApiException catch (e) {
        if (e.kind != ApiErrorKind.sessionRevoked && e.kind != ApiErrorKind.signedOut) {
          notice = '서버의 세션 폐기는 실패했어요(${e.message}). 이 기기에서는 로그아웃했어요.';
        }
      }
    }
    await widget.auth.signOut();
    if (!mounted) return;
    setState(() {
      // 폐기 시각과 같은 초에 다시 로그인하면 서버가 거부하므로 1초 동안 로그인 버튼을 막는다(phase3-security.md §4)
      _cooldownUntil = DateTime.now().add(const Duration(seconds: 1));
      _notice = notice;
    });
  }

  @override
  void dispose() {
    if (widget.api == null) _api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<AppUser?>(
        stream: _states,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) return const _Splash();
          final user = snap.data;
          if (user == null) {
            return LoginScreen(
              key: const Key('loginScreen'),
              auth: widget.auth,
              cooldownUntil: _cooldownUntil,
              notice: _notice,
            );
          }
          return AppShell(
            key: ValueKey('shell-${user.uid}'), // 사용자가 바뀌면 화면 상태도 새로 만든다
            config: widget.config,
            session: Session(user: user, auth: widget.auth, api: _api, signOut: _signOut),
          );
        },
      );
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) => const Scaffold(
        key: Key('authSplash'),
        backgroundColor: Palette.green900,
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            BrandMark(onDark: true),
            SizedBox(height: 24),
            SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Palette.gold)),
          ]),
        ),
      );
}

/// Firebase 설정값이 없거나 실행 환경 설정이 틀렸을 때. 로그인·데이터 화면에 들어가지 않는다.
/// [problems] 는 틀린 설정의 키 이름만(값은 보이지 않는다).
class FirebaseSetupScreen extends StatelessWidget {
  const FirebaseSetupScreen({super.key, this.problems = const []});

  final List<String> problems;

  @override
  Widget build(BuildContext context) => Scaffold(
        key: const Key('firebaseSetup'),
        backgroundColor: Palette.green900,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const BrandMark(),
                    const SizedBox(height: 20),
                    Text(problems.isEmpty ? 'Firebase 설정 전' : '실행 환경 설정 오류', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Text(
                      problems.isEmpty
                          ? '로그인 설정값이 아직 없어요. 개발자가 이 환경의 Firebase Web 설정을 연결하면 로그인할 수 있어요.'
                          : '빌드 설정값이 올바르지 않아 앱을 시작하지 않았어요. 확인할 항목: ${problems.join(', ')}',
                      key: const Key('setupMessage'),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}
