import 'package:flutter/material.dart';

import '../auth/auth_gate.dart';
import '../data/plan_store.dart';
import '../data/planning_api.dart';
import '../data/portfolio_api.dart';
import '../data/portfolio_store.dart';
import '../screens/dashboard_screen.dart';
import '../screens/performance_screen.dart';
import '../screens/plan_screen.dart';
import '../screens/portfolio_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/transactions_screen.dart';
import '../widgets/common.dart';
import 'config.dart';
import 'theme.dart';

/// 메뉴 7개(지시서 §7)
enum Menu {
  dashboard('대시보드', Icons.space_dashboard_outlined, Icons.space_dashboard),
  portfolio('포트폴리오', Icons.pie_chart_outline, Icons.pie_chart),
  analysis('투자 분석', Icons.insights_outlined, Icons.insights),
  plan('월간 투자 계획', Icons.event_note_outlined, Icons.event_note),
  history('투자 내역', Icons.receipt_long_outlined, Icons.receipt_long),
  performance('성과 분석', Icons.show_chart_outlined, Icons.show_chart),
  settings('설정', Icons.settings_outlined, Icons.settings);

  const Menu(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// 넓은 화면(웹·태블릿)은 왼쪽 메뉴, 좁은 화면(휴대폰)은 서랍 메뉴.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.config, required this.session});

  final AppConfig config;

  /// 로그인 세션(사용자·API·로그아웃). AuthGate 가 로그인 상태에서만 만든다.
  final Session session;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  Menu _menu = Menu.dashboard;

  /// 이 로그인 사용자의 포트폴리오 상태(서버 주소가 없으면 null). AppShell 은 사용자마다 새로 만들어진다.
  PortfolioStore? _store;
  PlanStore? _plans;

  @override
  void initState() {
    super.initState();
    if (widget.session.api.isConfigured) {
      _store = PortfolioStore(PortfolioApi(widget.session.api))..load();
      _plans = PlanStore(PlanningApi(widget.session.api), _store!);
    }
  }

  @override
  void dispose() {
    _plans?.dispose();
    _store?.dispose();
    super.dispose();
  }

  void _go(Menu m) => setState(() => _menu = m);

  Widget _body() => switch (_menu) {
        Menu.dashboard => DashboardScreen(config: widget.config, onNavigate: _go, store: _store),
        Menu.settings => SettingsScreen(config: widget.config, session: widget.session),
        Menu.portfolio => PortfolioScreen(store: _store),
        Menu.analysis => const PlannedScreen(
            menu: '투자 분석',
            phase: 'Phase 6 투자 분석·배분',
            items: ['종목별 평가(근거 데이터·출처·기준일 표시)', '근거가 부족한 항목은 "데이터 부족"으로 표시', '암호화폐 별도 평가 체계', '포트폴리오 위험·상관관계'],
          ),
        Menu.plan => PlanScreen(portfolio: _store, plans: _plans),
        Menu.history => TransactionsScreen(store: _store),
        Menu.performance => PerformanceScreen(store: _store),
      };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 960;
    final badge = widget.config.badgeLabel;
    final envBadge = badge == null ? null : EnvBadge(label: badge);
    if (wide) {
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              extended: true,
              minExtendedWidth: 232,
              selectedIndex: _menu.index,
              onDestinationSelected: (i) => _go(Menu.values[i]),
              leading: const Padding(
                padding: EdgeInsets.fromLTRB(16, 20, 16, 24),
                child: BrandMark(onDark: true),
              ),
              trailing: envBadge == null
                  ? null
                  : Expanded(
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: Padding(padding: const EdgeInsets.all(16), child: envBadge),
                      ),
                    ),
              destinations: [
                for (final m in Menu.values)
                  NavigationRailDestination(
                    icon: Icon(m.icon),
                    selectedIcon: Icon(m.selectedIcon),
                    label: Text(m.label),
                  ),
              ],
            ),
            Expanded(child: _body()),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_menu.label),
        actions: [if (envBadge != null) Padding(padding: const EdgeInsets.only(right: 12), child: envBadge)],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              const Padding(padding: EdgeInsets.fromLTRB(20, 16, 20, 20), child: BrandMark(onDark: true)),
              for (final m in Menu.values)
                ListTile(
                  key: Key('menu-${m.name}'),
                  leading: Icon(m == _menu ? m.selectedIcon : m.icon,
                      color: m == _menu ? Palette.gold : const Color(0xFFB9C7BF)),
                  title: Text(m.label,
                      style: TextStyle(
                          color: m == _menu ? Colors.white : const Color(0xFFD5DED9),
                          fontWeight: m == _menu ? FontWeight.w700 : FontWeight.w500)),
                  selected: m == _menu,
                  selectedTileColor: Palette.green700,
                  onTap: () {
                    Navigator.of(context).pop();
                    _go(m);
                  },
                ),
            ],
          ),
        ),
      ),
      body: _body(),
    );
  }
}
