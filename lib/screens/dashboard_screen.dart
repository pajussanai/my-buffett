import 'package:flutter/material.dart';

import '../app/config.dart';
import '../app/shell.dart';
import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import 'dashboard_live.dart';

/// 대시보드. 서버가 연결되면 계산 엔진 결과(총자산·총투자금·평가손익·누적 수익률·비중)를 보여 주고,
/// 연결 전에는 숫자를 만들지 않고 "미설정·데이터 없음"을 보여 준다.
class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key, required this.config, required this.onNavigate, this.store});

  final AppConfig config;
  final void Function(Menu) onNavigate;
  final PortfolioStore? store;

  @override
  Widget build(BuildContext context) {
    final s = store;
    if (s != null && s.isConfigured) return LiveDashboard(store: s, onNavigate: onNavigate);
    return _placeholder(context);
  }

  Widget _placeholder(BuildContext context) => AppPage(
        title: '대시보드',
        subtitle: '데이터 기준일: 아직 수집한 데이터가 없어요',
        children: [
          _SetupCard(config: config, onNavigate: onNavigate),
          const SectionTitle('자산 요약'),
          const ResponsiveGrid(children: [
            MetricCard(label: '총 금융자산', emptyText: '데이터 없음'),
            MetricCard(label: '누적 투자원금', emptyText: '데이터 없음', note: '입금 − 출금(기초 잔고 포함)'),
            MetricCard(label: '현재 평가금액', emptyText: '데이터 없음'),
            MetricCard(label: '누적 투자손익', emptyText: '데이터 없음'),
            MetricCard(label: '누적 수익률', emptyText: '데이터 없음', note: 'TWR·XIRR 함께 표시 예정'),
          ]),
          const SectionTitle('이번 달'),
          const ResponsiveGrid(children: [
            MetricCard(label: '이번 달 투자 예산', emptyText: '미설정', note: '설정에서 직접 입력해요'),
            MetricCard(label: '이번 달 실제 투자금액', emptyText: '데이터 없음'),
          ]),
          const SectionTitle('비중과 추이'),
          const ResponsiveGrid(minItemWidth: 360, children: [
            _EmptyChart(title: '자산군별 투자 비중'),
            _EmptyChart(title: '월별 수익률 추이'),
          ]),
          const SectionTitle('주요 보유 종목'),
          const _EmptyChart(title: '보유 종목이 없어요', height: 96),
        ],
      );
}

class _SetupCard extends StatelessWidget {
  const _SetupCard({required this.config, required this.onNavigate});

  final AppConfig config;
  final void Function(Menu) onNavigate;

  @override
  Widget build(BuildContext context) => Container(
        key: const Key('setupCard'),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Palette.green800,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('시작하기',
                style: TextStyle(color: Palette.gold, fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 10),
            _step('서버(API) 연결', config.apiConfigured),
            _step('월급·월 투자 예산 입력', false),
            _step('계좌와 현재 보유 자산 입력', false),
            _step('목표 자산 배분·위험 한도 확정', false),
            const SizedBox(height: 14),
            FilledButton.tonal(
              onPressed: () => onNavigate(Menu.settings),
              style: FilledButton.styleFrom(backgroundColor: Palette.gold, foregroundColor: Palette.green900),
              child: const Text('설정으로 가기'),
            ),
          ],
        ),
      );

  Widget _step(String text, bool done) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Icon(done ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 18, color: done ? Palette.gold : const Color(0xFF9FB3A8)),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(color: Colors.white))),
        ]),
      );
}

class _EmptyChart extends StatelessWidget {
  const _EmptyChart({required this.title, this.height = 180});

  final String title;
  final double height;

  @override
  Widget build(BuildContext context) => Card(
        child: SizedBox(
          height: height,
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.bar_chart_rounded, color: Palette.line, size: 36),
              const SizedBox(height: 6),
              Text(title, style: const TextStyle(color: Palette.muted)),
            ]),
          ),
        ),
      );
}
