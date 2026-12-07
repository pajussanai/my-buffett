import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/shell.dart' show Menu;
import '../app/theme.dart';
import '../data/plan_store.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'invest_settings.dart' show BudgetSummary;

/// 투자 분석: 전체 자산 · 자산 배분 · 자산별 성과 · 다음 달 투자 제안.
/// 값은 대시보드(computePortfolio)·월간 투자 계획(computeAllocation)과 같은 엔진에서 온다(mb_core analysis.dart).
/// 제안은 정보 제공용이며 거래를 만들거나 바꾸지 않는다.
class AnalysisScreen extends StatefulWidget {
  const AnalysisScreen({super.key, required this.store, required this.plans, required this.onNavigate});
  final PortfolioStore? store;
  final PlanStore? plans;
  final void Function(Menu) onNavigate;

  @override
  State<AnalysisScreen> createState() => _AnalysisScreenState();
}

class _AnalysisScreenState extends State<AnalysisScreen> {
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
    final s = widget.store;
    final listen = Listenable.merge([s, widget.plans]);
    return ListenableBuilder(
      listenable: listen,
      builder: (context, _) {
        final analysis = _analysis();
        return AppPage(
          title: '투자 분석',
          subtitle: analysis == null ? null : asOfLine(analysis),
          children: [
            StoreView(
              store: s,
              builder: (context, store) {
                final a = analysis!;
                if (!a.hasData) {
                  return NoticeCard(
                    key: const Key('analysisEmpty'),
                    icon: Icons.insights_outlined,
                    title: '분석할 자산이 아직 없어요',
                    message: '계좌·자산을 등록하고 입금·매수 또는 기초 잔고를 입력하면 전체 자산, 자산 배분, 자산별 성과와 다음 달 제안을 보여 드려요.',
                    action: TextButton(onPressed: () => widget.onNavigate(Menu.portfolio), child: const Text('포트폴리오로 가기')),
                  );
                }
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _Overview(a: a),
                  _DataNotice(a: a),
                  const SectionTitle('자산 배분'),
                  _GroupChart(a: a, targetsSaved: widget.plans?.settings?.targets != null),
                  const SectionTitle('자산별 투자 성과'),
                  _HoldingsTable(a: a, accountName: (id) => store.account(id)?.name ?? '계좌'),
                  const SectionTitle('계좌별 자산 구성'),
                  _AccountsCard(a: a),
                  const SectionTitle('다음 달 투자 제안'),
                  _Suggestions(a: a, plans: widget.plans, onNavigate: widget.onNavigate),
                ]);
              },
            ),
          ],
        );
      },
    );
  }

  PortfolioAnalysis? _analysis() {
    final s = widget.store;
    final r = s?.report;
    if (s == null || r == null) return null;
    return analyzePortfolio(report: r, fx: s.data?.fx ?? const [], today: s.today(), targets: widget.plans?.settings?.targets);
  }
}

/// 화면 상단 기준일 한 줄: 시세 기준일 · 환율 기준일 · 오래됨/미확인
String asOfLine(PortfolioAnalysis a) {
  final p = a.priceAsOf;
  final parts = <String>[
    if (p.none) '시세로 평가하는 보유 자산 없음' else if (p.latest == null) '시세 기준일: 확인된 시세 없음' else '시세 기준일 ${ymdKo(p.latest!)}',
    for (final f in a.fx)
      if (f.date != null)
        '${f.currency} 환율 ${ymdKo(f.date!)}${f.stale ? '(오래됨)' : ''}'
      else if (f.estimated)
        '${f.currency} 환율 추정(마지막 거래 환율)'
      else
        '${f.currency} 환율 미확인',
    if (p.stale > 0) '가격 오래됨 ${p.stale}개',
    if (a.excluded.isNotEmpty) '평가 제외 ${a.excluded.length}개',
  ];
  return parts.join(' · ');
}

class _Overview extends StatelessWidget {
  const _Overview({required this.a});
  final PortfolioAnalysis a;

