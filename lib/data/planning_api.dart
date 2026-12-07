import 'package:decimal/decimal.dart';
import 'package:mb_core/mb_core.dart';

import '../api/api_client.dart';
import 'portfolio_api.dart' show ymd;

/// 계획 상태. DB 는 draft/approved/done/cancelled 이고, "수정"은 초안 중 사용자가 고친 것(params.edited)이다.
enum PlanStatus {
  draft('초안'),
  edited('수정'),
  approved('승인'),
  executed('실행 기록'),
  cancelled('취소');

  const PlanStatus(this.label);
  final String label;
}

/// 그 달에 적용되는 투자 설정. null 은 "미설정"(앱이 값을 지어내지 않음).
class InvestSettings {
  const InvestSettings({
    required this.month,
    this.salary,
    this.budget,
    this.budgetFrom,
    this.targets,
    this.targetsFrom,
    this.risk,
    this.riskFrom,
    this.budgetHistory = const [],
  });
  final DateTime month;
  final Decimal? salary;
  final Decimal? budget;
  final DateTime? budgetFrom;
  final AllocTargets? targets;
  final DateTime? targetsFrom;
  final RiskSettings? risk;
  final DateTime? riskFrom;
  final List<(DateTime, Decimal?, Decimal?)> budgetHistory;
}

class PlanItem {
  const PlanItem({
    required this.assetId,
    required this.action,
    required this.recommended,
    this.approved,
    this.currentWeight,
    this.postWeight,
    this.recommendedWeight,
    this.note,
  });
  final String assetId;
  final PlanAction action;
  final Decimal recommended;

  /// 사용자가 고친 금액(승인 시 확정). null 이면 추천 금액
  final Decimal? approved;
  final Decimal? currentWeight;
  final Decimal? postWeight;
  final Decimal? recommendedWeight;
  final String? note;

  Decimal get amount => approved ?? recommended;

  PlanItem copyWith({PlanAction? action, Decimal? approved, String? note}) => PlanItem(
        assetId: assetId,
        action: action ?? this.action,
        recommended: recommended,
        approved: approved ?? this.approved,
        currentWeight: currentWeight,
        postWeight: postWeight,
        recommendedWeight: recommendedWeight,
        note: note ?? this.note,
      );

  Map<String, Object?> toJson() => {
        'asset_id': assetId,
        'action': action.code,
        'recommended_amount': recommended.toString(),
        'approved_amount': approved?.toString(),
        'current_weight': _w(currentWeight),
        'post_weight': _w(postWeight),
        'recommended_weight': _w(recommendedWeight),
        'note': note,
      };
}

String? _w(Decimal? v) => v?.round(scale: 6).toString();

class MonthlyPlan {
  const MonthlyPlan({
    required this.id,
    required this.month,
    required this.budget,
    required this.dbStatus,
    required this.cashReserve,
    required this.params,
    required this.items,
    this.createdAt,
    this.approvedAt,
  });
  final String id;
  final DateTime month;
  final Decimal budget;
  final String dbStatus;
  final Decimal cashReserve;
  final Map<String, dynamic> params;
  final List<PlanItem> items;
  final DateTime? createdAt;
  final DateTime? approvedAt;

  PlanStatus get status => switch (dbStatus) {
        'approved' => PlanStatus.approved,
        'done' => PlanStatus.executed,
        'cancelled' => PlanStatus.cancelled,
        _ => params['edited'] == true ? PlanStatus.edited : PlanStatus.draft,
      };
  bool get editable => dbStatus == 'draft';
  Decimal get buyTotal => items.fold(Decimal.zero, (s, i) => s + i.amount);

  /// 감축 검토 금액(자동 매도 아님, 예산과 무관)
  Decimal reduceReview(String assetId) => _dec((params['reduce_review'] as Map?)?[assetId]) ?? Decimal.zero;
  Map<String, dynamic>? get execution => params['execution'] is Map ? (params['execution'] as Map).cast<String, dynamic>() : null;
}

/// Workers 투자 설정·계획 API(workers/src/planning.ts)
class PlanningApi {
  PlanningApi(this.client);
  final ApiClient client;

  bool get isConfigured => client.isConfigured;

  Future<InvestSettings> settings(DateTime month) async {
    final j = await client.getJson('/settings', query: {'month': _ym(month)});
    final b = j['budget'] as Map<String, dynamic>?;
    final t = _list(j['targets']);
    final r = j['risk'] as Map<String, dynamic>?;
    AllocTargets? targets;
    if (t.isNotEmpty) {
      final weights = <AllocGroup, Decimal>{};
      final maxes = <AllocGroup, Decimal?>{};
      for (final row in t) {
        final g = AllocGroup.of(AssetClass.fromCode(row['asset_class'] as String));
        weights[g] = (weights[g] ?? Decimal.zero) + Decimal.parse(row['target_weight'] as String);
        final m = _dec(row['max_weight']);
        if (m != null) maxes[g] = m;
      }
      targets = AllocTargets(weights: weights, maxWeights: maxes);
    }
    RiskSettings? risk;
    if (r != null && r['min_cash_weight'] != null && r['max_cash_weight'] != null && r['max_single_asset_weight'] != null) {
      final stance = r['cash_ratio_by_stance'];
      risk = RiskSettings(
        minCash: Decimal.parse(r['min_cash_weight'] as String),
        maxCash: Decimal.parse(r['max_cash_weight'] as String),
        maxSingleAsset: Decimal.parse(r['max_single_asset_weight'] as String),
        cashReserveRatio: _dec(stance is Map ? stance['default'] : null) ?? Decimal.zero,
        stalePriceDays: (r['stale_price_days'] as num?)?.toInt() ?? 7,
      );
    }
    return InvestSettings(
      month: month,
      salary: _dec(b?['monthly_salary']),
      budget: _dec(b?['monthly_budget']),
      budgetFrom: b == null ? null : _date(b['effective_month']),
      targets: targets,
      targetsFrom: t.isEmpty ? null : _date(t.first['effective_month']),
      risk: risk,
      riskFrom: r == null ? null : _date(r['effective_month']),
      budgetHistory: [
        for (final h in _list(j['budget_history'])) (_date(h['effective_month']), _dec(h['monthly_salary']), _dec(h['monthly_budget'])),
      ],
    );
  }

