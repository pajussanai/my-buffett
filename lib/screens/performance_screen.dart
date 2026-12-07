import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import '../data/portfolio_store.dart';
import '../widgets/common.dart';
import '../widgets/format.dart';
import '../widgets/store_view.dart';
import '../widgets/value_chart.dart';

/// 성과 분석(Phase 7-1): 요약 · 기간별 성과 · 외화 손익 · 데이터 신뢰성.
/// 계산할 수 없는 값은 0 이 아니라 "계산 불가/미확인"과 사유로 보여 준다.
class PerformanceScreen extends StatefulWidget {
  const PerformanceScreen({super.key, required this.store});
  final PortfolioStore? store;

  @override
  State<PerformanceScreen> createState() => _PerformanceScreenState();
}

class _PerformanceScreenState extends State<PerformanceScreen> {
  @override
  void initState() {
    super.initState();
    final s = widget.store;
    if (s != null && s.isConfigured && s.performance == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => s.loadHistory());
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '성과 분석',
        subtitle: '가격·환율이 확인된 날만 계산해요. 계산할 수 없는 값은 0이 아니라 "계산 불가"로 표시해요',
        children: [
          StoreView(
            store: widget.store,
            builder: (context, s) {
              if (s.txns.isEmpty) {
                return const NoticeCard(
                    icon: Icons.inbox_outlined, title: '거래가 없어요', message: '입금·기초 잔고·매수 거래를 입력하면 성과를 계산해요.');
              }
              final p = s.performance;
              if (p == null && (s.historyError != null || s.historyFailure != null) && !s.historyLoading) {
                return NoticeCard(
                  key: const Key('historyError'),
                  icon: Icons.error_outline,
                  title: s.historyError != null ? '가격·환율 이력을 불러오지 못했어요' : '성과 계산 오류',
                  message: s.historyError?.message ?? s.historyFailure!,
                  action: TextButton(onPressed: s.loadHistory, child: const Text('다시 시도')),
                );
              }
              if (p == null) {
                return const Padding(
                    padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(color: Palette.green700)));
              }
              return _Body(store: s, perf: p);
            },
          ),
        ],
      );
}

class _Body extends StatelessWidget {
  const _Body({required this.store, required this.perf});
  final PortfolioStore store;
  final PerformanceReport perf;

