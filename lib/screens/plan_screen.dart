import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/plan_store.dart';
import '../data/planning_api.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import '../widgets/value_chart.dart' show ChartColors;
import 'forms.dart';
import 'invest_settings.dart';

/// 월간 투자 계획(Phase 7-2): 이번 계획 · 투자 설정 · 지난 계획
/// 제안은 참고용이다. 승인·실행 기록은 거래 내역을 만들거나 바꾸지 않는다.
class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, required this.portfolio, required this.plans});
  final PortfolioStore? portfolio;
  final PlanStore? plans;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

enum _Section { plan, settings, history }

class _PlanScreenState extends State<PlanScreen> {
  _Section _section = _Section.plan;

  @override
  void initState() {
    super.initState();
    final p = widget.plans;
    if (p != null && p.isConfigured && p.settings == null && !p.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) => p.load());
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '월간 투자 계획',
        subtitle: '규칙에 따라 계산한 제안이에요. 실제 매매는 직접 하고, 승인·실행 기록은 거래 내역을 바꾸지 않아요',
        children: [
          StoreView(
            store: widget.portfolio,
            builder: (context, portfolio) {
              final s = widget.plans!;
              return ListenableBuilder(
                listenable: s,
                builder: (context, _) {
                  if (s.settings == null && s.loading) {
                    return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(color: Palette.green700)));
                  }
                  if (s.settings == null && s.error != null) {
                    return NoticeCard(
                      key: const Key('planLoadError'),
                      icon: Icons.error_outline,
                      title: '투자 설정을 불러오지 못했어요',
                      message: s.error!.message,
                      action: TextButton(onPressed: s.load, child: const Text('다시 시도')),
                    );
                  }
                  if (s.settings == null) return const SizedBox.shrink();
                  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SegmentedButton<_Section>(
                        segments: const [
                          ButtonSegment(value: _Section.plan, label: Text('이번 계획'), icon: Icon(Icons.event_note_outlined)),
                          ButtonSegment(value: _Section.settings, label: Text('투자 설정'), icon: Icon(Icons.tune)),
                          ButtonSegment(value: _Section.history, label: Text('지난 계획'), icon: Icon(Icons.history)),
                        ],
                        selected: {_section},
                        showSelectedIcon: false,
                        onSelectionChanged: (v) => setState(() => _section = v.first),
                      ),
                    ),
                    const SizedBox(height: 16),
                    switch (_section) {
                      _Section.plan => _PlanView(store: s, goSettings: () => setState(() => _section = _Section.settings)),
                      _Section.settings => InvestSettingsView(store: s),
                      _Section.history => _HistoryView(store: s),
                    },
                  ]);
                },
              );
            },
          ),
        ],
      );
}

String _monthKo(DateTime m) => '${m.year}년 ${m.month}월';

class _PlanView extends StatelessWidget {
  const _PlanView({required this.store, required this.goSettings});
  final PlanStore store;
  final VoidCallback goSettings;

