import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/shell.dart';
import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'portfolio_screen.dart';
import 'txn_form_screen.dart';

/// 서버 연결 후 대시보드: 총 금융자산·총투자금·평가손익·누적 수익률·비중·계좌별 현황·주요 보유 자산
class LiveDashboard extends StatelessWidget {
  const LiveDashboard({super.key, required this.store, required this.onNavigate});
  final PortfolioStore store;
  final void Function(Menu) onNavigate;

  /// 데이터 기준일: 보유 자산 평가에 실제로 쓰인 가격 날짜(mb_core priceAsOf — 직접 입력 우선, 미래 날짜 제외, 성과 화면과 같은 오래됨 기준)
  static String asOfText(PortfolioStore s) {
    final r = s.report;
    if (r == null) return s.loading ? '데이터 기준일: 불러오는 중' : '데이터 기준일: 확인할 수 없어요';
    final a = priceAsOf(r, s.today());
    if (a.none) return '데이터 기준일: 시세로 평가하는 보유 자산이 없어요';
    return [
      a.latest == null ? '데이터 기준일: 확인된 시세 없음' : '데이터 기준일 ${ymdKo(a.latest!)}(보유 자산 최신 시세)',
      if (a.stale > 0) '가격 오래됨 ${a.stale}개',
      if (a.unpriced > 0) '시세 미확인 ${a.unpriced}개(평가 제외)',
      if (a.future > 0) '미래 날짜 가격 ${a.future}개 제외',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) => AppPage(
        title: '대시보드',
        subtitle: asOfText(store),
        children: [
          StoreView(
            store: store,
            builder: (context, s) {
              final r = s.report!;
              if (!r.hasData) return _empty(context, s);
              final ret = r.cumulativeReturn;
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                ResponsiveGrid(children: [
                  MetricCard(
                    key: const Key('mTotal'),
                    label: '총 금융자산',
                    value: krw(r.totalAssetsKrw),
                    emptyText: '데이터 없음',
                    note: r.complete ? '평가액 + 현금' : '평가 미확인 ${r.unknownValueCount}개 제외(확인된 부분만)',
                  ),
                  MetricCard(
                    key: const Key('mInvested'),
                    label: '총투자금',
                    value: krw(r.investedKrw),
                    emptyText: '데이터 없음',
                    note: r.investedFromCostBasis ? '입금 기록이 없어 보유 원가로 표시' : '입금 − 출금 + 기초 잔고',
                  ),
                  MetricCard(
                      key: const Key('mUnrealized'),
                      label: '평가 손익',
                      value: signedKrw(r.unrealizedKrw),
                      emptyText: '데이터 없음',
                      note: '시세가 확인된 보유분'),
                  MetricCard(
                    key: const Key('mReturn'),
                    label: '누적 수익률(단순)',
                    value: ret == null ? null : pct(ret),
                    emptyText: '계산 불가',
                    note: ret == null ? '모든 자산의 평가가 확인돼야 계산해요' : '참고 지표(입금 시점 미반영)',
                  ),
                  MetricCard(label: '실현 손익', value: signedKrw(r.realizedKrw), emptyText: '—'),
                  MetricCard(
                      label: '배당·이자',
                      value: krw(r.incomeKrw),
                      emptyText: '—',
                      note: r.expensesKrw > Decimal.zero ? '별도 수수료·세금 ${krw(r.expensesKrw)}' : null),
                ]),
                if (r.issues.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _Issues(issues: r.issues, store: s),
                ],
                const SectionTitle('자산 유형별 비중'),
                _Allocation(slices: r.allocation),
                const SectionTitle('계좌별 현황'),
                Card(
                  child: Column(children: [
                    for (final (i, a) in r.accounts.indexed) ...[
                      if (i > 0) const Divider(height: 1, color: Palette.line),
                      AccountTile(store: s, account: a.account, summary: a, editable: false),
                    ],
                  ]),
                ),
                const SectionTitle('주요 보유 자산'),
                HoldingsList(store: s, limit: 5),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const Key('dashAddTxn'),
                    style: FilledButton.styleFrom(backgroundColor: Palette.green800),
                    onPressed: () => openTxnForm(context, s),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('거래 입력'),
                  ),
                ),
              ]);
            },
          ),
        ],
      );

  Widget _empty(BuildContext context, PortfolioStore s) => Container(
        key: const Key('startCard'),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(color: Palette.green800, borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('시작하기', style: TextStyle(color: Palette.gold, fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 10),
          Text(
            s.accounts.isEmpty
                ? '① 계좌를 등록하고 ② 자산을 등록한 뒤 ③ 입금·매수 또는 기초 잔고를 입력하세요.'
                : '자산을 등록하고 입금·매수 또는 기초 잔고 거래를 입력하세요.',
            style: const TextStyle(color: Colors.white),
          ),
          const SizedBox(height: 14),
          Wrap(spacing: 8, children: [
            FilledButton.tonal(
              onPressed: () => onNavigate(Menu.portfolio),
              style: FilledButton.styleFrom(backgroundColor: Palette.gold, foregroundColor: Palette.green900),
              child: const Text('포트폴리오로 가기'),
            ),
            if (s.accounts.isNotEmpty)
              OutlinedButton(
                onPressed: () => openTxnForm(context, s),
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Palette.gold)),
                child: const Text('거래 입력'),
              ),
          ]),
        ]),
      );
}

class _Allocation extends StatelessWidget {
  const _Allocation({required this.slices});
  final List<AllocationSlice> slices;

  static const _colors = [
    Palette.green800, Palette.gold, Palette.green700, Color(0xFF8AA79A), Color(0xFFD8C08F),
    Color(0xFF4F6F62), Color(0xFFA38252), Color(0xFF9DB2A7), Color(0xFFC9B48A),
  ];

  @override
  Widget build(BuildContext context) {
    if (slices.isEmpty) {
      return const NoticeCard(icon: Icons.pie_chart_outline, title: '비중을 계산할 평가액이 없어요', message: '시세가 확인된 자산·현금이 생기면 보여요.');
    }
    return Card(
      key: const Key('allocation'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 14,
              child: Row(children: [
                for (final (i, s) in slices.indexed)
                  Expanded(
                      flex: (decimalToDouble(s.weight) * 1000).round().clamp(1, 1000),
                      child: Container(color: _colors[i % _colors.length])),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          for (final (i, s) in slices.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: _colors[i % _colors.length], borderRadius: BorderRadius.circular(2))),
                const SizedBox(width: 8),
                Expanded(child: Text(s.label)),
                Text(pct(s.weight, signed: false), style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(width: 12),
                SizedBox(
                    width: 120,
                    child: Text(krw(s.valueKrw), textAlign: TextAlign.right, style: const TextStyle(color: Palette.muted))),
              ]),
            ),
        ]),
      ),
    );
  }
}

class _Issues extends StatelessWidget {
  const _Issues({required this.issues, required this.store});
  final List<PortfolioIssue> issues;
  final PortfolioStore store;

  @override
  Widget build(BuildContext context) {
    final lines = <String>{
      for (final i in issues) '${i.assetId == null ? '' : '${store.asset(i.assetId)?.name ?? ''}: '}${i.message}',
    }.toList();
    return Container(
      key: const Key('issues'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Palette.goldSoft, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('확인이 필요한 항목', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        for (final l in lines.take(6)) Text('· $l', style: const TextStyle(fontSize: 13)),
        if (lines.length > 6) Text('외 ${lines.length - 6}건', style: const TextStyle(fontSize: 12, color: Palette.muted)),
      ]),
    );
  }
}