  @override
  Widget build(BuildContext context) {
    final r = store.report!;
    final ret = r.cumulativeReturn;
    final evaluated = perf.daily.where((d) => d.status == DayStatus.ok || d.status == DayStatus.empty).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('기준일 ${ymdKo(perf.asOf)} · 시작 ${ymdKo(perf.start!)} · 평가된 날 $evaluated/${perf.daily.length}일',
          key: const Key('perfRange'), style: const TextStyle(fontSize: 12, color: Palette.muted)),
      const SizedBox(height: 12),
      ResponsiveGrid(minItemWidth: 220, children: [
        MetricCard(
          key: const Key('pTotal'),
          label: '총 금융자산',
          value: krw(r.totalAssetsKrw),
          emptyText: '—',
          note: r.complete ? '평가액 + 현금' : '평가 미확인 ${r.unknownValueCount}개 제외',
        ),
        MetricCard(key: const Key('pInvested'), label: '투자원금', value: krw(r.investedKrw), emptyText: '—', note: '입금 − 출금 + 기초 잔고'),
        MetricCard(key: const Key('pUnrealized'), label: '평가 손익', value: signedKrw(r.unrealizedKrw), emptyText: '—', note: '시세가 확인된 보유분'),
        MetricCard(key: const Key('pRealized'), label: '실현 손익', value: signedKrw(r.realizedKrw), emptyText: '—'),
        MetricCard(
          key: const Key('pReturn'),
          label: '누적 수익률(단순)',
          value: ret == null ? null : pct(ret),
          emptyText: '계산 불가',
          note: ret == null ? '모든 자산의 평가가 확인돼야 해요' : '(총자산 − 원금) ÷ 원금',
        ),
        _xirrCard(perf.xirr),
        _twrCard(perf.twr),
      ]),
      const SectionTitle('평가액과 투자원금 추이'),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ValueChart(key: const Key('valueChart'), daily: perf.daily),
            if (perf.gaps.isNotEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('음영 구간은 시세·환율이 없어 평가하지 않은 날이에요(선을 이어 그리지 않아요).',
                    style: TextStyle(fontSize: 11.5, color: Palette.muted)),
              ),
          ]),
        ),
      ),
      const SectionTitle('월별 성과'),
      _MonthlyTable(monthly: perf.monthly),
      const SectionTitle('외화 손익'),
      if (perf.fx.isEmpty)
        const NoticeCard(icon: Icons.currency_exchange, title: '외화 자산이 없어요', message: '외화 보유분이 생기면 가격 효과와 환율 효과를 나눠 보여 드려요.')
      else
        for (final c in perf.fx) ...[_CurrencyCard(store: store, fx: c), const SizedBox(height: 12)],
      const SectionTitle('데이터 신뢰성'),
      _Reliability(store: store, perf: perf),
    ]);
  }

  Widget _xirrCard(XirrResult x) {
    String? value;
    String empty;
    String note;
    switch (x.status) {
      case XirrStatus.ok:
        final basis = x.mode == XirrMode.external ? '입금·출금 시점 반영' : '입금 기록이 없어 매수·매도·배당 기준';
        if (x.shortPeriod) {
          empty = '1년 미만';
          note = '기간이 짧아 연환산하지 않아요(참고: ${pctD(x.rate!)}). 기간 수익률은 TWR을 보세요 · $basis';
        } else {
          value = pctD(x.rate!);
          empty = '';
          note = '연 수익률 · $basis';
        }
      case XirrStatus.insufficientFlows:
        empty = '계산 불가';
        note = '낸 돈과 받은 돈(평가액)이 모두 있어야 해요';
      case XirrStatus.incompleteValuation:
        empty = '미확인';
        note = '기준일 평가가 확인되지 않았어요(시세·환율)';
      case XirrStatus.missingFx:
        empty = '미확인';
        note = '외화 입출금의 환율이 없어요';
      case XirrStatus.noSolution:
        empty = '계산 불가';
        note = '수익률 해가 없어요';
      case XirrStatus.notConverged:
        empty = '계산 불가';
        note = '계산이 수렴하지 않았어요';
    }
    return MetricCard(key: const Key('pXirr'), label: '금액가중수익률(XIRR)', value: value, emptyText: empty, note: note);
  }

  Widget _twrCard(TwrResult t) {
    final c = t.cumulative;
    final seg = t.latest;
    if (c != null) {
      return MetricCard(
        key: const Key('pTwr'),
        label: '시간가중수익률(TWR)',
        value: pctD(c),
        emptyText: '',
        note: '${ymdKo(seg!.start)}~${ymdKo(seg.end)} · 입출금 영향 제외${seg.fxEstimated ? ' · 추정 환율 포함' : ''}',
      );
    }
    return MetricCard(
      key: const Key('pTwr'),
      label: '시간가중수익률(TWR)',
      emptyText: seg == null ? '계산 불가' : '전체 기간 계산 불가',
      note: seg == null
          ? '평가된 날이 이틀 이상 이어져야 해요'
          : '계산 가능 구간 ${ymdKo(seg.start)}~${ymdKo(seg.end)}: ${pctD(seg.returnRate)}',
    );
  }
}

/// 비율(double) → +1.23%
String pctD(double v) => pct(Decimal.parse(v.toStringAsFixed(8)));

const _na = Text('미확인', style: TextStyle(color: Palette.muted));
Widget _money(Decimal? v, {bool signed = false, bool color = false}) => v == null
    ? _na
    : Text(signed ? signedKrw(v) : krw(v), style: TextStyle(color: color ? pnlColor(v) : Palette.ink));