  @override
  Widget build(BuildContext context) {
    final st = store.settings!;
    final missing = [
      if (st.budget == null) '월 투자 예산',
      if (st.targets == null) '목표 자산 비중',
      if (st.risk == null) '위험 관리',
    ];
    if (missing.isNotEmpty) {
      return NoticeCard(
        key: const Key('settingsMissing'),
        icon: Icons.tune,
        title: '투자 설정이 필요해요',
        message: '${missing.join(', ')}이(가) 아직 저장되지 않았어요(미설정). 저장하면 ${_monthKo(store.planMonth)} 계획을 계산할 수 있어요.',
        action: TextButton(onPressed: goSettings, child: const Text('투자 설정으로')),
      );
    }
    final r = store.allocation()!;
    final plan = store.activePlan;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('${_monthKo(store.planMonth)} 계획 · 월 예산 ${krw(st.budget!)} (${_monthKo(st.budgetFrom!)}부터 적용)',
          key: const Key('planHeader'), style: const TextStyle(fontSize: 13, color: Palette.muted)),
      const SizedBox(height: 12),
      ResponsiveGrid(minItemWidth: 200, children: [
        MetricCard(key: const Key('pBudget'), label: '이번 달 투자 가능 예산', value: krw(r.budget), emptyText: '미설정'),
        MetricCard(
          key: const Key('pBuy'),
          label: '매수 제안 합계',
          value: krw(plan?.buyTotal ?? r.buyTotal),
          emptyText: '—',
          note: plan == null ? '현재 기준 계산' : '저장된 계획(${plan.status.label})',
        ),
        MetricCard(
          key: const Key('pReserve'),
          label: '현금 유보',
          value: krw(plan?.cashReserve ?? r.cashReserve),
          emptyText: '—',
          note: '예산 중 현금으로 남기는 돈(내림 잔액 포함)',
        ),
        MetricCard(
          key: const Key('pPost'),
          label: '투자 후 예상 총액',
          value: krw(r.postTotal),
          emptyText: '—',
          note: r.unknownCount > 0 ? '미확인 자산 ${r.unknownCount}개 제외' : '현재 평가액 + 현금 + 예산',
        ),
      ]),
      if (r.issues.isNotEmpty) ...[const SizedBox(height: 12), _Issues(issues: r.issues)],
      const SectionTitle('자산군별 현재 · 목표 · 투자 후'),
      _GroupTable(result: r),
      SectionTitle(plan == null ? '종목별 제안(현재 기준 계산)' : '종목별 계획'),
      if (plan == null) _AllocAssetTable(result: r) else _PlanItemsTable(store: store, plan: plan),
      const SizedBox(height: 12),
      _PlanActions(store: store, plan: plan, result: r),
    ]);
  }
}

class _Issues extends StatelessWidget {
  const _Issues({required this.issues});
  final List<AllocIssue> issues;
  @override
  Widget build(BuildContext context) {
    final seen = <String>{};
    return Card(
      key: const Key('allocIssues'),
      color: Palette.goldSoft,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final i in issues)
            if (seen.add(i.message))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(i.blocking ? Icons.block : Icons.info_outline, size: 16, color: i.blocking ? const Color(0xFFB3261E) : const Color(0xFF7A5E28)),
                  const SizedBox(width: 6),
                  Expanded(child: Text(i.message, style: const TextStyle(fontSize: 12.5))),
                ]),
              ),
        ]),
      ),
    );
  }
}

/// 비중 막대: 회색 = 현재, 녹색 = 투자 후, 골드 눈금 = 목표
class _WeightBar extends StatelessWidget {
  const _WeightBar({required this.current, required this.post, required this.target});
  final Decimal current, post, target;
  @override
  Widget build(BuildContext context) {
    double f(Decimal v) => double.parse((v > Decimal.one ? Decimal.one : v).toStringAsFixed(4));
    return SizedBox(
      width: 160,
      height: 18,
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        return Stack(children: [
          Positioned(left: 0, top: 3, child: Container(width: w * f(current), height: 5, decoration: BoxDecoration(color: const Color(0xFFB9C1BC), borderRadius: BorderRadius.circular(3)))),
          Positioned(left: 0, top: 10, child: Container(width: w * f(post), height: 5, decoration: BoxDecoration(color: ChartColors.value, borderRadius: BorderRadius.circular(3)))),
          Positioned(left: (w * f(target) - 1).clamp(0, w - 2), top: 0, child: Container(width: 2, height: 18, color: ChartColors.invested)),
        ]);
      }),
    );
  }
}

const _na = Text('미확인', style: TextStyle(color: Palette.muted));
Widget _won(Decimal? v, {bool signed = false}) => v == null ? _na : Text(signed ? signedKrw(v) : krw(v));