  @override
  Widget build(BuildContext context) {
    final r = a.report;
    final ret = r.cumulativeReturn;
    final cumPnl = r.cumulativePnlKrw;
    return ResponsiveGrid(minItemWidth: 165, children: [
      MetricCard(
        key: const Key('aTotal'),
        label: '전체 자산 평가액',
        value: krw(a.knownTotalKrw),
        emptyText: '데이터 없음',
        note: r.complete ? '평가액 + 현금(대시보드 총 금융자산과 같아요)' : '평가 제외 ${a.excluded.length}개는 빠진 금액이에요',
      ),
      MetricCard(
        key: const Key('aInvested'),
        label: '총 투자 원금',
        value: krw(r.investedKrw),
        emptyText: '데이터 없음',
        note: r.investedFromCostBasis ? '입금 기록이 없어 보유 원가로 표시' : '입금 − 출금 + 기초 잔고',
      ),
      MetricCard(
        key: const Key('aPnl'),
        label: '평가 손익(보유분)',
        value: signedKrw(r.unrealizedKrw),
        emptyText: '데이터 없음',
        note: '시세가 확인된 보유 자산의 평가액 − 원가',
      ),
      MetricCard(
        key: const Key('aReturn'),
        label: '누적 수익률(단순)',
        value: ret == null ? null : pct(ret),
        emptyText: '계산 불가',
        note: ret == null
            ? '모든 자산의 평가가 확인돼야 계산해요'
            : '누적 손익 ${signedKrw(cumPnl!)} ÷ 총 투자 원금(입출금 반영). 기간 수익률은 성과 분석에서',
      ),
      MetricCard(
        key: const Key('aCash'),
        label: '현금 보유액',
        value: krw(a.cashTotalKrw),
        emptyText: '—',
        note: '예수금 ${krw(r.cashKrw)} + 예금·현금성 ${krw(a.depositKrw)}',
      ),
    ]);
  }
}

/// 데이터 상태 안내: 평가 제외·오래된 가격·환율 추정/미확인. 문제가 없으면 표시하지 않는다
class _DataNotice extends StatelessWidget {
  const _DataNotice({required this.a});
  final PortfolioAnalysis a;

  @override
  Widget build(BuildContext context) {
    final lines = <String>[
      for (final h in a.excluded) '${h.asset.name}: ${h.status.label} — 평가액·비중 계산에서 제외(원가 ${krw(h.costKrw)})',
      for (final h in a.holdings.where((h) => h.priceStale)) '${h.asset.name}: 가격이 오래됐어요(${ymdKo(h.priceDate!)})',
      for (final f in a.fx.where((f) => f.stale)) '${f.currency} 환율이 오래됐어요(${ymdKo(f.date!)})',
      for (final f in a.fx.where((f) => f.estimated)) '${f.currency} 기준 환율이 없어 마지막 거래 환율로 추정했어요',
      for (final f in a.fx.where((f) => f.missing)) '${f.currency} 환율이 없어 원화로 평가하지 못했어요',
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        key: const Key('analysisDataNotice'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: Palette.goldSoft, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.info_outline, size: 18, color: Color(0xFF7A5E28)),
            SizedBox(width: 6),
            Text('확인이 필요한 데이터', style: TextStyle(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 6),
          for (final l in lines.take(8)) Text('· $l', style: const TextStyle(fontSize: 13)),
          if (lines.length > 8) Text('외 ${lines.length - 8}건', style: const TextStyle(fontSize: 12, color: Palette.muted)),
        ]),
      ),
    );
  }
}

/// 자산군 7개: 현재 비중 막대(한 축, 0~100%) + 목표 비중 표시(금색 눈금). 값·비중은 글자로도 함께 쓴다.
class _GroupChart extends StatelessWidget {
  const _GroupChart({required this.a, required this.targetsSaved});
  final PortfolioAnalysis a;
  final bool targetsSaved;

