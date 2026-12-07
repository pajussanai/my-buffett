import 'package:decimal/decimal.dart';
import 'package:flutter/foundation.dart';
import 'package:mb_core/mb_core.dart';

import '../api/api_client.dart';
import 'planning_api.dart';
import 'portfolio_store.dart';

/// 투자 설정·월별 계획 상태. 배분 계산은 mb_core computeAllocation(결정론적)으로 앱에서 하고,
/// 서버는 저장·상태 전환·합계 검증만 한다(계산 결과와 실제 거래는 분리).
class PlanStore extends ChangeNotifier {
  PlanStore(this.api, this.portfolio);
  final PlanningApi api;
  final PortfolioStore portfolio;

  bool loading = false;
  ApiException? error;
  InvestSettings? settings;
  List<MonthlyPlan> plans = const [];

  /// 기준일(날짜만). 시험에서 바꿀 수 있다
  DateTime Function() today = () {
    final n = DateTime.now();
    return DateTime.utc(n.year, n.month, n.day);
  };

  /// 계획 대상 월: 다음 달
  DateTime get planMonth {
    final t = today();
    return DateTime.utc(t.month == 12 ? t.year + 1 : t.year, t.month == 12 ? 1 : t.month + 1, 1);
  }

  /// 설정 적용 시작 월 기본값: 이번 달
  DateTime get thisMonth => DateTime.utc(today().year, today().month, 1);

  bool get isConfigured => api.isConfigured;
  MonthlyPlan? get activePlan => plans.where((p) => p.month == planMonth && p.dbStatus != 'cancelled').firstOrNull;