class _GroupTable extends StatelessWidget {
  const _GroupTable({required this.result});
  final AllocationResult result;
  @override
  Widget build(BuildContext context) {
    final rows = result.groups.values.where((g) => g.targetWeight > Decimal.zero || g.currentKrw > Decimal.zero || g.unknownCount > 0).toList();
    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            key: const Key('groupTable'),
            headingTextStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Palette.muted),
            dataTextStyle: const TextStyle(fontSize: 13, color: Palette.ink),
            columnSpacing: 18,
            columns: const [
              DataColumn(label: Text('자산군')),
              DataColumn(label: Text('현재'), numeric: true),
              DataColumn(label: Text('목표'), numeric: true),
              DataColumn(label: Text('부족(+)·초과(−)'), numeric: true),
              DataColumn(label: Text('매수 제안'), numeric: true),
              DataColumn(label: Text('투자 후'), numeric: true),
              DataColumn(label: Text('현재 · 투자 후 · 목표')),
            ],
            rows: [
              for (final g in rows)
                DataRow(cells: [
                  DataCell(Text('${g.group.label}${g.unknownCount > 0 ? ' (미확인 ${g.unknownCount})' : ''}')),
                  DataCell(Text('${krw(g.currentKrw)} · ${ratioPct(g.currentWeight)}')),
                  DataCell(Text('${ratioPct(g.targetWeight)}${g.maxWeight == null ? '' : ' (최대 ${ratioPct(g.maxWeight!)})'}')),
                  DataCell(Text(
                    signedKrw(g.targetKrw - g.currentKrw),
                    style: TextStyle(color: g.excessKrw > Decimal.zero ? const Color(0xFF7A5E28) : Palette.ink),
                  )),
                  DataCell(Text(g.buyKrw > Decimal.zero ? krw(g.buyKrw) : '—')),
                  DataCell(Text(ratioPct(g.postWeight))),
                  DataCell(_WeightBar(current: g.currentWeight, post: g.postWeight, target: g.targetWeight)),
                ]),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Wrap(spacing: 14, runSpacing: 4, children: [
            _Legend(color: Color(0xFFB9C1BC), label: '현재 비중'),
            _Legend(color: ChartColors.value, label: '투자 후 비중'),
            _Legend(color: ChartColors.invested, label: '목표', tick: true),
            Text('목표보다 많은 자산군은 팔지 않고 그대로 두며, 감축 검토 금액만 보여 드려요.', style: TextStyle(fontSize: 11.5, color: Palette.muted)),
          ]),
        ),
      ]),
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
        Container(width: tick ? 2 : 14, height: tick ? 12 : 5, color: color),
        const SizedBox(width: 5),
        Text(label, style: const TextStyle(fontSize: 11.5, color: Palette.ink)),
      ]);
}

class _AllocAssetTable extends StatelessWidget {
  const _AllocAssetTable({required this.result});
  final AllocationResult result;
  @override
  Widget build(BuildContext context) {
    if (result.assets.isEmpty) {
      return const NoticeCard(icon: Icons.inventory_2_outlined, title: '보유·후보 종목이 없어요', message: '자산을 등록하고 목표를 정하면 종목별 제안이 나와요.');
    }
    return Card(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          key: const Key('allocAssets'),
          headingTextStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Palette.muted),
          dataTextStyle: const TextStyle(fontSize: 13, color: Palette.ink),
          columnSpacing: 18,
          columns: const [
            DataColumn(label: Text('종목')),
            DataColumn(label: Text('제안')),
            DataColumn(label: Text('현재'), numeric: true),
            DataColumn(label: Text('목표'), numeric: true),
            DataColumn(label: Text('매수 제안'), numeric: true),
            DataColumn(label: Text('감축 검토'), numeric: true),
            DataColumn(label: Text('유지'), numeric: true),
            DataColumn(label: Text('투자 후'), numeric: true),
            DataColumn(label: Text('참고')),
          ],
          rows: [
            for (final a in result.assets)
              DataRow(cells: [
                DataCell(Text(a.asset.name)),
                DataCell(_ActionChip(a.action)),
                DataCell(_won(a.currentKrw)),
                DataCell(Text(a.targetWeight == null ? '—' : '${ratioPct(a.targetWeight!)}${a.manualTarget ? ' (직접)' : ''}')),
                DataCell(Text(a.buyKrw > Decimal.zero ? '${krw(a.buyKrw)}${a.units == null ? '' : ' (${qty(a.units!)})'}' : '—')),
                DataCell(Text(a.reduceReviewKrw > Decimal.zero ? krw(a.reduceReviewKrw) : '—')),
                DataCell(_won(a.holdKrw)),
                DataCell(a.postWeight == null ? _na : Text(ratioPct(a.postWeight!))),
                DataCell(Text(a.note ?? (a.input.priceStale ? '가격 오래됨' : ''), style: const TextStyle(fontSize: 12, color: Palette.muted))),
              ]),
          ],
        ),
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip(this.action);
  final PlanAction action;
  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (action) {
      PlanAction.increase || PlanAction.newEntry => (Palette.green100, Palette.green700),
      PlanAction.reduce => (Palette.goldSoft, const Color(0xFF7A5E28)),
      PlanAction.holdOff => (const Color(0xFFEDEDE8), Palette.muted),
      PlanAction.maintain => (const Color(0xFFF1F3F2), Palette.ink),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(action.label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: fg)),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status);
  final PlanStatus status;
  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (status) {
      PlanStatus.approved => (Palette.green100, Palette.green700),
      PlanStatus.executed => (Palette.green700, Colors.white),
      PlanStatus.cancelled => (const Color(0xFFEDEDE8), Palette.muted),
      _ => (Palette.goldSoft, const Color(0xFF7A5E28)),
    };
    return Container(
      key: Key('status-${status.name}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(status.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
    );
  }
}