class _MonthlyTable extends StatelessWidget {
  const _MonthlyTable({required this.monthly});
  final List<MonthlyPerf> monthly;

  @override
  Widget build(BuildContext context) {
    double? cum = 0;
    final cumulative = <double?>[];
    for (final m in monthly) {
      cum = (cum == null || m.twr == null) ? null : (1 + cum) * (1 + m.twr!) - 1;
      cumulative.add(cum);
    }
    final byYear = <int, Decimal>{};
    for (final m in monthly) {
      byYear[m.year] = (byYear[m.year] ?? Decimal.zero) + m.incomeKrw;
    }
    Widget rate(double? v, {bool est = false}) => v == null
        ? _na
        : Text('${pctD(v)}${est ? '*' : ''}', style: TextStyle(color: v > 0 ? Palette.up : (v < 0 ? Palette.down : Palette.ink)));
    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            key: const Key('monthlyTable'),
            headingTextStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Palette.muted),
            dataTextStyle: const TextStyle(fontSize: 13, color: Palette.ink),
            columnSpacing: 20,
            columns: const [
              DataColumn(label: Text('월')),
              DataColumn(label: Text('월초 평가액'), numeric: true),
              DataColumn(label: Text('월말 평가액'), numeric: true),
              DataColumn(label: Text('순입금'), numeric: true),
              DataColumn(label: Text('금액 손익'), numeric: true),
              DataColumn(label: Text('월 수익률(TWR)'), numeric: true),
              DataColumn(label: Text('누적(TWR)'), numeric: true),
              DataColumn(label: Text('배당·이자'), numeric: true),
              DataColumn(label: Text('원금 변화'), numeric: true),
            ],
            rows: [
              for (final (i, m) in monthly.indexed.toList().reversed)
                DataRow(cells: [
                  DataCell(Text('${m.year}.${m.month.toString().padLeft(2, '0')}')),
                  DataCell(_money(m.startValueKrw)),
                  DataCell(_money(m.endValueKrw)),
                  DataCell(Text(signedKrw(m.netFlowKrw))),
                  DataCell(_money(m.moneyPnlKrw, signed: true, color: true)),
                  DataCell(rate(m.twr, est: m.fxEstimated)),
                  DataCell(rate(cumulative[i])),
                  DataCell(Text(krw(m.incomeKrw))),
                  DataCell(Text(signedKrw(m.investedChangeKrw))),
                ]),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('연도별 배당·이자: ${byYear.entries.map((e) => '${e.key}년 ${krw(e.value)}').join(' · ')}',
                key: const Key('incomeByYear'), style: const TextStyle(fontSize: 12.5, color: Palette.ink)),
            const SizedBox(height: 4),
            const Text(
              '금액 손익 = 월말 − 월초 − 순입금. 월 수익률은 그 달의 모든 날이 평가됐을 때만 계산해요. 누적은 월 수익률의 곱이고, 중간에 미확인 달이 있으면 그 뒤는 계산하지 않아요. * 추정 환율 포함',
              style: TextStyle(fontSize: 11.5, color: Palette.muted),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _CurrencyCard extends StatelessWidget {
  const _CurrencyCard({required this.store, required this.fx});
  final PortfolioStore store;
  final CurrencyFx fx;

  @override
  Widget build(BuildContext context) {
    final status = switch (fx.status) {
      FxRateStatus.current => '기준 환율',
      FxRateStatus.estimated => '추정(마지막 거래 환율)',
      FxRateStatus.stale => '오래됨 → 분해하지 않음',
      FxRateStatus.missing => '환율 없음',
    };
    final held = fx.assets.where((a) => a.quantity > Decimal.zero).toList();
    final vl = fx.valueLocal;
    Widget cell(String label, Widget v, {String? note}) => SizedBox(
          width: 180,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 12, color: Palette.muted)),
            const SizedBox(height: 2),
            DefaultTextStyle.merge(style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700), child: v),
            if (note != null) Text(note, style: const TextStyle(fontSize: 11, color: Palette.muted)),
          ]),
        );
    Widget na([String text = '계산 불가']) => Text(text, style: const TextStyle(color: Palette.muted));
    Widget won(Decimal? v) => v == null ? na() : Text(signedKrw(v), style: TextStyle(color: pnlColor(v)));
    return Card(
      key: Key('fx-${fx.currency}'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 10, runSpacing: 4, children: [
            Text(fx.currency, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            Text(
              fx.rate == null ? '환율 없음' : '1 ${fx.currency} = ${money(fx.rate!, 'KRW')} (${ymdKo(fx.rateDate!)})',
              style: const TextStyle(fontSize: 13),
            ),
            _Chip(status, warn: fx.status != FxRateStatus.current),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 16, runSpacing: 12, children: [
            cell('평가액(현지)', vl == null ? na('시세 미확인') : Text(money(vl, fx.currency))),
            cell('원가(현지)', Text(money(fx.costLocal, fx.currency))),
            cell('현지 통화 손익', vl == null ? na() : Text(_signedMoney(vl - fx.costLocal, fx.currency))),
            cell('가격 효과', won(fx.priceEffectKrw), note: 'q·(P₁−P₀)·X₀'),
            cell('환율 효과', won(fx.fxEffectKrw), note: fx.status == FxRateStatus.estimated ? '추정' : 'q·P₁·(X₁−X₀)'),
            cell('원화 평가 손익', won(fx.unrealizedKrw), note: '가격 효과 + 환율 효과'),
            cell('실현 손익(원화)', won(fx.realizedKrw)),
            cell('배당·이자(원화)', Text(krw(fx.incomeKrw))),
            if (fx.cashLocal != Decimal.zero)
              cell('외화 현금', Text(money(fx.cashLocal, fx.currency)),
                  note: fx.cashFxEffectKrw == null ? '환율 효과 계산 불가' : '환율 효과 ${signedKrw(fx.cashFxEffectKrw!)}'),
            if (fx.standaloneFeesKrw > Decimal.zero) cell('별도 수수료·세금', Text('−${krw(fx.standaloneFeesKrw)}')),
            cell('원화 기준 총손익', won(fx.totalKrw), note: '평가 + 실현 + 배당 + 현금 환율 효과 − 별도 비용'),
          ]),
          if (held.length > 1 || (held.length == 1 && held.first.priceStale)) ...[
            const Divider(height: 24, color: Palette.line),
            for (final a in held)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  '${a.asset.name} · ${qty(a.quantity)}주 · 평균 환율 ${a.avgFx == null ? '—' : money(a.avgFx!, 'KRW')} · '
                  '가격 효과 ${a.priceEffectKrw == null ? '계산 불가' : signedKrw(a.priceEffectKrw!)} · '
                  '환율 효과 ${a.fxEffectKrw == null ? '계산 불가' : signedKrw(a.fxEffectKrw!)}'
                  '${a.priceStale ? ' · 가격 오래됨(${ymdKo(a.priceDate!)})' : ''}',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
          ],
          if (fx.tradeFeesKrw > Decimal.zero)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('매매 수수료·세금 ${krw(fx.tradeFeesKrw)}은 원가·실현 손익에 이미 반영됐어요.',
                  style: const TextStyle(fontSize: 11.5, color: Palette.muted)),
            ),
        ]),
      ),
    );
  }
}

