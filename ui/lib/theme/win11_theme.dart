import 'package:flutter/painting.dart';

class Win11Palette {
  const Win11Palette({
    required this.isDark,
    required this.chrome,
    required this.chromeHover,
    required this.chromeActive,
    required this.outerBorder,
    required this.divider,
    required this.surfaceBg,
    required this.dialogBg,
    required this.dialogNav,
    required this.cardBg,
    required this.cardHover,
    required this.cardBorder,
    required this.ctrlBg,
    required this.ctrlBorder,
    required this.textPrimary,
    required this.textSecondary,
    required this.accent,
    required this.accentHover,
    required this.accentText,
    required this.danger,
    required this.success,
    required this.warning,
    required this.toggleOff,
    required this.toggleKnob,
    required this.dimBackdrop,
  });

  final bool isDark;
  final Color chrome;
  final Color chromeHover;
  final Color chromeActive;
  final Color outerBorder;
  final Color divider;
  final Color surfaceBg;
  final Color dialogBg;
  final Color dialogNav;
  final Color cardBg;
  final Color cardHover;
  final Color cardBorder;
  final Color ctrlBg;
  final Color ctrlBorder;
  final Color textPrimary;
  final Color textSecondary;
  final Color accent;
  final Color accentHover;
  final Color accentText;
  final Color danger;
  final Color success;
  final Color warning;
  final Color toggleOff;
  final Color toggleKnob;
  final Color dimBackdrop;

  static const Win11Palette dark = Win11Palette(
    isDark: true,
    chrome: Color(0xFF202020),
    chromeHover: Color(0x0FFFFFFF),
    chromeActive: Color(0x17FFFFFF),
    outerBorder: Color(0x17FFFFFF),
    divider: Color(0x0FFFFFFF),
    surfaceBg: Color(0xFF181818),
    dialogBg: Color(0xFF202020),
    dialogNav: Color(0xFF1F1F1F),
    cardBg: Color(0xFF2B2B2B),
    cardHover: Color(0xFF323232),
    cardBorder: Color(0x0FFFFFFF),
    ctrlBg: Color(0xFF363636),
    ctrlBorder: Color(0x17FFFFFF),
    textPrimary: Color(0xFFF3F3F3),
    textSecondary: Color(0xFF9D9D9D),
    accent: Color(0xFF60CDFF),
    accentHover: Color(0xFF53BFE9),
    accentText: Color(0xFF0D161B),
    danger: Color(0xFFC42B1C),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    toggleOff: Color(0x38FFFFFF),
    toggleKnob: Color(0xFFD4D4D4),
    dimBackdrop: Color(0x8F000000),
  );

  static const Win11Palette light = Win11Palette(
    isDark: false,
    chrome: Color(0xFFF3F3F3),
    chromeHover: Color(0x0D000000),
    chromeActive: Color(0x14000000),
    outerBorder: Color(0x1A000000),
    divider: Color(0x12000000),
    surfaceBg: Color(0xFFFAFAFA),
    dialogBg: Color(0xFFF3F3F3),
    dialogNav: Color(0xFFEEEEEE),
    cardBg: Color(0xFFFFFFFF),
    cardHover: Color(0xFFF7F7F7),
    cardBorder: Color(0x12000000),
    ctrlBg: Color(0xFFFBFBFB),
    ctrlBorder: Color(0x1F000000),
    textPrimary: Color(0xFF1A1A1A),
    textSecondary: Color(0xFF5D5D5D),
    accent: Color(0xFF0067C0),
    accentHover: Color(0xFF005BA9),
    accentText: Color(0xFFFFFFFF),
    danger: Color(0xFFC42B1C),
    success: Color(0xFF107C10),
    warning: Color(0xFF9D5D00),
    toggleOff: Color(0x59000000),
    toggleKnob: Color(0xFFFFFFFF),
    dimBackdrop: Color(0x52000000),
  );

  static const String fontFamily = 'Microsoft YaHei UI';
  static const List<String> fontFallback = ['Segoe UI', 'Microsoft YaHei'];
}