class _PlanItemsTable extends StatelessWidget {
  const _PlanItemsTable({required this.store, required this.plan});
  final PlanStore store;
  final MonthlyPlan plan;
  @override
  Widget build(BuildContext context) => Card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Row(children: [
              _StatusChip(plan.status),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  plan.approvedAt == null ? '만든 시각 ${plan.createdAt == null ? '—' : ymdKo(plan.createdAt!.toLocal())}' : '승인 ${ymdKo(plan.approvedAt!.toLocal())}',
                  style: const TextStyle(fontSize: 12, color: Palette.muted),
                ),
              ),
            ]),
          ),
          _ItemsTable(store: store, plan: plan),
          if (plan.execution != null) _ExecutionView(store: store, plan: plan),
        ]),
      );
}

class _ItemsTable extends StatelessWidget {
  const _ItemsTable({required this.store, required this.plan});
  final PlanStore store;
  final MonthlyPlan plan;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          key: Key('planItems-${plan.id}'),
          headingTextStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Palette.muted),
          dataTextStyle: const TextStyle(fontSize: 13, color: Palette.ink),
          columnSpacing: 18,
          columns: const [
            DataColumn(label: Text('종목')),
            DataColumn(label: Text('행동')),
            DataColumn(label: Text('현재 비중'), numeric: true),
            DataColumn(label: Text('목표'), numeric: true),
            DataColumn(label: Text('매수 금액'), numeric: true),
            DataColumn(label: Text('감축 검토'), numeric: true),
            DataColumn(label: Text('투자 후'), numeric: true),
            DataColumn(label: Text('메모')),
          ],
          rows: [
            for (final i in plan.items)
              DataRow(cells: [
                DataCell(Text(store.portfolio.asset(i.assetId)?.name ?? '삭제된 자산')),
                DataCell(_ActionChip(i.action)),
                DataCell(Text(i.currentWeight == null ? '—' : ratioPct(i.currentWeight!))),
                DataCell(Text(i.recommendedWeight == null ? '—' : ratioPct(i.recommendedWeight!))),
                DataCell(Text(
                  i.amount > Decimal.zero ? krw(i.amount) : '—',
                  style: TextStyle(fontWeight: i.approved != null && i.approved != i.recommended ? FontWeight.w700 : FontWeight.normal),
                )),
                DataCell(Text(plan.reduceReview(i.assetId) > Decimal.zero ? krw(plan.reduceReview(i.assetId)) : '—')),
                DataCell(Text(i.postWeight == null ? '—' : ratioPct(i.postWeight!))),
                DataCell(Text(
                  [if (i.approved != null && i.approved != i.recommended) '제안 ${krw(i.recommended)}에서 수정', if (i.note != null) i.note!].join(' · '),
                  style: const TextStyle(fontSize: 12, color: Palette.muted),
                )),
              ]),
          ],
        ),
      );
}

