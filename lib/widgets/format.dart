import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app/theme.dart';

final _won = NumberFormat('#,##0', 'ko_KR');
final _num = NumberFormat('#,##0.########', 'ko_KR');
final _money2 = NumberFormat('#,##0.00', 'ko_KR');

/// ₩1,234,567(원 단위 반올림)
String krw(Decimal v) => '₩${_won.format(v.round().toBigInt().toInt())}';

/// 원래 통화 금액: KRW 는 원 단위, 그 밖에는 소수 2자리(예: USD 1,234.50)
String money(Decimal v, String currency) =>
    currency == 'KRW' ? krw(v) : '$currency ${_money2.format(double.parse(v.toStringAsFixed(2)))}';

/// 수량(불필요한 소수 0 제거, 최대 8자리)
String qty(Decimal v) => _num.format(double.parse(v.toStringAsFixed(8)));

/// 비율 → +2.50% (부호 포함)
String pct(Decimal ratio, {bool signed = true}) {
  final p = (ratio * Decimal.fromInt(100)).toStringAsFixed(2);
  return '${signed && ratio > Decimal.zero ? '+' : ''}$p%';
}

/// 부호 있는 원화(+₩1,000 / −₩1,000)
String signedKrw(Decimal v) => v < Decimal.zero ? '−${krw(-v)}' : (v > Decimal.zero ? '+${krw(v)}' : krw(v));

/// 손익 색(한국식: 상승 빨강, 하락 파랑). 색만으로 구분하지 않도록 문자열에 부호를 함께 쓴다.
Color pnlColor(Decimal v) => v > Decimal.zero ? Palette.up : (v < Decimal.zero ? Palette.down : Palette.ink);

String ymdKo(DateTime d) => DateFormat('yyyy.MM.dd').format(d);

/// 비율 → 25.0% (부호 없음). [digits] 소수 자리
String ratioPct(Decimal ratio, {int digits = 1}) => '${(ratio * Decimal.fromInt(100)).toStringAsFixed(digits)}%';

/// 퍼센트 입력("25", "12.5") → 비율 Decimal(0.25). 비었거나 형식이 틀리면 null. 소수 4자리(비율 6자리)까지
Decimal? parsePct(String s) {
  final t = s.replaceAll('%', '').replaceAll(',', '').trim();
  if (!RegExp(r'^\d{1,3}(\.\d{1,4})?$').hasMatch(t)) return null;
  return (Decimal.parse(t) / Decimal.fromInt(100)).toDecimal(scaleOnInfinitePrecision: 6);
}

/// 비율 → 입력칸 초기값("25", "12.5")
String pctField(Decimal? ratio) {
  if (ratio == null) return '';
  var s = (ratio * Decimal.fromInt(100)).toStringAsFixed(4);
  s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return s;
}