  @override
  Widget build(BuildContext context) {
    final rows = a.groups.where((g) => g.valueKrw > Decimal.zero || (g.targetWeight ?? Decimal.zero) > Decimal.zero || g.excludedCount > 0).toList();
    final excluded = a.groups.where((g) => g.excludedCount > 0).toList();
    return Card(
      key: const Key('groupChart'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 16, runSpacing: 6, children: [
            const _Legend(color: Palette.green700, label: '현재 비중(확인된 총액 기준)'),
            if (targetsSaved) const _Legend(color: Palette.gold, label: '목표 비중', tick: true),
          ]),
          const SizedBox(height: 12),
          for (final g in rows) _GroupRowView(g: g),
          const Divider(height: 24, color: Palette.line),
          Text(
            '합계 ${ratioPct(a.groups.fold(Decimal.zero, (s, g) => s + g.weight))} · 확인된 총액 ${krw(a.knownTotalKrw)}',
            key: const Key('groupSum'),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
          if (excluded.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '평가 제외: ${excluded.map((g) => '${g.group.label} ${g.excludedCount}개(원가 ${krw(g.excludedCostKrw)})').join(', ')} — 시세·환율이 없어 비중에 넣지 않았어요',
                key: const Key('groupExcluded'),
                style: const TextStyle(fontSize: 12, color: Color(0xFF7A5E28)),
              ),
            ),
          if (!targetsSaved)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('목표 비중이 저장되지 않아 목표와 비교하지 않아요(월간 투자 계획 > 투자 설정).',
                  key: Key('noTargets'), style: TextStyle(fontSize: 12, color: Palette.muted)),
            ),
        ]),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label, this.tick = false});
  final Color color;
  final String label;
  final bool tick;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: tick ? 3 : 12, height: 12, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.muted)),
      ]);
}

class _GroupRowView extends StatelessWidget {
  const _GroupRowView({required this.g});
  final GroupRow g;

  @override
  Widget build(BuildContext context) {
    final w = decimalToDouble(g.weight).clamp(0.0, 1.0);
    final t = g.targetWeight == null ? null : decimalToDouble(g.targetWeight!).clamp(0.0, 1.0);
    final gap = g.gap;
    final tip = [
      '${g.group.label}: ${krw(g.valueKrw)} · 현재 ${ratioPct(g.weight)}',
      if (g.targetWeight != null) '목표 ${ratioPct(g.targetWeight!)}',
      if (g.excludedCount > 0) '평가 제외 ${g.excludedCount}개',
    ].join(' · ');
    return Tooltip(
      message: tip,
      child: Padding(
        key: Key('group-${g.group.code}'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(g.group.label, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
            Text(ratioPct(g.weight), style: const TextStyle(fontWeight: FontWeight.w700)),
            if (g.targetWeight != null) Text(' / 목표 ${ratioPct(g.targetWeight!)}', style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
          ]),
          const SizedBox(height: 6),
          LayoutBuilder(builder: (context, c) {
            return SizedBox(
              height: 10,
              child: Stack(clipBehavior: Clip.none, children: [
                Container(decoration: BoxDecoration(color: Palette.green100, borderRadius: BorderRadius.circular(4))),
                if (w > 0)
                  Container(
                    width: (c.maxWidth * w).clamp(4.0, c.maxWidth),
                    decoration: BoxDecoration(color: Palette.green700, borderRadius: BorderRadius.circular(4)),
                  ),
                if (t != null)
                  Positioned(
                    left: (c.maxWidth * t - 1.5).clamp(0.0, c.maxWidth - 3),
                    top: -3,
                    child: Container(width: 3, height: 16, decoration: BoxDecoration(color: Palette.gold, borderRadius: BorderRadius.circular(1.5))),
                  ),
              ]),
            );
          }),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              [
                krw(g.valueKrw),
                if (gap != null && gap.abs() >= Decimal.parse('0.005'))
                  gap > Decimal.zero ? '목표보다 ${ratioPct(gap)}p 많아요' : '목표보다 ${ratioPct(-gap)}p 적어요',
                if (g.excludedCount > 0) '평가 제외 ${g.excludedCount}개',
              ].join(' · '),
              style: const TextStyle(fontSize: 11.5, color: Palette.muted),
            ),
          ),
        ]),
      ),
    );
  }
}

/// 자산별 성과. 넓은 화면은 표, 좁은 화면은 카드 목록. 평가 제외 자산은 값 대신 상태를 쓴다(임의 현재가 없음)
class _HoldingsTable extends StatelessWidget {
  const _HoldingsTable({required this.a, required this.accountName});
  final PortfolioAnalysis a;
  final String Function(String id) accountName;