class _ExecutionView extends StatelessWidget {
  const _ExecutionView({required this.store, required this.plan});
  final PlanStore store;
  final MonthlyPlan plan;
  @override
  Widget build(BuildContext context) {
    final e = plan.execution!;
    final items = (e['items'] as List? ?? const []).whereType<Map>();
    return Container(
      key: const Key('executionRecord'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Palette.paper, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('실행 기록 · ${e['executed_on'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
        for (final i in items)
          Text('${store.portfolio.asset('${i['asset_id']}')?.name ?? '자산'}: ${krw(Decimal.parse('${i['amount']}'))}${i['memo'] == null ? '' : ' — ${i['memo']}'}',
              style: const TextStyle(fontSize: 12.5)),
        if (e['memo'] != null) Text('메모: ${e['memo']}', style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
        const Text('실행 기록은 계획에만 남아요. 거래 내역은 "투자 내역"에서 직접 입력해 주세요.', style: TextStyle(fontSize: 11.5, color: Palette.muted)),
      ]),
    );
  }
}

class _PlanActions extends StatelessWidget {
  const _PlanActions({required this.store, required this.plan, required this.result});
  final PlanStore store;
  final MonthlyPlan? plan;
  final AllocationResult result;

  Future<void> _run(BuildContext context, Future<String?> Function() op, {String ok = '저장했어요.'}) async {
    final err = await op();
    if (context.mounted) showResult(context, err, ok: ok);
  }

  @override
  Widget build(BuildContext context) {
    final p = plan;
    final buttons = <Widget>[];
    final primary = FilledButton.styleFrom(backgroundColor: Palette.green800);
    if (p == null) {
      buttons.add(FilledButton.icon(
        key: const Key('createPlan'),
        style: primary,
        onPressed: result.ok ? () => _run(context, store.createOrRegenerate, ok: '계획 초안을 만들었어요.') : null,
        icon: const Icon(Icons.add_task),
        label: const Text('계획 초안 만들기'),
      ));
    } else if (p.editable) {
      buttons.addAll([
        OutlinedButton.icon(key: const Key('editPlan'), onPressed: () => _edit(context, p), icon: const Icon(Icons.edit_outlined), label: const Text('금액·행동 수정')),
        OutlinedButton.icon(
          key: const Key('regeneratePlan'),
          onPressed: result.ok
              ? () async {
                  if (await confirm(context, '다시 계산', '현재 설정·시세로 초안을 다시 계산해요. 직접 고친 금액은 사라져요.', okText: '다시 계산')) {
                    if (context.mounted) await _run(context, store.createOrRegenerate, ok: '다시 계산했어요.');
                  }
                }
              : null,
          icon: const Icon(Icons.refresh),
          label: const Text('다시 계산'),
        ),
        FilledButton.icon(
          key: const Key('approvePlan'),
          style: primary,
          onPressed: () async {
            if (await confirm(context, '계획 승인', '승인하면 금액을 더 고칠 수 없어요. 승인해도 매매나 거래 내역은 자동으로 생기지 않아요.', okText: '승인')) {
              if (context.mounted) await _run(context, () => store.mutate((a) => a.approve(p.id)), ok: '승인했어요.');
            }
          },
          icon: const Icon(Icons.check),
          label: const Text('승인'),
        ),
      ]);
    } else if (p.dbStatus == 'approved') {
      buttons.add(FilledButton.icon(
        key: const Key('recordExecution'),
        style: primary,
        onPressed: () => _execute(context, p),
        icon: const Icon(Icons.fact_check_outlined),
        label: const Text('실행 기록 남기기'),
      ));
    }
    if (p != null && (p.dbStatus == 'draft' || p.dbStatus == 'approved')) {
      buttons.add(TextButton(
        key: const Key('cancelPlan'),
        onPressed: () async {
          if (await confirm(context, '계획 취소', '계획을 취소해요. 기록은 지난 계획에 남고, 이 달 계획을 새로 만들 수 있어요.', okText: '계획 취소')) {
            if (context.mounted) await _run(context, () => store.mutate((a) => a.cancel(p.id)), ok: '취소했어요.');
          }
        },
        child: const Text('계획 취소'),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: buttons),
      const SizedBox(height: 8),
      const Text(
        '계산 방식: 예산에서 현금 확보분(최소 현금 비중 우선)을 남기고, 목표보다 부족한 자산군에 부족한 만큼 비율대로 나눠요. '
        '자산군·종목 최대 비중을 넘지 않고, 1주(코인은 최소 단위)로 내림한 나머지는 현금으로 남겨요. 목표보다 많은 자산은 자동으로 팔지 않아요.',
        style: TextStyle(fontSize: 11.5, color: Palette.muted),
      ),
    ]);
  }

