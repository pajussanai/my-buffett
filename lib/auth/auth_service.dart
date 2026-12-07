import 'package:firebase_auth/firebase_auth.dart';

/// 앱이 쓰는 로그인 사용자 정보(최소한만)
class AppUser {
  const AppUser({required this.uid, this.email});
  final String uid;
  final String? email;
}

enum AuthFailureKind { invalidCredential, invalidEmail, userDisabled, tooManyRequests, network, unknown }

/// 로그인 실패. 메시지는 사용자에게 그대로 보여 줄 수 있다(비밀번호·토큰을 담지 않는다).
class AuthFailure implements Exception {
  const AuthFailure(this.kind);
  final AuthFailureKind kind;

  String get message => switch (kind) {
        AuthFailureKind.invalidCredential => '이메일 또는 비밀번호가 올바르지 않아요.',
        AuthFailureKind.invalidEmail => '이메일 형식이 올바르지 않아요.',
        AuthFailureKind.userDisabled => '사용이 중지된 계정이에요.',
        AuthFailureKind.tooManyRequests => '시도가 너무 많아요. 잠시 후 다시 시도해 주세요.',
        AuthFailureKind.network => '네트워크에 연결할 수 없어요.',
        AuthFailureKind.unknown => '로그인하지 못했어요. 잠시 후 다시 시도해 주세요.',
      };

  @override
  String toString() => 'AuthFailure($kind)';
}

/// 로그인 기능. 화면·API 클라이언트는 이 인터페이스만 쓴다(시험에서는 가짜 구현으로 바꾼다).
/// 공개 회원가입은 없다 — 계정은 Firebase Console 에서만 만든다(1인 앱).
abstract interface class AuthService {
  /// 로그인 상태 변화. 구독하면 현재 상태부터 알려 준다(웹은 저장된 세션 복원 뒤).
  Stream<AppUser?> authStateChanges();
  AppUser? get currentUser;
  Future<void> signIn(String email, String password);
  Future<void> sendPasswordReset(String email);
  Future<void> signOut();

  /// 현재 사용자의 Firebase ID 토큰(만료 전이면 캐시, [forceRefresh] 면 새로 발급). 로그아웃 상태면 null.
  Future<String?> idToken({bool forceRefresh = false});
}

class FirebaseAuthService implements AuthService {
  FirebaseAuthService(this._auth);
  final FirebaseAuth _auth;

  static AppUser? _map(User? u) => u == null ? null : AppUser(uid: u.uid, email: u.email);

  @override
  Stream<AppUser?> authStateChanges() => _auth.authStateChanges().map(_map);

  @override
  AppUser? get currentUser => _map(_auth.currentUser);

  @override
  Future<void> signIn(String email, String password) async {
    try {
      await _auth.signInWithEmailAndPassword(email: email.trim(), password: password);
    } on FirebaseAuthException catch (e) {
      throw AuthFailure(mapFirebaseAuthCode(e.code));
    }
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (e) {
      // 계정 존재 여부를 드러내지 않는다: 없는 사용자도 성공처럼 처리
      if (e.code == 'user-not-found') return;
      throw AuthFailure(mapFirebaseAuthCode(e.code));
    }
  }

  @override
  Future<void> signOut() => _auth.signOut();

  @override
  Future<String?> idToken({bool forceRefresh = false}) async =>
      _auth.currentUser?.getIdToken(forceRefresh);
}

/// Firebase 오류 코드 → 사용자 메시지 분류
AuthFailureKind mapFirebaseAuthCode(String code) => switch (code) {
      'invalid-credential' || 'invalid-login-credentials' || 'wrong-password' || 'user-not-found' =>
        AuthFailureKind.invalidCredential,
      'invalid-email' || 'missing-email' => AuthFailureKind.invalidEmail,
      'user-disabled' => AuthFailureKind.userDisabled,
      'too-many-requests' => AuthFailureKind.tooManyRequests,
      'network-request-failed' => AuthFailureKind.network,
      _ => AuthFailureKind.unknown,
    };
