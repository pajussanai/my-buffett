import 'dart:math' as math;

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:mb_core/mb_core.dart';

import '../app/theme.dart';
import 'format.dart';

/// 차트 색(dataviz 검증 스크립트로 흰 바탕 대비·색각 이상 구분 통과: #257A55 / #B07A0C).
/// 브랜드 짙은 녹색·골드는 선 색으로는 대비가 부족해 같은 계열의 밝기만 조정했다.
abstract final class ChartColors {
  static const value = Color(0xFF257A55);
  static const invested = Color(0xFFB07A0C);
}

/// 총 평가액과 누적 투자원금(일별). 평가하지 못한 날은 선을 끊어 비워 둔다(값을 이어 붙이거나 만들지 않음).
/// 한 축(원화)만 쓴다. 범례 + 선 끝 이름표, 마우스·탭으로 그날 값을 보여 준다.
class ValueChart extends StatefulWidget {
  const ValueChart({super.key, required this.daily, this.height = 260});
  final List<DailyValue> daily;
  final double height;

  @override
  State<ValueChart> createState() => _ValueChartState();
}

class _Series {
  _Series(this.value, this.invested);
  final List<double?> value;
  final List<double?> invested;
}

_Series _series(List<DailyValue> daily) {
  var flowsKnown = true;
  final value = <double?>[];
  final invested = <double?>[];
  for (final d in daily) {
    flowsKnown &= d.flowKnown;
    value.add(switch (d.status) {
      DayStatus.ok => decimalToDouble(d.valueKrw!),
      DayStatus.empty => 0, // 보유·현금이 실제로 없음(계산된 0)
      _ => null,
    });
    // 환율을 몰라 원화로 못 바꾼 입금이 한 번이라도 있으면 그 뒤 누적 원금은 그리지 않는다
    invested.add(flowsKnown ? decimalToDouble(d.investedKrw) : null);
  }
  return _Series(value, invested);
}

class _ValueChartState extends State<ValueChart> {
  int? _hover;

  static const _padL = 60.0, _padR = 72.0, _padT = 10.0, _padB = 24.0;

  int? _indexAt(double dx, double width, int n) {
    if (n == 0) return null;
    final plotW = width - _padL - _padR;
    final x = ((dx - _padL) / plotW).clamp(0.0, 1.0);
    return n == 1 ? 0 : (x * (n - 1)).round();
  }

  @override
  Widget build(BuildContext context) {
    final s = _series(widget.daily);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Wrap(spacing: 16, runSpacing: 4, children: [
        _LegendItem(color: ChartColors.value, label: '총 평가액(현금 포함)'),
        _LegendItem(color: ChartColors.invested, label: '누적 투자원금', dashed: true),
      ]),
      const SizedBox(height: 8),
      LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        void update(Offset p) => setState(() => _hover = _indexAt(p.dx, w, widget.daily.length));
        return MouseRegion(
          onHover: (e) => update(e.localPosition),
          onExit: (_) => setState(() => _hover = null),
          child: GestureDetector(
            onTapDown: (e) => update(e.localPosition),
            onHorizontalDragUpdate: (e) => update(e.localPosition),
            child: SizedBox(
              width: w,
              height: widget.height,
              child: Stack(clipBehavior: Clip.none, children: [
                CustomPaint(
                  size: Size(w, widget.height),
                  painter: _ChartPainter(daily: widget.daily, s: s, hover: _hover),
                ),
                if (_hover != null) _tooltip(w, s, _hover!),
              ]),
            ),
          ),
        );
      }),
    ]);
  }

  Widget _tooltip(double w, _Series s, int i) {
    final d = widget.daily[i];
    final n = widget.daily.length;
    final plotW = w - _padL - _padR;
    final x = _padL + (n == 1 ? plotW / 2 : plotW * i / (n - 1));
    const tipW = 230.0;
    final left = (x + 12 + tipW > w) ? x - 12 - tipW : x + 12;
    final v = s.value[i];
    final inv = s.invested[i];
    final reason = switch (d.status) {
      DayStatus.unknownPrice => '시세 미확인',
      DayStatus.unknownFx => '환율 미확인',
      _ => '',
    };
    return Positioned(
      left: left.clamp(0, math.max(0, w - tipW)).toDouble(),
      top: 4,
      child: IgnorePointer(
        child: Container(
          key: const Key('chartTooltip'),
          width: tipW,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Palette.line),
            boxShadow: const [BoxShadow(color: Color(0x1A000000), blurRadius: 8, offset: Offset(0, 2))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(ymdKo(d.date), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Palette.ink)),
            const SizedBox(height: 6),
            _tipRow(ChartColors.value, '평가액', v == null ? reason : wonShort(v, exact: true)),
            _tipRow(ChartColors.invested, '투자원금', inv == null ? '환율 미확인' : wonShort(inv, exact: true)),
            if (d.flowKrw != Decimal.zero)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('이날 순입금 ${signedKrw(d.flowKrw)}', style: const TextStyle(fontSize: 11, color: Palette.muted)),
              ),
            if (d.fxEstimated) const Text('추정 환율 사용', style: TextStyle(fontSize: 11, color: Palette.muted)),
          ]),
        ),
      ),
    );
  }

  Widget _tipRow(Color c, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Row(children: [
          Container(width: 10, height: 2, color: c),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontSize: 12, color: Palette.muted)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(value,
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Palette.ink)),
          ),
        ]),
      );
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label, this.dashed = false});
  final Color color;
  final String label;
  final bool dashed;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        CustomPaint(size: const Size(18, 10), painter: _SwatchPainter(color, dashed)),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink)),
      ]);
}