  Future<void> saveBudget({required DateTime from, Decimal? salary, Decimal? budget}) => client.sendJson('PUT', '/settings/budget', {
        'effective_month': _ym(from),
        'salary_mode': 'fixed',
        'monthly_salary': salary?.toString(),
        'monthly_budget': budget?.toString(),
      });

  Future<void> saveTargets({required DateTime from, required AllocTargets t}) => client.sendJson('PUT', '/settings/targets', {
        'effective_month': _ym(from),
        'items': [
          for (final g in AllocGroup.values)
            {'asset_class': g.storageClass.code, 'target_weight': t.weight(g).toString(), 'max_weight': g == AllocGroup.cash ? null : t.max(g)?.toString()},
        ],
      });

  Future<void> saveRisk({required DateTime from, required RiskSettings r}) => client.sendJson('PUT', '/settings/risk', {
        'effective_month': _ym(from),
        'min_cash_weight': r.minCash.toString(),
        'max_cash_weight': r.maxCash.toString(),
        'max_single_asset_weight': r.maxSingleAsset.toString(),
        'cash_reserve_ratio': r.cashReserveRatio.toString(),
        'stale_price_days': r.stalePriceDays,
      });

  Future<void> saveAssetTargets(Map<String, Decimal?> targets) => client.sendJson('PUT', '/settings/asset-targets', {
        'items': [for (final e in targets.entries) {'asset_id': e.key, 'target_weight': e.value?.toString()}],
      });

  Future<List<MonthlyPlan>> plans({int limit = 24}) async {
    final j = await client.getJson('/plans', query: {'limit': '$limit'});
    final items = _list(j['plan_items']);
    return [for (final p in _list(j['items'])) _plan(p, items.where((i) => i['plan_id'] == p['id']))];
  }

  Future<void> createPlan({
    required DateTime month,
    required Decimal budget,
    required Decimal cashReserve,
    required List<PlanItem> items,
    required Map<String, Object?> params,
  }) =>
      client.sendJson('POST', '/plans', {
        'plan_month': _ym(month),
        'budget': budget.toString(),
        'cash_reserve': cashReserve.toString(),
        'engine_version': engineVersion,
        'params': params,
        'items': [for (final i in items) i.toJson()],
      });

  Future<void> updatePlan(String id, {required Decimal cashReserve, required List<PlanItem> items, required Map<String, Object?> params, bool regenerate = false}) =>
      client.sendJson('PUT', '/plans/$id', {
        'cash_reserve': cashReserve.toString(),
        'params': params,
        'regenerate': regenerate,
        'items': [for (final i in items) i.toJson()],
      });

  Future<void> approve(String id) => client.sendJson('POST', '/plans/$id/approve');
  Future<void> cancel(String id) => client.sendJson('POST', '/plans/$id/cancel');
  Future<void> recordExecution(String id, {required DateTime on, required Map<String, Decimal> amounts, String? memo}) =>
      client.sendJson('POST', '/plans/$id/execute', {
        'executed_on': ymd(on),
        'memo': memo,
        'items': [for (final e in amounts.entries) {'asset_id': e.key, 'amount': e.value.toString()}],
      });

  static const engineVersion = 'alloc-1';
}

MonthlyPlan _plan(Map<String, dynamic> p, Iterable<Map<String, dynamic>> items) => MonthlyPlan(
      id: p['id'] as String,
      month: _date(p['plan_month']),
      budget: Decimal.parse(p['budget'] as String),
      dbStatus: p['status'] as String,
      cashReserve: Decimal.parse(p['cash_reserve'] as String),
      params: p['params'] is Map ? (p['params'] as Map).cast<String, dynamic>() : const {},
      createdAt: p['created_at'] is String ? DateTime.tryParse(p['created_at'] as String) : null,
      approvedAt: p['approved_at'] is String ? DateTime.tryParse(p['approved_at'] as String) : null,
      items: [
        for (final i in items)
          PlanItem(
            assetId: i['asset_id'] as String,
            action: PlanAction.fromCode(i['action'] as String),
            recommended: Decimal.parse(i['recommended_amount'] as String),
            approved: _dec(i['approved_amount']),
            currentWeight: _dec(i['current_weight']),
            postWeight: _dec(i['post_weight']),
            recommendedWeight: _dec(i['recommended_weight']),
            note: i['note'] as String?,
          ),
      ],
    );

List<Map<String, dynamic>> _list(Object? v) => v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];
Decimal? _dec(Object? v) => v == null || v == '' ? null : Decimal.tryParse(v.toString());
DateTime _date(Object? v) {
  final p = v.toString().substring(0, 10).split('-').map(int.parse).toList();
  return DateTime.utc(p[0], p[1], p[2]);
}

String _ym(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
