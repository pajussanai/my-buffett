import 'dart:async';

import 'package:my_buffet/auth/auth_service.dart';

/// 시험용 가짜 로그인(Firebase 를 호출하지 않는다)
class FakeAuth implements AuthService {
  FakeAuth({AppUser? user, this.emitInitial = true}) : _user = user; // ignore: prefer_initializing_formals

  AppUser? _user;

  /// false 면 구독해도 첫 상태를 알려 주지 않는다(상태 확인 중 화면 시험)
  final bool emitInitial;
  final _ctrl = StreamController<AppUser?>.broadcast();

  final Map<String, String> passwords = {'me@example.com': 'right-password'};
  String token = 'test-id-token-1';
  int tokenCalls = 0;
  int forceRefreshCalls = 0;
  int signInCalls = 0;
  int signOutCalls = 0;
  final List<String> resetEmails = [];

  static const userA = AppUser(uid: 'uid-A', email: 'me@example.com');

  @override
  Stream<AppUser?> authStateChanges() async* {
    if (emitInitial) yield _user;
    yield* _ctrl.stream;
  }

  @override
  AppUser? get currentUser => _user;

  void emit(AppUser? u) {
    _user = u;
    _ctrl.add(u);
  }

  @override
  Future<void> signIn(String email, String password) async {
    signInCalls++;
    if (passwords[email.trim()] != password) throw const AuthFailure(AuthFailureKind.invalidCredential);
    emit(AppUser(uid: 'uid-A', email: email.trim()));
  }

  @override
  Future<void> sendPasswordReset(String email) async => resetEmails.add(email.trim());

  @override
  Future<void> signOut() async {
    signOutCalls++;
    emit(null);
  }

  @override
  Future<String?> idToken({bool forceRefresh = false}) async {
    if (_user == null) return null;
    tokenCalls++;
    if (forceRefresh) {
      forceRefreshCalls++;
      token = 'test-id-token-refreshed';
    }
    return token;
  }
}
