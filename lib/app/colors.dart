import 'package:flutter/material.dart';

class BudsColors extends ThemeExtension<BudsColors> {
  final Color background;
  final Color surface;
  final Color surfaceHigh;
  final Color textPrimary;
  final Color textMuted;
  final Color border;
  final Color gradientAccent;

  // Theme-independent constants
  static const primary = Color(0xFF4F8EF7);
  static const primaryMuted = Color(0xFF2D5BAF);
  static const error = Color(0xFFEF5350);
  static const success = Color(0xFF4CAF8A);

  const BudsColors({
    required this.background,
    required this.surface,
    required this.surfaceHigh,
    required this.textPrimary,
    required this.textMuted,
    required this.border,
    required this.gradientAccent,
  });

  static const dark = BudsColors(
    background: Color(0xFF0A0A14),
    surface: Color(0xFF141428),
    surfaceHigh: Color(0xFF1E1E38),
    textPrimary: Color(0xFFEEEEFF),
    textMuted: Color(0xFF8888AA),
    border: Color(0xFF2A2A45),
    gradientAccent: Color(0xFF1A3A6B),
  );

  static const light = BudsColors(
    background: Color(0xFFF2F4FB),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFF0F2F9),
    textPrimary: Color(0xFF1A1A2E),
    textMuted: Color(0xFF6B6B8A),
    border: Color(0xFFDDE2EF),
    gradientAccent: Color(0xFFBDD4F8),
  );

  static BudsColors of(BuildContext context) =>
      Theme.of(context).extension<BudsColors>() ?? dark;

  String get logoAsset => 'assets/logo2.svg';

  Color logoColor(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFFFFFFFF) : const Color(0xFF0A0A14);
  }

  @override
  BudsColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceHigh,
    Color? textPrimary,
    Color? textMuted,
    Color? border,
    Color? gradientAccent,
  }) =>
      BudsColors(
        background: background ?? this.background,
        surface: surface ?? this.surface,
        surfaceHigh: surfaceHigh ?? this.surfaceHigh,
        textPrimary: textPrimary ?? this.textPrimary,
        textMuted: textMuted ?? this.textMuted,
        border: border ?? this.border,
        gradientAccent: gradientAccent ?? this.gradientAccent,
      );

  @override
  BudsColors lerp(BudsColors? other, double t) {
    if (other == null) return this;
    return BudsColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceHigh: Color.lerp(surfaceHigh, other.surfaceHigh, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      border: Color.lerp(border, other.border, t)!,
      gradientAccent: Color.lerp(gradientAccent, other.gradientAccent, t)!,
    );
  }
}
