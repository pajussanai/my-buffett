import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../app/brand.dart';
import '../app/config.dart';
import '../app/theme.dart';
import '../auth/auth_gate.dart';
import '../widgets/common.dart';

/// 설정. 월급·예산은 사용자가 직접 입력하기 전까지 "미설정"(앱이 값을 가정하지 않는다).
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.config, required this.session});

  final AppConfig config;
  final Session session;

  @override
  Widget build(BuildContext context) => AppPage(
        title: '설정',
        children: [
          const SectionTitle('월급과 투자 예산'),
          const ResponsiveGrid(children: [
            MetricCard(label: '월급', emptyText: '미설정', note: '입력 기능은 Phase 3에서 연결돼요'),
            MetricCard(label: '월 투자 예산(고정)', emptyText: '미설정', note: '바꾸면 적용 시작 월부터 반영돼요'),
            MetricCard(label: '투자 여력(예산 ÷ 월급)', emptyText: '계산 불가', note: '두 값을 모두 입력하면 계산해요'),
          ]),
          const SectionTitle('계정'),
          _AccountCard(session: session, showUid: !config.isProd),
          const SectionTitle('연결 상태'),
          Card(
            child: Column(children: [
              ListTile(
                title: const Text('실행 환경'),
                trailing: Text(config.isProd ? '운영' : '개발'),
              ),
              const Divider(height: 1, color: Palette.line),
              ListTile(
                title: const Text('배포 위치'),
                trailing: Text(config.deployLabel, key: const Key('deployLabel')),
              ),
              const Divider(height: 1, color: Palette.line),
              ListTile(
                title: const Text('서버(API)'),
                subtitle: const Text('앱은 로그인 토큰으로 서버 API 만 호출해요. DB 정보는 앱에 없어요'),
                trailing: Text(config.apiConfigured ? '설정됨' : '연결 전', key: const Key('backendStatus')),
              ),
            ]),
          ),
          const SectionTitle('정보'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BrandMark(),
                  const SizedBox(height: 14),
                  Text(Brand.disclaimer, key: const Key('disclaimer'), style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
        ],
      );
}

/// 로그인 계정과 서버 접근 상태(GET /auth/me), 로그아웃·다른 기기 세션 끊기
class _AccountCard extends StatefulWidget {
  const _AccountCard({required this.session, required this.showUid});
  final Session session;

  /// 개발 환경에서만 UID 확인 줄을 보여 준다(DB·허용 목록 등록 준비용)
  final bool showUid;

  @override
  State<_AccountCard> createState() => _AccountCardState();
}

class _AccountCardState extends State<_AccountCard> {
  late Future<String?> _access = _check();
  bool _busy = false;
  String? _message;

  Future<String?> _check() => widget.session.api.isConfigured ? widget.session.api.me() : Future.value(null);

  Future<void> _revokeOthers() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.session.api.revokeOtherSessions();
      if (mounted) setState(() => _message = '다른 기기의 세션을 모두 끊었어요.');
    } on ApiException catch (e) {
      if (mounted) setState(() => _message = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    await widget.session.signOut(revokeServer: true);
  }

  @override
  Widget build(BuildContext context) {
    final api = widget.session.api;
    return Card(
      child: Column(children: [
        ListTile(
          leading: const Icon(Icons.account_circle_outlined, color: Palette.green700),
          title: const Text('로그인 계정'),
          subtitle: Text(widget.session.user.email ?? '(이메일 없음)', key: const Key('accountEmail')),
        ),
        if (widget.showUid) ...[
          const Divider(height: 1, color: Palette.line),
          _UidTile(uid: widget.session.user.uid),
        ],
        const Divider(height: 1, color: Palette.line),
        FutureBuilder<String?>(
          future: _access,
          builder: (context, snap) {
            final (String status, String detail, bool ok) = switch (snap) {
              _ when !api.isConfigured => ('연결 전', '서버 주소가 아직 설정되지 않아 데이터에 접근하지 않아요', false),
              AsyncSnapshot(connectionState: ConnectionState.waiting) => ('확인 중', '서버에 접근 권한을 확인하고 있어요', false),
              AsyncSnapshot(hasError: true, error: final ApiException e) => (_label(e.kind), e.message, false),
              AsyncSnapshot(hasError: true) => ('오류', '접근 권한을 확인하지 못했어요', false),
              _ => ('허용됨', '서버가 이 계정의 데이터 접근을 허용했어요', true),
            };
            return ListTile(
              key: const Key('serverAccess'),
              leading: Icon(ok ? Icons.verified_user_outlined : Icons.shield_outlined,
                  color: ok ? Palette.green700 : Palette.muted),
              title: const Text('데이터 접근'),
              subtitle: Text(detail),
              trailing: Text(status, key: const Key('serverAccessStatus')),
              onTap: api.isConfigured && !_busy ? () => setState(() => _access = _check()) : null,
            );
          },
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(_message!, key: const Key('accountMessage'), style: Theme.of(context).textTheme.bodySmall),
          ),
        const Divider(height: 1, color: Palette.line),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: [
            if (api.isConfigured)
              OutlinedButton.icon(
                key: const Key('revokeOthersButton'),
                onPressed: _busy ? null : _revokeOthers,
                icon: const Icon(Icons.devices_other_outlined, size: 18),
                label: const Text('다른 기기 로그아웃'),
              ),
            FilledButton.icon(
              key: const Key('signOutButton'),
              style: FilledButton.styleFrom(backgroundColor: Palette.green800),
              onPressed: _busy ? null : _signOut,
              icon: const Icon(Icons.logout, size: 18),
              label: Text(api.isConfigured ? '로그아웃(모든 기기)' : '로그아웃'),
            ),
          ]),
        ),
      ]),
    );
  }

  static String _label(ApiErrorKind k) => _accessLabel(k);
}

