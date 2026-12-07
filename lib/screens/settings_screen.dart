import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../app/brand.dart';
import '../app/config.dart';
import '../app/theme.dart';
import '../auth/auth_gate.dart';
import '../data/plan_store.dart';
import '../widgets/common.dart';
import '../widgets/store_view.dart';
import 'invest_settings.dart';

/// 설정. 월급·예산은 사용자가 직접 입력하기 전까지 "미설정"(앱이 값을 가정하지 않는다).
/// 월급·예산은 월간 투자 계획의 투자 설정과 같은 저장소(PlanStore → /settings)를 쓴다(따로 저장하지 않음).
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.config, required this.session, this.plans});

  final AppConfig config;
  final Session session;

  /// 투자 설정 상태(서버 주소가 없으면 null)
  final PlanStore? plans;

  @override
  Widget build(BuildContext context) => AppPage(
        title: '설정',
        children: [
          const SectionTitle('월급과 투자 예산'),
          BudgetSection(plans: plans),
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

/// 설정 화면의 월급·월 투자 예산: 불러오기·오류·요약·수정(월간 투자 계획의 투자 설정과 같은 값·같은 저장 API)
class BudgetSection extends StatefulWidget {
  const BudgetSection({super.key, required this.plans});
  final PlanStore? plans;

  @override
  State<BudgetSection> createState() => _BudgetSectionState();
}

class _BudgetSectionState extends State<BudgetSection> {
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    final p = widget.plans;
    if (p != null && p.isConfigured && p.settings == null && !p.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) => p.load());
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.plans;
    if (p == null || !p.isConfigured) {
      return const NoticeCard(
        key: Key('budgetServerNotReady'),
        icon: Icons.cloud_off_outlined,
        title: '서버 연결 전',
        message: '서버 주소가 설정되면 월급과 월 투자 예산을 저장하고 불러올 수 있어요.',
      );
    }
    return ListenableBuilder(
      listenable: p,
      builder: (context, _) {
        if (p.settings == null && p.error != null && !p.loading) {
          return NoticeCard(
            key: const Key('budgetLoadError'),
            icon: Icons.error_outline,
            title: '월급·예산을 불러오지 못했어요',
            message: p.error!.message,
            action: TextButton(onPressed: p.load, child: const Text('다시 시도')),
          );
        }
        if (p.settings == null) {
          // 불러오는 동안에도 같은 자리·같은 높이의 카드(레이아웃이 튀지 않게)
          return const ResponsiveGrid(key: Key('budgetLoading'), minItemWidth: 220, children: [
            MetricCard(label: '월급(세후, 고정)', emptyText: '불러오는 중…'),
            MetricCard(label: '월 투자 예산(고정)', emptyText: '불러오는 중…'),
            MetricCard(label: '투자 비율(예산 ÷ 월급)', emptyText: '불러오는 중…'),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          BudgetSummary(store: p),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: Text(
                '${p.planMonth.year}년 ${p.planMonth.month}월 계획에 적용되는 값이에요. 월간 투자 계획 > 투자 설정과 같은 값이에요.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            TextButton.icon(
              key: const Key('editBudget'),
              onPressed: () => setState(() => _editing = !_editing),
              icon: Icon(_editing ? Icons.close : Icons.edit_outlined, size: 18),
              label: Text(_editing ? '닫기' : '수정'),
            ),
          ]),
          if (_editing) ...[
            const SizedBox(height: 8),
            BudgetEditor(store: p, onSaved: () => setState(() => _editing = false)),
          ],
        ]);
      },
    );
  }
}