  Future<void> load() async {
    if (!api.isConfigured) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final r = await Future.wait([api.settings(planMonth), api.plans()]);
      settings = r[0] as InvestSettings;
      plans = r[1] as List<MonthlyPlan>;
    } on ApiException catch (e) {
      error = e;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// 배분 입력(포트폴리오 계산 결과에서). 가격·환율 미확인은 null 로 넘겨 엔진이 "미확인"으로 표시한다.
  List<AllocAssetInput> allocInputs({int staleDays = 7}) {
    final report = portfolio.report;
    final data = portfolio.data;
    if (report == null || data == null) return const [];
    final out = <AllocAssetInput>[];
    for (final a in portfolio.assets) {
      final h = portfolio.holding(a.id!);
      final held = h != null && h.quantity > Decimal.zero;
      if (!held && a.targetWeight == null) continue; // 보유하지 않은 종목은 목표를 정했을 때만(신규 편입 후보)
      final price = portfolio.latestPrice(a.id!);
      Decimal? fx;
      if (a.currency == 'KRW') {
        fx = Decimal.one;
      } else if (held && h.valueKrw != null && h.valueLocal != null && h.valueLocal! > Decimal.zero) {
        fx = (h.valueKrw! / h.valueLocal!).toDecimal(scaleOnInfinitePrecision: 12);
      } else {
        fx = data.fx.where((q) => q.currency == a.currency).firstOrNull?.rateToKrw;
      }
      final unit = price == null || fx == null ? null : price.price * fx;
      out.add(AllocAssetInput(
        asset: a,
        held: held,
        valueKrw: held ? h.valueKrw : null,
        unitPriceKrw: a.assetClass == AssetClass.cashEquivalent ? null : unit,
        priceStale: price != null && today().difference(price.date).inDays > staleDays,
        fxEstimated: held && h.fxEstimated,
      ));
    }
    return out;
  }

  /// 저장된 설정으로 계산한 배분안. 설정이 없으면 null(미설정)
  AllocationResult? allocation({AllocTargets? targets, RiskSettings? risk}) {
    final s = settings;
    final t = targets ?? s?.targets;
    final r = risk ?? s?.risk;
    final report = portfolio.report;
    if (t == null || r == null || report == null) return null;
    return computeAllocation(
      budget: s?.budget,
      cashKrw: report.cashKrw,
      assets: allocInputs(staleDays: r.stalePriceDays),
      targets: t,
      risk: r,
      manualTargets: {for (final a in portfolio.assets) if (a.targetWeight != null) a.id!: a.targetWeight!},
    );
  }

  static List<PlanItem> itemsFrom(AllocationResult r) => [
        for (final a in r.assets)
          PlanItem(
            assetId: a.asset.id!,
            action: a.action,
            recommended: a.buyKrw,
            currentWeight: a.currentWeight,
            postWeight: a.postWeight,
            recommendedWeight: a.targetWeight,
            note: a.note,
          ),
      ];

  /// 계산 근거를 계획에 함께 남긴다(나중에 설정·시세가 바뀌어도 당시 판단을 볼 수 있게)
  Map<String, Object?> paramsFrom(AllocationResult r) => {
        'current_total': r.currentTotal.toString(),
        'post_total': r.postTotal.toString(),
        'cash_current': r.cashCurrent.toString(),
        'unknown_count': r.unknownCount,
        'issues': [for (final i in r.issues) i.kind.name],
        'reduce_review': {for (final a in r.assets) if (a.reduceReviewKrw > Decimal.zero) a.asset.id!: a.reduceReviewKrw.toString()},
        'groups': {
          for (final g in r.groups.values)
            g.group.code: {
              'target_weight': g.targetWeight.toString(),
              'current': g.currentKrw.toString(),
              'target': g.targetKrw.toString(),
              'buy': g.buyKrw.toString(),
              'post': g.postKrw.toString(),
            },
        },
        'settings_from': {
          'budget': settings?.budgetFrom?.toIso8601String().substring(0, 10),
          'targets': settings?.targetsFrom?.toIso8601String().substring(0, 10),
          'risk': settings?.riskFrom?.toIso8601String().substring(0, 10),
        },
      };

  /// 저장·상태 전환 실행 후 다시 불러온다. 실패하면 사용자에게 보여 줄 메시지
  Future<String?> mutate(Future<void> Function(PlanningApi api) op) async {
    try {
      await op(api);
    } on ApiException catch (e) {
      return planErrorMessage(e);
    }
    await load();
    return error?.message;
  }

  /// 계획 초안 만들기(또는 초안 다시 계산)
  Future<String?> createOrRegenerate() async {
    final r = allocation();
    if (r == null) return '투자 설정(예산·목표 비중·위험 관리)을 먼저 저장해 주세요.';
    if (!r.ok) return r.issues.firstWhere((i) => i.blocking).message;
    final plan = activePlan;
    final items = itemsFrom(r);
    if (plan != null && plan.editable) {
      return mutate((a) => a.updatePlan(plan.id, cashReserve: r.cashReserve, items: items, params: paramsFrom(r), regenerate: true));
    }
    if (plan != null) return '이미 ${plan.status.label}된 계획이 있어요. 새로 만들려면 먼저 취소해 주세요.';
    return mutate((a) => a.createPlan(month: planMonth, budget: r.budget, cashReserve: r.cashReserve, items: items, params: paramsFrom(r)));
  }

  /// 초안 수정 저장: 현금 유보 = 예산 − Σ금액
  Future<String?> saveEdits(MonthlyPlan plan, List<PlanItem> items) async {
    final reserve = plan.budget - items.fold(Decimal.zero, (s, i) => s + i.amount);
    final problems = validatePlanAmounts(budget: plan.budget, cashReserve: reserve, amounts: items.map((i) => i.amount));
    if (problems.isNotEmpty) return problems.first;
    return mutate((a) => a.updatePlan(plan.id, cashReserve: reserve, items: items, params: plan.params));
  }
}

String planErrorMessage(ApiException e) => switch (e.field) {
      'plan_exists' => '이 달의 초안이 이미 있어요. 초안을 수정하거나 다시 계산해 주세요.',
      'plan_locked' => '이 달의 계획이 이미 승인됐어요. 새로 만들려면 먼저 취소해 주세요.',
      'already_approved' => '이미 승인된 계획이에요. 승인된 계획은 고칠 수 없어요.',
      'plan_executed' => '실행 기록까지 마친 계획이라 바꿀 수 없어요.',
      'plan_cancelled' => '취소된 계획이에요.',
      'not_approved' => '승인한 계획만 실행 기록을 남길 수 있어요.',
      'budget' => '설정된 월 예산이 바뀌었어요. 새로고침 후 다시 계산해 주세요.',
      'cash_reserve' => '매수 합계와 현금 유보의 합이 월 예산과 맞지 않아요.',
      'target_weight' => '목표 비중의 합이 100%여야 해요.',
      _ => e.message,
    };