  Future<void> _edit(BuildContext context, MonthlyPlan p) => showDialog(
        context: context,
        builder: (_) => _EditPlanDialog(store: store, plan: p),
      );

  Future<void> _execute(BuildContext context, MonthlyPlan p) => showDialog(
        context: context,
        builder: (_) => _ExecutionDialog(store: store, plan: p),
      );
}

class _EditPlanDialog extends StatefulWidget {
  const _EditPlanDialog({required this.store, required this.plan});
  final PlanStore store;
  final MonthlyPlan plan;
  @override
  State<_EditPlanDialog> createState() => _EditPlanDialogState();
}

class _EditPlanDialogState extends State<_EditPlanDialog> {
  final _form = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _amount = {
    for (final i in widget.plan.items) i.assetId: TextEditingController(text: i.amount.toString()),
  };
  late final Map<String, PlanAction> _action = {for (final i in widget.plan.items) i.assetId: i.action};
  bool _saving = false;

  @override
  void dispose() {
    for (final c in _amount.values) {
      c.dispose();
    }
    super.dispose();
  }

  Decimal get _sum => _amount.values.fold(Decimal.zero, (s, c) => s + (Decimal.tryParse(c.text.replaceAll(',', '').trim()) ?? Decimal.zero));

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    final items = [
      for (final i in widget.plan.items)
        i.copyWith(action: _action[i.assetId], approved: Decimal.parse(_amount[i.assetId]!.text.replaceAll(',', '').trim())),
    ];
    final err = await widget.store.saveEdits(widget.plan, items);
    if (!mounted) return;
    setState(() => _saving = false);
    if (err == null) Navigator.pop(context);
    showResult(context, err);
  }

  @override
  Widget build(BuildContext context) {
    final reserve = widget.plan.budget - _sum;
    return FormDialog(
      title: '계획 수정',
      form: _form,
      saving: _saving,
      onSave: _save,
      children: [
        Text('월 예산 ${krw(widget.plan.budget)} · 매수 합계 ${krw(_sum)} · 현금 유보 ${reserve < Decimal.zero ? '예산 초과' : krw(reserve)}',
            key: const Key('editSummary'),
            style: TextStyle(fontSize: 12.5, color: reserve < Decimal.zero ? const Color(0xFFB3261E) : Palette.muted)),
        for (final i in widget.plan.items)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              flex: 3,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(widget.store.portfolio.asset(i.assetId)?.name ?? '자산', overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: DropdownButtonFormField<PlanAction>(
                initialValue: _action[i.assetId],
                isExpanded: true,
                decoration: deco('행동'),
                items: [for (final a in PlanAction.values) DropdownMenuItem(value: a, child: Text(a.label, overflow: TextOverflow.ellipsis))],
                onChanged: (v) => setState(() => _action[i.assetId] = v ?? _action[i.assetId]!),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: TextFormField(
                key: Key('editAmount-${i.assetId}'),
                controller: _amount[i.assetId],
                keyboardType: TextInputType.number,
                decoration: deco('매수 금액(원)'),
                validator: (v) => RegExp(r'^\d{1,15}$').hasMatch((v ?? '').replaceAll(',', '').trim()) ? null : '원 단위 숫자',
                onChanged: (_) => setState(() {}),
              ),
            ),
          ]),
        const Text('감축 검토는 실제로 팔지 않아요. 매도는 직접 하고 투자 내역에 기록해 주세요. 매수 금액 합계는 월 예산을 넘을 수 없어요.',
            style: TextStyle(fontSize: 11.5, color: Palette.muted)),
      ],
    );
  }
}