  @override
  Widget build(BuildContext context) {
    final rows = a.holdings;
    if (rows.isEmpty) {
      return const NoticeCard(icon: Icons.inventory_2_outlined, title: '보유 중인 자산이 없어요', message: '현금만 있어요. 매수 거래를 입력하면 자산별 성과를 보여 드려요.');
    }
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < 760) {
        return Card(
          key: const Key('holdingsList'),
          child: Column(children: [
            for (final (i, h) in rows.indexed) ...[
              if (i > 0) const Divider(height: 1, color: Palette.line),
              _HoldingTile(h: h, accountName: accountName),
            ],
          ]),
        );
      }
      const head = TextStyle(fontSize: 12, color: Palette.muted, fontWeight: FontWeight.w600);
      Widget cell(Widget w, {int flex = 2, bool right = true}) =>
          Expanded(flex: flex, child: Align(alignment: right ? Alignment.centerRight : Alignment.centerLeft, child: w));
      return Card(
        key: const Key('holdingsTable'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                cell(const Text('자산', style: head), flex: 4, right: false),
                cell(const Text('보유 수량', style: head)),
                cell(const Text('평균 매입 단가', style: head), flex: 3),
                cell(const Text('평가 금액', style: head), flex: 3),
                cell(const Text('평가 손익', style: head), flex: 3),
                cell(const Text('수익률', style: head)),
                cell(const Text('비중', style: head)),
              ]),
            ),
            for (final h in rows) ...[
              const Divider(height: 1, color: Palette.line),
              Padding(
                key: Key('holding-${h.asset.id}'),
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(children: [
                  cell(_AssetName(h: h, accounts: h.accountIds.map(accountName).join(', ')), flex: 4, right: false),
                  cell(Text(qty(h.quantity))),
                  cell(Text(h.avgPriceLocal == null ? '—' : money(h.avgPriceLocal!, h.asset.currency)), flex: 3),
                  cell(h.valueKrw == null ? _StatusChip(h.status) : Text(krw(h.valueKrw!), style: const TextStyle(fontWeight: FontWeight.w700)), flex: 3),
                  cell(_Pnl(h.pnlKrw), flex: 3),
                  cell(h.returnRatio == null ? const Text('—') : Text(pct(h.returnRatio!), style: TextStyle(color: pnlColor(h.returnRatio!)))),
                  cell(Text(h.weight == null ? '—' : ratioPct(h.weight!))),
                ]),
              ),
            ],
          ]),
        ),
      );
    });
  }
}

class _AssetName extends StatelessWidget {
  const _AssetName({required this.h, required this.accounts});
  final HoldingRow h;

  /// 보유 계좌 이름(쉼표 구분)
  final String accounts;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(h.asset.name, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
        Text(
          [
            h.group.label,
            if (accounts.isNotEmpty) accounts,
            if (h.priceDate != null) '시세 ${ymdKo(h.priceDate!)}${h.priceStale ? '(오래됨)' : ''}',
            if (h.status == ValueStatus.principal) '원금 기준',
            if (h.fxEstimated) '환율 추정',
          ].join(' · '),
          style: TextStyle(fontSize: 11.5, color: h.priceStale || h.fxEstimated ? const Color(0xFF7A5E28) : Palette.muted),
          overflow: TextOverflow.ellipsis,
        ),
      ]);
}

class _HoldingTile extends StatelessWidget {
  const _HoldingTile({required this.h, required this.accountName});
  final HoldingRow h;
  final String Function(String id) accountName;
  @override
  Widget build(BuildContext context) => Padding(
        key: Key('holding-${h.asset.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _AssetName(h: h, accounts: h.accountIds.map(accountName).join(', '))),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              h.valueKrw == null ? _StatusChip(h.status) : Text(krw(h.valueKrw!), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Row(mainAxisSize: MainAxisSize.min, children: [
                _Pnl(h.pnlKrw, small: true),
                if (h.returnRatio != null) Text(' (${pct(h.returnRatio!)})', style: TextStyle(fontSize: 12, color: pnlColor(h.returnRatio!))),
              ]),
            ]),
          ]),
          const SizedBox(height: 6),
          Text(
            '보유 ${qty(h.quantity)} · 평균 ${h.avgPriceLocal == null ? '—' : money(h.avgPriceLocal!, h.asset.currency)} · 비중 ${h.weight == null ? '—' : ratioPct(h.weight!)}',
            style: const TextStyle(fontSize: 12, color: Palette.muted),
          ),
        ]),
      );
}