class _SwatchPainter extends CustomPainter {
  _SwatchPainter(this.color, this.dashed);
  final Color color;
  final bool dashed;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final y = size.height / 2;
    if (!dashed) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    } else {
      canvas.drawLine(Offset(0, y), Offset(6, y), p);
      canvas.drawLine(Offset(10, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant _SwatchPainter old) => old.color != color;
}

/// 원화 축약: 1.25억, 3,450만, ₩9,800. [exact] 면 원 단위 전체.
String wonShort(double v, {bool exact = false}) {
  if (exact) return v < 0 ? '−₩${_fmt(-v)}' : '₩${_fmt(v)}';
  final a = v.abs();
  final sign = v < 0 ? '−' : '';
  if (a >= 1e8) return '$sign${(a / 1e8).toStringAsFixed(a >= 1e9 ? 0 : 1)}억';
  if (a >= 1e4) return '$sign${_fmt(a / 1e4)}만';
  return '$sign₩${_fmt(a)}';
}

String _fmt(double v) {
  final s = v.round().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({required this.daily, required this.s, required this.hover});
  final List<DailyValue> daily;
  final _Series s;
  final int? hover;

  static const _padL = _ValueChartState._padL, _padR = _ValueChartState._padR;
  static const _padT = _ValueChartState._padT, _padB = _ValueChartState._padB;

  @override
  void paint(Canvas canvas, Size size) {
    final n = daily.length;
    if (n == 0) return;
    final plot = Rect.fromLTRB(_padL, _padT, size.width - _padR, size.height - _padB);
    final all = [...s.value, ...s.invested].whereType<double>();
    final maxV = all.isEmpty ? 1.0 : all.reduce(math.max);
    final step = _niceStep(maxV <= 0 ? 1 : maxV / 4);
    final top = step * (maxV / step).ceil().clamp(1, 1 << 30);
    double x(int i) => n == 1 ? plot.center.dx : plot.left + plot.width * i / (n - 1);
    double y(double v) => plot.bottom - plot.height * (v / top);

    // 격자·축(흐리게)
    final grid = Paint()
      ..color = Palette.line
      ..strokeWidth = 1;
    for (var v = 0.0; v <= top + 1e-6; v += step) {
      canvas.drawLine(Offset(plot.left, y(v)), Offset(plot.right, y(v)), grid);
      _text(canvas, wonShort(v), Offset(plot.left - 6, y(v)), align: _Align.right);
    }
    // 평가하지 못한 구간: 옅은 음영(값을 만들지 않았다는 표시)
    final gapPaint = Paint()..color = const Color(0x0F000000);
    for (var i = 0; i < n; i++) {
      if (s.value[i] != null) continue;
      var j = i;
      while (j + 1 < n && s.value[j + 1] == null) {
        j++;
      }
      final half = n == 1 ? 0.0 : plot.width / (n - 1) / 2;
      canvas.drawRect(Rect.fromLTRB(math.max(plot.left, x(i) - half), plot.top, math.min(plot.right, x(j) + half), plot.bottom), gapPaint);
      i = j;
    }
    // x 축: 처음·가운데·끝 날짜
    for (final i in {0, if (n > 2) n ~/ 2, n - 1}) {
      _text(canvas, ymdKo(daily[i].date), Offset(x(i), plot.bottom + 6),
          align: i == 0 ? _Align.left : (i == n - 1 ? _Align.right : _Align.center), top: true);
    }

    final labels = <(double, String)>[];
    void line(List<double?> vs, Color color, String label, {bool dashed = false}) {
      final p = Paint()
        ..color = color
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      Path? path;
      var runLen = 0;
      void flush() {
        if (path == null) return;
        canvas.drawPath(dashed ? _dash(path!) : path!, p);
        path = null;
      }

      for (var i = 0; i < n; i++) {
        final v = vs[i];
        if (v == null) {
          // 하루만 평가된 구간은 점으로
          if (runLen == 1) {
            final prev = vs[i - 1]!;
            canvas.drawCircle(Offset(x(i - 1), y(prev)), 3, Paint()..color = color);
          }
          flush();
          runLen = 0;
          continue;
        }
        if (path == null) {
          path = Path()..moveTo(x(i), y(v));
        } else {
          path!.lineTo(x(i), y(v));
        }
        runLen++;
      }
      if (runLen == 1) canvas.drawCircle(Offset(x(n - 1), y(vs[n - 1]!)), 3, Paint()..color = color);
      flush();
      final lastIdx = vs.lastIndexWhere((v) => v != null);
      if (lastIdx >= 0) labels.add((y(vs[lastIdx]!), label));
    }

    line(s.invested, ChartColors.invested, '투자원금', dashed: true);
    line(s.value, ChartColors.value, '평가액');

    // 선 끝 이름표(겹치면 위아래로 벌린다). 글자는 본문 색, 선 색은 옆 점이 맡는다.
    labels.sort((a, b) => a.$1.compareTo(b.$1));
    for (var i = 1; i < labels.length; i++) {
      if (labels[i].$1 - labels[i - 1].$1 < 14) labels[i] = (labels[i - 1].$1 + 14, labels[i].$2);
    }
    for (final (ly, text) in labels) {
      final color = text == '평가액' ? ChartColors.value : ChartColors.invested;
      canvas.drawCircle(Offset(plot.right + 8, ly), 3, Paint()..color = color);
      _text(canvas, text, Offset(plot.right + 14, ly), align: _Align.left);
    }

    // 마우스 위치
    if (hover != null) {
      final hx = x(hover!);
      canvas.drawLine(Offset(hx, plot.top), Offset(hx, plot.bottom), Paint()
        ..color = Palette.muted
        ..strokeWidth = 1);
      for (final (vs, c) in [(s.value, ChartColors.value), (s.invested, ChartColors.invested)]) {
        final v = vs[hover!];
        if (v == null) continue;
        canvas.drawCircle(Offset(hx, y(v)), 5, Paint()..color = Colors.white);
        canvas.drawCircle(Offset(hx, y(v)), 4, Paint()..color = c);
      }
    }
  }

  Path _dash(Path src) {
    final out = Path();
    for (final m in src.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        out.addPath(m.extractPath(d, math.min(d + 6, m.length)), Offset.zero);
        d += 10;
      }
    }
    return out;
  }

  static double _niceStep(double raw) {
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final f = raw / mag;
    return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * mag;
  }

  void _text(Canvas canvas, String s, Offset at, {_Align align = _Align.left, bool top = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: const TextStyle(fontSize: 10.5, color: Palette.muted)),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = switch (align) {
      _Align.left => at.dx,
      _Align.right => at.dx - tp.width,
      _Align.center => at.dx - tp.width / 2,
    };
    tp.paint(canvas, Offset(dx, top ? at.dy : at.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) => old.daily != daily || old.hover != hover;
}

enum _Align { left, right, center }