String _signedMoney(Decimal v, String c) => v < Decimal.zero ? '−${money(-v, c)}' : (v > Decimal.zero ? '+${money(v, c)}' : money(v, c));

class _Chip extends StatelessWidget {
  const _Chip(this.text, {this.warn = false});
  final String text;
  final bool warn;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: warn ? Palette.goldSoft : Palette.green100,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(warn ? Icons.warning_amber_rounded : Icons.check_circle_outline, size: 13, color: warn ? const Color(0xFF7A5E28) : Palette.green700),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: warn ? const Color(0xFF7A5E28) : Palette.green700)),
        ]),
      );
}

class _Reliability extends StatelessWidget {
  const _Reliability({required this.store, required this.perf});
  final PortfolioStore store;
  final PerformanceReport perf;

  @override
  Widget build(BuildContext context) {
    final h = store.history;
    final gaps = perf.gaps;
    Widget row(String title, String detail, {bool warn = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 2, child: Text(title, style: const TextStyle(fontSize: 13))),
            Expanded(flex: 3, child: Align(alignment: Alignment.centerLeft, child: _Chip(detail, warn: warn))),
          ]),
        );
    Widget block(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Palette.muted)),
            const SizedBox(height: 4),
            ...children,
          ]),
        );
    return Card(
      key: const Key('reliability'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          block('가격 기준일(보유 자산)', [
            if (perf.priceFreshness.isEmpty) const Text('시세가 필요한 보유 자산이 없어요', style: TextStyle(fontSize: 13)),
            for (final f in perf.priceFreshness)
              row(store.asset(f.key)?.name ?? '알 수 없는 자산',
                  f.missing ? '가격 없음' : '${ymdKo(f.date!)}${f.stale ? ' · 오래됨' : ''}', warn: f.missing || f.stale),
          ]),
          block('환율 기준일', [
            if (perf.fxFreshness.isEmpty) const Text('외화가 없어요', style: TextStyle(fontSize: 13)),
            for (final f in perf.fxFreshness)
              row(f.key, f.missing ? '환율 없음' : '${ymdKo(f.date!)}${f.estimated ? ' · 거래 환율 추정' : f.stale ? ' · 오래됨' : ''}',
                  warn: f.missing || f.stale || f.estimated),
          ]),
          block('평가하지 못한 기간', [
            if (gaps.isEmpty) const Text('없음 — 시작일부터 기준일까지 모든 날을 평가했어요', style: TextStyle(fontSize: 13)),
            for (final (a, b, why) in gaps)
              row('${ymdKo(a)}~${ymdKo(b)} (${b.difference(a).inDays + 1}일)', why == DayStatus.unknownPrice ? '시세 미확인' : '환율 미확인',
                  warn: true),
          ]),
          block('TWR 계산 구간', [
            if (perf.twr.segments.isEmpty) const Text('이어진 평가 구간이 없어요', style: TextStyle(fontSize: 13)),
            for (final s in perf.twr.segments)
              row('${ymdKo(s.start)}~${ymdKo(s.end)} (${s.days}일)', pctD(s.returnRate), warn: s.fxEstimated),
          ]),
          if ((h?.truncated ?? false) || (store.data?.truncated ?? false))
            block('주의', [
              if (h?.truncated ?? false) const Text('가격·환율 이력이 한도(20,000행)를 넘어 일부만 받았어요.', style: TextStyle(fontSize: 13)),
              if (store.data?.truncated ?? false) const Text('거래가 5,000건을 넘어 일부만 받았어요.', style: TextStyle(fontSize: 13)),
            ]),
          block('데이터 출처', [
            const Text('자동 수집은 아직 하지 않아요. 가격은 직접 입력한 값, 환율은 기준 환율 표(fx_daily)에 있는 값과 거래 환율만 써요.',
                style: TextStyle(fontSize: 12.5)),
            for (final s in h?.sources ?? const [])
              Text('· ${s.name} (${s.id})${s.terms == null ? '' : ' — ${s.terms}'}', style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
          ]),
          const Text(
            '기준: 주식·ETF 가격은 7일, 코인은 2일, 환율은 7일이 지나면 "오래됨"으로 보고 평가하지 않아요. 기준 환율이 없으면 마지막 거래 환율을 "추정"으로 써요.',
            style: TextStyle(fontSize: 11.5, color: Palette.muted),
          ),
        ]),
      ),
    );
  }
}