class _Pnl extends StatelessWidget {
  const _Pnl(this.v, {this.small = false});
  final Decimal? v;
  final bool small;
  @override
  Widget build(BuildContext context) => v == null
      ? Text('—', style: TextStyle(fontSize: small ? 12 : null, color: Palette.muted))
      : Text(signedKrw(v!), style: TextStyle(fontSize: small ? 12 : null, color: pnlColor(v!)));
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status);
  final ValueStatus status;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: Palette.goldSoft, borderRadius: BorderRadius.circular(6)),
        child: Text(status.label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF7A5E28))),
      );
}

/// 다음 달 제안: 월간 투자 계획과 같은 배분 결과(PlanStore.allocation)를 근거와 함께 보여 준다. 저장·거래 없음
class _Suggestions extends StatelessWidget {
  const _Suggestions({required this.a, required this.plans, required this.onNavigate});
  final PortfolioAnalysis a;
  final PlanStore? plans;
  final void Function(Menu) onNavigate;

  Widget _toPlan(String text) => TextButton(onPressed: () => onNavigate(Menu.plan), child: Text(text));

  @override
  Widget build(BuildContext context) {
    final p = plans;
    if (p == null) return const SizedBox.shrink();
    if (p.settings == null && p.error != null && !p.loading) {
      return NoticeCard(
        key: const Key('suggestLoadError'),
        icon: Icons.error_outline,
        title: '투자 설정을 불러오지 못해 제안을 만들지 않았어요',
        message: p.error!.message,
        action: TextButton(onPressed: p.load, child: const Text('다시 시도')),
      );
    }
    if (p.settings == null) {
      return const SizedBox(
        key: Key('suggestLoading'),
        height: 120,
        child: Center(child: CircularProgressIndicator(color: Palette.green700)),
      );
    }
    final st = p.settings!;
    final missing = [
      if (st.budget == null) '월 투자 예산',
      if (st.targets == null) '목표 자산 비중',
      if (st.risk == null) '위험 관리',
    ];
    final head = <Widget>[BudgetSummary(store: p), const SizedBox(height: 12)];
    if (missing.isNotEmpty) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ...head,
        NoticeCard(
          key: const Key('suggestMissing'),
          icon: Icons.tune,
          title: '제안에 필요한 설정이 부족해요',
          message: '${missing.join(', ')}이(가) 저장되지 않아 제안을 만들지 않았어요(값을 가정하지 않아요).',
          action: _toPlan('월간 투자 계획 > 투자 설정으로'),
        ),
      ]);
    }
    final r = p.allocation()!;
    if (!r.ok) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ...head,
        NoticeCard(
          key: const Key('suggestBlocked'),
          icon: Icons.rule,
          title: '설정을 확인해야 제안을 만들 수 있어요',
          message: r.issues.where((i) => i.blocking).map((i) => i.message).toSet().join('\n'),
          action: _toPlan('투자 설정 확인'),
        ),
      ]);
    }
    final set = buildSuggestions(r: r, risk: st.risk!, salary: st.salary, analysis: a);
    final warnings = r.issues.where((i) => !i.blocking).map((i) => i.message).toSet().toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ...head,
      Text('${p.planMonth.year}년 ${p.planMonth.month}월 제안 · 월간 투자 계획과 같은 계산이에요',
          key: const Key('suggestHeader'), style: const TextStyle(fontSize: 13, color: Palette.muted)),
      const SizedBox(height: 10),
      ResponsiveGrid(minItemWidth: 165, children: [
        MetricCard(key: const Key('sBudget'), label: '월 투자 예산', value: krw(set.budget), emptyText: '미설정'),
        MetricCard(key: const Key('sBuy'), label: '매수·확대 제안 합계', value: krw(set.buyTotal), emptyText: '—'),
        MetricCard(key: const Key('sCash'), label: '현금으로 남기기', value: krw(set.cashReserve), emptyText: '—', note: '매수 + 현금 = 월 예산'),
        MetricCard(
          key: const Key('sReduce'),
          label: '감축 검토 금액',
          value: krw(set.reduceReviewTotal),
          emptyText: '—',
          note: '예산과 별개 · 자동 매도 아님',
        ),
      ]),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('계산 기준', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            for (final c in set.context) Text('· $c', style: const TextStyle(fontSize: 12.5)),
            for (final (i, w) in warnings.indexed) Text('· $w', key: Key('suggestWarning-$i'), style: const TextStyle(fontSize: 12.5, color: Color(0xFF7A5E28))),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      if (set.items.isEmpty)
        const NoticeCard(icon: Icons.inbox_outlined, title: '이번 달 제안이 없어요', message: '보유 자산과 목표가 맞춰져 있거나 투자할 종목이 없어요.')
      else
        Card(
          key: const Key('suggestList'),
          child: Column(children: [
            for (final (i, s) in set.items.indexed) ...[
              if (i > 0) const Divider(height: 1, color: Palette.line),
              _SuggestionTile(s: s),
            ],
          ]),
        ),
      const SizedBox(height: 12),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.info_outline, size: 16, color: Palette.muted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '정보 제공용 제안이에요. 앱은 거래를 실행하거나 기록하지 않아요. 계획으로 저장·승인하려면 월간 투자 계획에서 진행하세요.',
            key: const Key('suggestDisclaimer'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ]),
      Align(alignment: Alignment.centerLeft, child: _toPlan('월간 투자 계획으로')),
    ]);
  }
}

