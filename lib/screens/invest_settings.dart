import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/plan_store.dart';
import '../data/planning_api.dart' show InvestSettings;
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import 'forms.dart';

/// 투자 설정: 월급·예산(고정), 목표 자산 비중, 위험 관리, 종목 목표 비중
class InvestSettingsView extends StatelessWidget {
  const InvestSettingsView({super.key, required this.store});
  final PlanStore store;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        BudgetEditor(store: store),
        const SectionTitle('목표 자산 비중 · 위험 관리'),
        _TargetsRiskCard(store: store),
        const SectionTitle('종목별 목표 비중'),
        _AssetTargetsCard(store: store),
      ]);
}

/// 적용 시작 월 선택(이번 달·다음 달)
class _MonthPicker extends StatelessWidget {
  const _MonthPicker({required this.store, required this.value, required this.onChanged});
  final PlanStore store;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  @override
  Widget build(BuildContext context) {
    final options = [store.thisMonth, store.planMonth];
    return DropdownButtonFormField<DateTime>(
      initialValue: options.contains(value) ? value : options.first,
      isExpanded: true,
      decoration: deco('적용 시작 월'),
      items: [for (final m in options) DropdownMenuItem(value: m, child: Text('${m.year}년 ${m.month}월부터', overflow: TextOverflow.ellipsis))],
      onChanged: (v) => v == null ? null : onChanged(v),
    );
  }
}

class BudgetEditor extends StatefulWidget {
  const BudgetEditor({super.key, required this.store, this.onSaved});
  final PlanStore store;

  /// 저장 성공 후(설정 화면에서 편집 칸을 닫는 데 쓴다)
  final VoidCallback? onSaved;
  @override
  State<BudgetEditor> createState() => _BudgetEditorState();
}

class _BudgetEditorState extends State<BudgetEditor> {
  final _form = GlobalKey<FormState>();
  late final _salary = TextEditingController(text: widget.store.settings?.salary?.toString() ?? '');
  late final _budget = TextEditingController(text: widget.store.settings?.budget?.toString() ?? '');
  late DateTime _from = widget.store.thisMonth;
  bool _saving = false;

  @override
  void dispose() {
    _salary.dispose();
    _budget.dispose();
    super.dispose();
  }

  /// 월 투자 예산은 필수(0원 가능). 월급은 비워 두면 "미설정"으로 저장한다(0원과 구분).
  String? _won(String? v, {bool required = true}) {
    final t = v?.replaceAll(',', '').trim() ?? '';
    if (t.isEmpty) return required ? '입력해 주세요' : null;
    return RegExp(r'^\d{1,15}$').hasMatch(t) ? null : '원 단위 숫자만 입력해 주세요';
  }