class _ExecutionDialog extends StatefulWidget {
  const _ExecutionDialog({required this.store, required this.plan});
  final PlanStore store;
  final MonthlyPlan plan;
  @override
  State<_ExecutionDialog> createState() => _ExecutionDialogState();
}

class _ExecutionDialogState extends State<_ExecutionDialog> {
  final _form = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _amount = {
    for (final i in widget.plan.items.where((i) => i.amount > Decimal.zero)) i.assetId: TextEditingController(text: i.amount.toString()),
  };
  final _memo = TextEditingController();
  late DateTime _on = widget.store.today();
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [..._amount.values, _memo]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    final amounts = {for (final e in _amount.entries) e.key: Decimal.parse(e.value.text.replaceAll(',', '').trim())};
    final memo = _memo.text.trim().isEmpty ? null : _memo.text.trim();
    final err = await widget.store.mutate((a) => a.recordExecution(widget.plan.id, on: _on, amounts: amounts, memo: memo));
    if (!mounted) return;
    setState(() => _saving = false);
    if (err == null) Navigator.pop(context);
    showResult(context, err, ok: '실행 기록을 남겼어요.');
  }

  @override
  Widget build(BuildContext context) => FormDialog(
        title: '실행 기록',
        form: _form,
        saving: _saving,
        onSave: _save,
        children: [
          const Text('직접 매매한 금액을 기록해요. 거래 내역은 자동으로 만들어지지 않으니 "투자 내역"에서 따로 입력해 주세요.',
              style: TextStyle(fontSize: 12.5, color: Palette.muted)),
          InputDecorator(
            decoration: deco('실행일'),
            child: InkWell(
              onTap: () async {
                final d = await showDatePicker(context: context, initialDate: _on, firstDate: DateTime(2000), lastDate: DateTime(2100));
                if (d != null) setState(() => _on = DateTime.utc(d.year, d.month, d.day));
              },
              child: Text(ymdKo(_on)),
            ),
          ),
          for (final e in _amount.entries)
            TextFormField(
              controller: e.value,
              keyboardType: TextInputType.number,
              decoration: deco('${widget.store.portfolio.asset(e.key)?.name ?? '자산'} 실제 금액(원)'),
              validator: (v) => RegExp(r'^\d{1,15}$').hasMatch((v ?? '').replaceAll(',', '').trim()) ? null : '원 단위 숫자',
            ),
          TextFormField(controller: _memo, decoration: deco('메모(선택)'), maxLength: 500),
        ],
      );
}

class _HistoryView extends StatelessWidget {
  const _HistoryView({required this.store});
  final PlanStore store;
  @override
  Widget build(BuildContext context) {
    if (store.plans.isEmpty) {
      return const NoticeCard(key: Key('noPlans'), icon: Icons.history, title: '아직 계획이 없어요', message: '이번 계획에서 초안을 만들면 여기에 기록이 쌓여요.');
    }
    return Card(
      key: const Key('planHistory'),
      child: Column(children: [
        for (final (i, p) in store.plans.indexed) ...[
          if (i > 0) const Divider(height: 1, color: Palette.line),
          ExpansionTile(
            key: Key('history-${p.id}'),
            title: Row(children: [
              Text(_monthKo(p.month), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              _StatusChip(p.status),
            ]),
            subtitle: Text('예산 ${krw(p.budget)} · 매수 ${krw(p.buyTotal)} · 현금 유보 ${krw(p.cashReserve)}', style: const TextStyle(fontSize: 12)),
            children: [
              _ItemsTable(store: store, plan: p),
              if (p.execution != null) _ExecutionView(store: store, plan: p),
            ],
          ),
        ],
      ]),
    );
  }
}
