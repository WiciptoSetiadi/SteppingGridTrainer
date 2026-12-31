import 'package:flutter/material.dart';

/// Semantic color palette supporting both the team-approved standard theme
/// (exact forest green & cream identity) and a structured WCAG AAA-targeted
/// high-contrast theme replacing the previous global ColorFiltered matrix.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  final Color canvas;
  final Color surface;
  final Color textPrimary;
  final Color textMuted;
  final Color primary;
  final Color onPrimary;
  final Color heroSurface;
  final Color onHero;
  final Color heroAccent;
  final Color onHeroAccent;
  final Color softGreen;
  final Color soft;
  final Color border;
  final Color warningBg;
  final Color warningBorder;
  final Color warningFg;
  final Color errorBg;
  final Color errorFg;
  final Color infoBg;
  final Color infoFg;
  final Color neutralBg;
  final Color neutralFg;
  final bool isHighContrast;

  const AppPalette({
    required this.canvas,
    required this.surface,
    required this.textPrimary,
    required this.textMuted,
    required this.primary,
    required this.onPrimary,
    required this.heroSurface,
    required this.onHero,
    required this.heroAccent,
    required this.onHeroAccent,
    required this.softGreen,
    required this.soft,
    required this.border,
    required this.warningBg,
    required this.warningBorder,
    required this.warningFg,
    required this.errorBg,
    required this.errorFg,
    required this.infoBg,
    required this.infoFg,
    required this.neutralBg,
    required this.neutralFg,
    this.isHighContrast = false,
  });

  /// Exact existing team-approved standard identity (preserved 1:1).
  static const standard = AppPalette(
    canvas: Color(0xFFF7F7F1),
    surface: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF193A35),
    textMuted: Color(0xFF586D66),
    primary: Color(0xFF126C5B),
    onPrimary: Color(0xFFFFFFFF),
    heroSurface: Color(0xFF104D42),
    onHero: Color(0xFFFFFFFF),
    heroAccent: Color(0xFFD9EDB5),
    onHeroAccent: Color(0xFF193A35),
    softGreen: Color(0xFFE8F2E9),
    soft: Color(0xFFF0F3EB),
    border: Color(0xFFDFE7DD),
    warningBg: Color(0xFFFFF7ED),
    warningBorder: Color(0xFFFED7AA),
    warningFg: Color(0xFF9A3412),
    errorBg: Color(0xFFFEE2E2),
    errorFg: Color(0xFFB91C1C),
    infoBg: Color(0xFFDBEAFE),
    infoFg: Color(0xFF1D4ED8),
    neutralBg: Color(0xFFE5E7EB),
    neutralFg: Color(0xFF4B5563),
    isHighContrast: false,
  );

  /// Structured high-contrast light theme targeting >=7:1 on normal text pairs.
  static const highContrast = AppPalette(
    canvas: Color(0xFFFFFFFF),
    surface: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF0A1412),
    textMuted: Color(0xFF1F2D2A),
    primary: Color(0xFF0B4A3E),
    onPrimary: Color(0xFFFFFFFF),
    heroSurface: Color(0xFF072F27),
    onHero: Color(0xFFFFFFFF),
    heroAccent: Color(0xFFD9EDB5),
    onHeroAccent: Color(0xFF0A1412),
    softGreen: Color(0xFFE4F1E8),
    soft: Color(0xFFEBF0EC),
    border: Color(0xFF193A35),
    warningBg: Color(0xFFFFF7ED),
    warningBorder: Color(0xFF7C2D12),
    warningFg: Color(0xFF7C2D12),
    errorBg: Color(0xFFFEE2E2),
    errorFg: Color(0xFF8F1616),
    infoBg: Color(0xFFDBEAFE),
    infoFg: Color(0xFF1E3A8A),
    neutralBg: Color(0xFFE5E7EB),
    neutralFg: Color(0xFF1F2937),
    isHighContrast: true,
  );

  static AppPalette of(BuildContext context) =>
      Theme.of(context).extension<AppPalette>() ?? standard;

  @override
  AppPalette copyWith({bool? isHighContrast}) => this;

  @override
  AppPalette lerp(covariant ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return t < 0.5 ? this : other;
  }
}
