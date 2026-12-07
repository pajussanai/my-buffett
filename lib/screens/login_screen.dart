import 'dart:async';

import 'package:flutter/material.dart';

import '../app/brand.dart';
import '../app/theme.dart';
import '../auth/auth_service.dart';
import '../widgets/common.dart';

/// 로그인 화면. 1인 앱이라 회원가입은 없다(계정은 Firebase Console 에서만 만든다).
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.auth, this.cooldownUntil, this.notice});

  final AuthService auth;

  /// 로그아웃 직후 이 시각까지 로그인 버튼을 막는다(같은 초 재로그인 거부 대비)
  final DateTime? cooldownUntil;

  /// 로그아웃 결과 등 안내 문구
  final String? notice;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _obscure = true;
  bool _busy = false;
  bool _cooling = false;
  String? _error;
  String? _info;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _info = widget.notice;
    final until = widget.cooldownUntil;
    final wait = until?.difference(DateTime.now());
    if (wait != null && wait > Duration.zero) {
      _cooling = true;
      _timer = Timer(wait, () {
        if (mounted) setState(() => _cooling = false);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  static final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  String? _validateEmail(String? v) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return '이메일을 입력해 주세요.';
    if (!_emailPattern.hasMatch(s)) return '이메일 형식이 올바르지 않아요.';
    return null;
  }

  Future<void> _signIn() async {
    if (_busy || _cooling) return;
    setState(() {
      _error = null;
      _info = null;
    });
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() => _busy = true);
    try {
      await widget.auth.signIn(_email.text, _password.text);
      // 성공하면 인증 상태 스트림이 바뀌어 AuthGate 가 앱 화면으로 바꾼다
    } on AuthFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = const AuthFailure(AuthFailureKind.unknown).message);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _password.clear();
      }
    }
  }

  Future<void> _reset() async {
    final emailError = _validateEmail(_email.text);
    if (emailError != null) {
      setState(() {
        _error = '비밀번호 재설정: $emailError';
        _info = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.auth.sendPasswordReset(_email.text);
      // 계정 존재 여부를 드러내지 않는 문구
      if (mounted) setState(() => _info = '등록된 계정이면 비밀번호 재설정 메일을 보냈어요. 메일함을 확인해 주세요.');
    } on AuthFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '재설정 메일을 보내지 못했어요. 잠시 후 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: Palette.green900,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const BrandMark(onDark: true),
                const SizedBox(height: 28),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 26, 24, 18),
                    child: AutofillGroup(
                      child: Form(
                        key: _form,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Text('로그인', style: text.headlineSmall),
                          const SizedBox(height: 6),
                          Text('등록된 계정으로만 이용할 수 있어요.', style: text.bodySmall),
                          const SizedBox(height: 22),
                          TextFormField(
                            key: const Key('loginEmail'),
                            controller: _email,
                            enabled: !_busy,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: const [AutofillHints.email, AutofillHints.username],
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: '이메일',
                              prefixIcon: Icon(Icons.mail_outline),
                              border: OutlineInputBorder(),
                            ),
                            validator: _validateEmail,
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            key: const Key('loginPassword'),
                            controller: _password,
                            enabled: !_busy,
                            obscureText: _obscure,
                            autofillHints: const [AutofillHints.password],
                            textInputAction: TextInputAction.done,
                            onFieldSubmitted: (_) => _signIn(),
                            decoration: InputDecoration(
                              labelText: '비밀번호',
                              prefixIcon: const Icon(Icons.lock_outline),
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                key: const Key('togglePassword'),
                                tooltip: _obscure ? '비밀번호 표시' : '비밀번호 숨기기',
                                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                                onPressed: () => setState(() => _obscure = !_obscure),
                              ),
                            ),
                            validator: (v) => (v == null || v.isEmpty) ? '비밀번호를 입력해 주세요.' : null,
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 14),
                            _Message(key: const Key('loginError'), text: _error!, error: true),
                          ],
                          if (_info != null) ...[
                            const SizedBox(height: 14),
                            _Message(key: const Key('loginInfo'), text: _info!, error: false),
                          ],
                          const SizedBox(height: 20),
                          FilledButton(
                            key: const Key('loginButton'),
                            style: FilledButton.styleFrom(
                              backgroundColor: Palette.green800,
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: (_busy || _cooling) ? null : _signIn,
                            child: _busy
                                ? const SizedBox(
                                    width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                : const Text('로그인', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                          const SizedBox(height: 6),
                          TextButton(
                            key: const Key('resetButton'),
                            style: TextButton.styleFrom(foregroundColor: Palette.green700),
                            onPressed: _busy ? null : _reset,
                            child: const Text('비밀번호를 잊으셨나요? 재설정 메일 받기'),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(Brand.disclaimer,
                    textAlign: TextAlign.center,
                    style: text.bodySmall?.copyWith(color: const Color(0xFFB9C7BF), fontSize: 11)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({super.key, required this.text, required this.error});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: error ? const Color(0xFFFBEAEA) : Palette.goldSoft,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(error ? Icons.error_outline : Icons.info_outline,
              size: 18, color: error ? const Color(0xFFB3261E) : Palette.green700),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13, color: Palette.ink))),
        ]),
      );
}