  static Decimal? _parse(String s) {
    final t = s.replaceAll(',', '').trim();
    return t.isEmpty ? null : Decimal.parse(t);
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    final salary = _parse(_salary.text);
    final budget = _parse(_budget.text);
    final err = await widget.store.mutate((a) => a.saveBudget(from: _from, salary: salary, budget: budget));
    if (!mounted) return;
    setState(() => _saving = false);
    showResult(context, err, ok: '월급·월 투자 예산을 저장했어요.');
    if (err == null) widget.onSaved?.call();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.store.settings;
    final salary = Decimal.tryParse(_salary.text.replaceAll(',', ''));
    final budget = Decimal.tryParse(_budget.text.replaceAll(',', ''));
    return Card(
      key: const Key('settingsBudget'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _form,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('월급·월 투자 예산', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              s?.budgetFrom == null
                  ? '아직 저장하지 않았어요(미설정).'
                  : '현재 적용: ${ymdKo(s!.budgetFrom!).substring(0, 7)}부터 · 월급 ${s.salary == null ? '미설정' : krw(s.salary!)} · 월 예산 ${s.budget == null ? '미설정' : krw(s.budget!)}',
              style: const TextStyle(fontSize: 12, color: Palette.muted),
            ),
            const SizedBox(height: 12),
            InputDecorator(
              decoration: deco('월급 반영 방식'),
              child: const Text('고정 — 매달 같은 금액(변동 월급은 지원하지 않아요)'),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [
              SizedBox(
                width: 260,
                child: TextFormField(
                  key: const Key('salaryField'),
                  controller: _salary,
                  keyboardType: TextInputType.number,
                  decoration: deco('월급(세후, 원)', helper: '비워 두면 미설정(0원과 구분)'),
                  validator: (v) => _won(v, required: false),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              SizedBox(
                width: 260,
                child: TextFormField(
                  key: const Key('budgetField'),
                  controller: _budget,
                  keyboardType: TextInputType.number,
                  decoration: deco('월 투자 예산(원)', helper: '월급과 별도로 관리해요'),
                  validator: _won,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              SizedBox(width: 260, child: _MonthPicker(store: widget.store, value: _from, onChanged: (m) => setState(() => _from = m))),
            ]),
            if (salary != null && budget != null && budget > salary)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('월 투자 예산이 월급보다 커요. 다른 수입이 있다면 그대로 저장해도 돼요.', style: TextStyle(fontSize: 12, color: Color(0xFF7A5E28))),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                key: const Key('saveBudget'),
                style: FilledButton.styleFrom(backgroundColor: Palette.green800),
                onPressed: _saving ? null : _save,
                child: Text(_saving ? '저장 중…' : '예산 저장'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _TargetsRiskCard extends StatefulWidget {
  const _TargetsRiskCard({required this.store});
  final PlanStore store;
  @override
  State<_TargetsRiskCard> createState() => _TargetsRiskCardState();
}

class _TargetsRiskCardState extends State<_TargetsRiskCard> {
  late Map<AllocGroup, TextEditingController> _w;
  late Map<AllocGroup, TextEditingController> _max;
  late TextEditingController _minCash, _maxCash, _reserve, _single, _stale;
  late DateTime _from = widget.store.thisMonth;
  bool _saving = false;

  bool get _usingDefaults => widget.store.settings?.targets == null || widget.store.settings?.risk == null;

  @override
  void initState() {
    super.initState();
    _fill(widget.store.settings?.targets ?? AllocTargets.defaults, widget.store.settings?.risk ?? RiskSettings.defaults);
  }

  void _fill(AllocTargets t, RiskSettings r) {
    _w = {for (final g in AllocGroup.values) g: TextEditingController(text: pctField(t.weight(g)))};
    _max = {for (final g in AllocGroup.values) g: TextEditingController(text: pctField(t.max(g)))};
    _minCash = TextEditingController(text: pctField(r.minCash));
    _maxCash = TextEditingController(text: pctField(r.maxCash));
    _reserve = TextEditingController(text: pctField(r.cashReserveRatio));
    _single = TextEditingController(text: pctField(r.maxSingleAsset));
    _stale = TextEditingController(text: '${r.stalePriceDays}');
  }

  @override
  void dispose() {
    for (final c in [..._w.values, ..._max.values, _minCash, _maxCash, _reserve, _single, _stale]) {
      c.dispose();
    }
    super.dispose();
  }

  /// 입력값 → 설정(형식 오류는 null)
  (AllocTargets?, RiskSettings?, List<String>) _read() {
    final errors = <String>[];
    final weights = <AllocGroup, Decimal>{};
    final maxes = <AllocGroup, Decimal?>{};
    for (final g in AllocGroup.values) {
      final w = _w[g]!.text.trim().isEmpty ? Decimal.zero : parsePct(_w[g]!.text);
      if (w == null) errors.add('${g.label} 목표 비중 형식');
      weights[g] = w ?? Decimal.zero;
      if (g != AllocGroup.cash && _max[g]!.text.trim().isNotEmpty) {
        final m = parsePct(_max[g]!.text);
        if (m == null) errors.add('${g.label} 최대 비중 형식');
        maxes[g] = m;
      }
    }
    Decimal? p(TextEditingController c, String name) {
      final v = parsePct(c.text);
      if (v == null) errors.add('$name 형식');
      return v;
    }

    final minCash = p(_minCash, '최소 현금 비중'), maxCash = p(_maxCash, '최대 현금 비중');
    final reserve = p(_reserve, '현금 확보 비율'), single = p(_single, '종목별 최대 비중');
    final stale = int.tryParse(_stale.text.trim());
    if (stale == null || stale < 1 || stale > 60) errors.add('가격 유효 일수(1~60일)');
    final t = AllocTargets(weights: weights, maxWeights: maxes);
    final r = (minCash == null || maxCash == null || reserve == null || single == null || stale == null)
        ? null
        : RiskSettings(minCash: minCash, maxCash: maxCash, cashReserveRatio: reserve, maxSingleAsset: single, stalePriceDays: stale);
    return (t, r, errors);
  }

  Future<void> _save() async {
    final (t, r, errors) = _read();
    final problems = [...errors, if (t != null && r != null) ...validateAllocationSettings(t, r).map((i) => i.message)];
    if (problems.isNotEmpty) {
      showResult(context, problems.first);
      return;
    }
    setState(() => _saving = true);
    final err = await widget.store.mutate((a) async {
      await a.saveTargets(from: _from, t: t!);
      await a.saveRisk(from: _from, r: r!);
    });
    if (!mounted) return;
    setState(() => _saving = false);
    showResult(context, err);
  }

  Widget _pctField(TextEditingController c, String label, {Key? key, String? helper}) => SizedBox(
        width: 150,
        child: TextField(
          key: key,
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: deco(label, helper: helper).copyWith(suffixText: '%'),
          onChanged: (_) => setState(() {}),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final (t, r, errors) = _read();
    final sum = t?.sum ?? Decimal.zero;
    final issues = [...errors, if (t != null && r != null) ...validateAllocationSettings(t, r).map((i) => i.message)];
    return Card(
      key: const Key('targetsForm'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_usingDefaults)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('저장된 설정이 없어 제안 기본값을 보여 드려요. 확인하고 저장해야 계획에 쓰여요.',
                  key: Key('defaultsNotice'), style: TextStyle(fontSize: 12.5, color: Color(0xFF7A5E28))),
            ),
          const Text('자산군 목표 비중(합계 100%)과 최대 비중', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          for (final g in AllocGroup.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 8, children: [
                SizedBox(width: 110, child: Text(g.label, style: const TextStyle(fontSize: 13.5))),
                _pctField(_w[g]!, '목표', key: Key('target-${g.code}')),
                if (g == AllocGroup.cash)
                  const SizedBox(width: 150, child: Text('최대는 아래 "최대 현금 비중"', style: TextStyle(fontSize: 11.5, color: Palette.muted)))
                else
                  _pctField(_max[g]!, '최대(선택)', key: Key('max-${g.code}')),
              ]),
            ),
          Text(
            '합계 ${ratioPct(sum, digits: 2)}',
            key: const Key('targetsSum'),
            style: TextStyle(fontWeight: FontWeight.w700, color: sum == Decimal.one ? Palette.green700 : const Color(0xFFB3261E)),
          ),
          const Divider(height: 28, color: Palette.line),
          const Text('위험 관리', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Wrap(spacing: 12, runSpacing: 12, children: [
            _pctField(_minCash, '최소 현금 비중', key: const Key('minCash')),
            _pctField(_maxCash, '최대 현금 비중', key: const Key('maxCash')),
            _pctField(_reserve, '예산 중 현금 확보', key: const Key('reserveRatio')),
            _pctField(_single, '종목별 최대 비중', key: const Key('singleMax')),
            SizedBox(
              width: 150,
              child: TextField(
                controller: _stale,
                keyboardType: TextInputType.number,
                decoration: deco('가격 유효 일수').copyWith(suffixText: '일'),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          const Text('현금은 계좌 현금 + 예금·현금성 자산이에요. 비중은 투자 후 예상 총액(현재 평가액 + 현금 + 월 예산) 기준이에요.',
              style: TextStyle(fontSize: 11.5, color: Palette.muted)),
          if (issues.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final m in issues.toSet())
              Text('• $m', key: const Key('settingsIssue'), style: const TextStyle(fontSize: 12.5, color: Color(0xFFB3261E))),
          ],
          const SizedBox(height: 12),
          Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(width: 200, child: _MonthPicker(store: widget.store, value: _from, onChanged: (m) => setState(() => _from = m))),
            TextButton(
              onPressed: () => setState(() => _fill(AllocTargets.defaults, RiskSettings.defaults)),
              child: const Text('기본값으로 채우기'),
            ),
            FilledButton(
              key: const Key('saveTargets'),
              style: FilledButton.styleFrom(backgroundColor: Palette.green800),
              onPressed: _saving || issues.isNotEmpty ? null : _save,
              child: const Text('목표·위험 설정 저장'),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _AssetTargetsCard extends StatefulWidget {
  const _AssetTargetsCard({required this.store});
  final PlanStore store;
  @override
  State<_AssetTargetsCard> createState() => _AssetTargetsCardState();
}

class _AssetTargetsCardState extends State<_AssetTargetsCard> {
  final Map<String, TextEditingController> _c = {};
  bool _saving = false;

  TextEditingController _ctl(Asset a) => _c.putIfAbsent(a.id!, () => TextEditingController(text: pctField(a.targetWeight)));

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final out = <String, Decimal?>{};
    for (final a in widget.store.portfolio.assets) {
      final c = _c[a.id];
      if (c == null) continue;
      final t = c.text.trim();
      final v = t.isEmpty ? null : parsePct(t);
      if (t.isNotEmpty && v == null) {
        showResult(context, '${a.name}: 비중 형식을 확인해 주세요');
        return;
      }
      if (v != a.targetWeight) out[a.id!] = v;
    }
    if (out.isEmpty) {
      showResult(context, null, ok: '바뀐 내용이 없어요.');
      return;
    }
    setState(() => _saving = true);
    final err = await widget.store.mutate((a) => a.saveAssetTargets(out));
    if (err == null) await widget.store.portfolio.load();
    if (!mounted) return;
    setState(() => _saving = false);
    showResult(context, err);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.store;
    final targets = s.settings?.targets;
    final report = s.portfolio.report;
    final assets = s.portfolio.assets.where((a) => a.assetClass != AssetClass.cashEquivalent).toList();
    if (assets.isEmpty) {
      return const NoticeCard(icon: Icons.inventory_2_outlined, title: '등록된 자산이 없어요', message: '포트폴리오 > 자산에서 종목을 등록하면 목표 비중을 정할 수 있어요.');
    }
    final total = report == null ? null : (report.totalAssetsKrw + (s.settings?.budget ?? Decimal.zero));
    return Card(
      key: const Key('assetTargets'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text(
            '비워 두면 자산군 목표를 현재 평가액 비율로 나눠요(자동). 직접 정하면 그 자산군의 직접 입력 합계가 자산군 목표를 넘을 수 없고, '
            '모든 종목을 직접 정했다면 합계가 자산군 목표와 같아야 해요. 새 종목은 포트폴리오 > 자산에서 등록한 뒤 여기서 목표를 정하세요.',
            style: TextStyle(fontSize: 12, color: Palette.muted),
          ),
          const SizedBox(height: 8),
          for (final g in AllocGroup.values.where((g) => g != AllocGroup.cash))
            if (assets.any((a) => AllocGroup.of(a.assetClass) == g)) ...[
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 6),
                child: Text('${g.label} · 자산군 목표 ${targets == null ? '미설정' : ratioPct(targets.weight(g))}',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              ),
              for (final a in assets.where((a) => AllocGroup.of(a.assetClass) == g))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 6, children: [
                    SizedBox(width: 180, child: Text(a.name, overflow: TextOverflow.ellipsis)),
                    SizedBox(
                      width: 170,
                      child: Text(() {
                        final v = s.portfolio.holding(a.id!)?.valueKrw;
                        if (s.portfolio.holding(a.id!) == null) return '보유 없음(신규 후보)';
                        if (v == null) return '현재 비중 미확인';
                        return total == null || total == Decimal.zero ? krw(v) : '현재 ${ratioPct((v / total).toDecimal(scaleOnInfinitePrecision: 6))}';
                      }(), style: const TextStyle(fontSize: 12, color: Palette.muted)),
                    ),
                    SizedBox(
                      width: 140,
                      child: TextField(
                        key: Key('assetTarget-${a.id}'),
                        controller: _ctl(a),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: deco('목표', hint: '자동').copyWith(suffixText: '%'),
                      ),
                    ),
                  ]),
                ),
            ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const Key('saveAssetTargets'),
              style: FilledButton.styleFrom(backgroundColor: Palette.green800),
              onPressed: _saving ? null : _save,
              child: const Text('종목 목표 저장'),
            ),
          ),
        ]),
      ),
    );
  }
}

/// 월급·월 투자 예산·투자 비율 요약(설정 화면과 투자 분석이 같은 PlanStore 값을 보여 준다).
/// null 은 "미설정", 0 은 실제 0원으로 구분한다.
class BudgetSummary extends StatelessWidget {
  const BudgetSummary({super.key, required this.store});
  final PlanStore store;

  /// 투자 비율 = 월 예산 ÷ 월급. 둘 중 하나가 미설정이거나 월급이 0원이면 계산하지 않는다
  static Decimal? ratio(InvestSettings? s) {
    final salary = s?.salary, budget = s?.budget;
    if (salary == null || budget == null || salary <= Decimal.zero) return null;
    return (budget / salary).toDecimal(scaleOnInfinitePrecision: 6);
  }

  @override
  Widget build(BuildContext context) {
    final s = store.settings;
    final r = ratio(s);
    final from = s?.budgetFrom == null ? null : '${ymdKo(s!.budgetFrom!).substring(0, 7)}부터 적용';
    final ratioNote = switch (s) {
      _ when r != null => '월급 중 투자에 쓰는 비율',
      InvestSettings(salary: final v?) when v == Decimal.zero => '월급이 0원이라 계산하지 않아요',
      _ => '월급과 월 예산을 모두 입력하면 계산해요',
    };
    return ResponsiveGrid(minItemWidth: 165, children: [
      MetricCard(key: const Key('sumSalary'), label: '월급(세후, 고정)', value: s?.salary == null ? null : krw(s!.salary!), emptyText: '미설정', note: s?.salary == null ? null : from),
      MetricCard(key: const Key('sumBudget'), label: '월 투자 예산(고정)', value: s?.budget == null ? null : krw(s!.budget!), emptyText: '미설정', note: s?.budget == null ? '월간 투자 계획에 필요해요' : from),
      MetricCard(key: const Key('sumRatio'), label: '투자 비율(예산 ÷ 월급)', value: r == null ? null : ratioPct(r), emptyText: '계산 불가', note: ratioNote),
    ]);
  }
}