class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({required this.s});
  final Suggestion s;

  (Color, Color, IconData) get _style => switch (s.kind) {
        SuggestionKind.buy => (Palette.green100, Palette.green800, Icons.add_circle_outline),
        SuggestionKind.cash => (const Color(0xFFE8EEF0), const Color(0xFF2E4A55), Icons.savings_outlined),
        SuggestionKind.reduce => (Palette.goldSoft, const Color(0xFF7A5E28), Icons.remove_circle_outline),
        SuggestionKind.maintain => (const Color(0xFFF0F0EC), Palette.ink, Icons.pause_circle_outline),
        SuggestionKind.watch => (const Color(0xFFF0F0EC), Palette.muted, Icons.visibility_outlined),
        SuggestionKind.holdOff => (const Color(0xFFF0F0EC), Palette.muted, Icons.help_outline),
      };

  @override
  Widget build(BuildContext context) {
    final (bg, fg, icon) = _style;
    return Padding(
      key: Key('suggest-${s.kind.name}-${s.assetId ?? 'cash'}'),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 4),
              Text(s.kind.label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg)),
            ]),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(s.title, style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
          if (s.amountKrw > Decimal.zero) Text(krw(s.amountKrw), style: const TextStyle(fontWeight: FontWeight.w800)),
        ]),
        const SizedBox(height: 8),
        for (final r in s.reasons) Text('· $r', style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
      ]),
    );
  }
}

/// 계좌별 자산 구성: 현금 + 확인된 평가액 = 계좌 합계(대시보드 계좌별 현황과 같은 계산), 총액 대비 비중
class _AccountsCard extends StatelessWidget {
  const _AccountsCard({required this.a});
  final PortfolioAnalysis a;

  @override
  Widget build(BuildContext context) {
    if (a.accounts.isEmpty) {
      return const NoticeCard(icon: Icons.account_balance_outlined, title: '등록한 계좌가 없어요', message: '포트폴리오 > 계좌에서 등록해 주세요.');
    }
    return Card(
      key: const Key('accountsCard'),
      child: Column(children: [
        for (final (i, r) in a.accounts.indexed) ...[
          if (i > 0) const Divider(height: 1, color: Palette.line),
          Padding(
            key: Key('acct-${r.account.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(r.account.isActive ? r.account.name : '${r.account.name}(사용 안 함)',
                      style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                  Text(
                    [
                      '${r.account.institution} · ${r.account.type.label}',
                      '현금 ${r.cashKrw == null ? '환율 미확인' : krw(r.cashKrw!)}',
                      '보유 ${r.holdingCount}개 ${krw(r.positionsValueKrw)}',
                      if (r.unknownCount > 0) '평가 미확인 ${r.unknownCount}개',
                    ].join(' · '),
                    style: TextStyle(fontSize: 12, color: r.unknownCount > 0 || r.cashKrw == null ? const Color(0xFF7A5E28) : Palette.muted),
                  ),
                ]),
              ),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(r.totalKrw == null ? '일부 미확인' : krw(r.totalKrw!), style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(r.weight == null ? '—' : ratioPct(r.weight!), style: const TextStyle(fontSize: 12, color: Palette.muted)),
              ]),
            ]),
          ),
        ],
      ]),
    );
  }
}
