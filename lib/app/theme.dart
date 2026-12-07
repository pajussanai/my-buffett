import 'package:flutter/material.dart';

/// 짙은 녹색 + 차분한 골드. 금융 서비스답게 절제된 색.
abstract final class Palette {
  static const green900 = Color(0xFF0E2A20);
  static const green800 = Color(0xFF143D2E);
  static const green700 = Color(0xFF1C5440);
  static const green100 = Color(0xFFE3EDE7);
  static const gold = Color(0xFFB8975A);
  static const goldSoft = Color(0xFFF3EBDC);
  static const paper = Color(0xFFF7F6F2);
  static const ink = Color(0xFF1B2420);
  static const muted = Color(0xFF66706B);
  static const line = Color(0xFFE2E2DC);

  /// 한국식: 상승 빨강, 하락 파랑(설정에서 바꿀 수 있게 할 예정). 색만으로 구분하지 않고 +/− 부호도 함께 쓴다.
  static const up = Color(0xFFC6383C);
  static const down = Color(0xFF2F62B8);
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Palette.green800,
    primary: Palette.green800,
    secondary: Palette.gold,
    surface: Colors.white,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Palette.paper,
    appBarTheme: const AppBarTheme(
      backgroundColor: Palette.paper,
      foregroundColor: Palette.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Palette.line),
      ),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: Palette.green900,
      indicatorColor: Palette.green700,
      selectedIconTheme: IconThemeData(color: Palette.gold),
      unselectedIconTheme: IconThemeData(color: Color(0xFFB9C7BF)),
      selectedLabelTextStyle: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
      unselectedLabelTextStyle: TextStyle(color: Color(0xFFB9C7BF)),
    ),
    drawerTheme: const DrawerThemeData(backgroundColor: Palette.green900),
    textTheme: const TextTheme(
      headlineSmall: TextStyle(fontWeight: FontWeight.w800, color: Palette.ink),
      titleMedium: TextStyle(fontWeight: FontWeight.w700, color: Palette.ink),
      bodyMedium: TextStyle(color: Palette.ink, height: 1.45),
      bodySmall: TextStyle(color: Palette.muted, height: 1.4),
    ),
  );
}