/// Firebase UID 확인(개발 환경). 현재 로그인 사용자의 uid 를 실행 중에만 읽는다.
/// 화면에는 앞 6자·뒤 4자만 보이고, 전체 값은 복사 버튼으로만 클립보드에 넣는다(파일·로그에 남기지 않음).
class _UidTile extends StatelessWidget {
  const _UidTile({required this.uid});
  final String uid;

  static String mask(String uid) =>
      uid.length <= 10 ? '${uid.substring(0, uid.length.clamp(0, 2))}…(${uid.length}자)' : '${uid.substring(0, 6)}…${uid.substring(uid.length - 4)} (${uid.length}자)';

  @override
  Widget build(BuildContext context) => ListTile(
        key: const Key('uidTile'),
        leading: const Icon(Icons.fingerprint, color: Palette.green700),
        title: const Text('Firebase UID(개발 환경에서만 표시)'),
        subtitle: Text(mask(uid), key: const Key('uidMasked')),
        trailing: IconButton(
          key: const Key('copyUid'),
          tooltip: 'UID 복사',
          icon: const Icon(Icons.copy_outlined),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: uid));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('UID 를 클립보드에 복사했어요. Firebase Console 사용자 검색에 붙여 넣어 확인하세요.')),
              );
            }
          },
        ),
      );
}

String _accessLabel(ApiErrorKind k) => switch (k) {
        ApiErrorKind.notAllowed => '허용 안 됨',
        ApiErrorKind.accountUnavailable => '미등록',
        ApiErrorKind.sessionRevoked => '세션 만료',
        ApiErrorKind.unauthenticated => '인증 실패',
        ApiErrorKind.network => '연결 실패',
        ApiErrorKind.server => '서버 오류',
        ApiErrorKind.notConfigured => '연결 전',
        ApiErrorKind.signedOut => '로그아웃됨',
        ApiErrorKind.invalidInput || ApiErrorKind.notFound || ApiErrorKind.conflict || ApiErrorKind.unexpected => '오류',
      };
