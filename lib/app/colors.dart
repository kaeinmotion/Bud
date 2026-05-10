import 'package:flutter/material.dart';

class BudsColors extends ThemeExtension<BudsColors> {
  // ── Dynamic (theme-dependent) slots ──────────────────────────────────────
  final Color background;
  final Color surface;
  final Color surfaceHigh;
  final Color textPrimary;
  final Color textMuted;
  final Color border;
  final Color gradientAccent;

  // ── Full design-system palette ────────────────────────────────────────────

  // Lavender scale
  static const screenLavender       = Color(0xFFD4C0FB);
  static const screenLavender2      = Color(0xFFD4C0FD);
  static const screenLavender3      = Color(0xFFD5C1FC);
  static const screenLavenderBright = Color(0xFFD6C2FE);
  static const lavenderShadow       = Color(0xFFD6C3FA);
  static const mutedLavender        = Color(0xFFD5C3F2);
  static const pillLavender         = Color(0xFFEBE1FA);
  static const sliderTrack          = Color(0xFFD0C2DF);
  static const lightMutedPurple     = Color(0xFFDED1F0);

  // Purple / brand
  static const chipPurple      = Color(0xFF986EF2);
  static const primary         = Color(0xFF835ADD);
  static const primaryDeep     = Color(0xFF8168CC);
  static const chipPurpleLight = Color(0xFFCEB8FA);

  // Warm neutrals
  static const white      = Color(0xFFFFFFFE);
  static const offWhite   = Color(0xFFF9F8FA);
  static const cream      = Color(0xFFFDEDDF);
  static const peachCream = Color(0xFFF6D1B6);
  static const tan        = Color(0xFFFCD390);
  static const tanShadow  = Color(0xFFEAB88E);

  // Coral / red
  static const coral       = Color(0xFFFA8877);
  static const orangeCoral = Color(0xFFFB8155);
  static const error       = Color(0xFFFB5C4E);
  static const darkCoral   = Color(0xFFE0645A);
  static const softPink    = Color(0xFFE19B9F);

  // Other accents
  static const cyanCard    = Color(0xFFC2E3FD);
  static const success     = Color(0xFF4DA168);
  static const forestGreen = Color(0xFF183F35);
  static const bearBrown   = Color(0xFF855B47);

  // Neutrals
  static const black          = Color(0xFF010101);
  static const nearBlack      = Color(0xFF1E1D1C);
  static const softBlack      = Color(0xFF211F24);
  static const deepBlack      = Color(0xFF06030E);
  static const redBlackShadow = Color(0xFF1B0E0F);
  static const darkGray       = Color(0xFF47424B);
  static const mediumGray     = Color(0xFF807A8C);
  static const lightGray      = Color(0xFFACA7B9);

  // Legacy alias
  static const primaryMuted = primaryDeep;

  // ── Themes ────────────────────────────────────────────────────────────────

  static const dark = BudsColors(
    background:    deepBlack,
    surface:       nearBlack,
    surfaceHigh:   softBlack,
    textPrimary:   white,
    textMuted:     lightGray,
    border:        darkGray,
    gradientAccent: primaryDeep,
  );

  static const light = BudsColors(
    background:    offWhite,
    surface:       white,
    surfaceHigh:   pillLavender,
    textPrimary:   nearBlack,
    textMuted:     mediumGray,
    border:        screenLavender,
    gradientAccent: screenLavender3,
  );

  const BudsColors({
    required this.background,
    required this.surface,
    required this.surfaceHigh,
    required this.textPrimary,
    required this.textMuted,
    required this.border,
    required this.gradientAccent,
  });

  static BudsColors of(BuildContext context) =>
      Theme.of(context).extension<BudsColors>() ?? dark;

  String get logoAsset => 'assets/logo2.svg';

  Color logoColor(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? white : nearBlack;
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
        background:    background    ?? this.background,
        surface:       surface       ?? this.surface,
        surfaceHigh:   surfaceHigh   ?? this.surfaceHigh,
        textPrimary:   textPrimary   ?? this.textPrimary,
        textMuted:     textMuted     ?? this.textMuted,
        border:        border        ?? this.border,
        gradientAccent: gradientAccent ?? this.gradientAccent,
      );

  @override
  BudsColors lerp(BudsColors? other, double t) {
    if (other == null) return this;
    return BudsColors(
      background:    Color.lerp(background,    other.background,    t)!,
      surface:       Color.lerp(surface,       other.surface,       t)!,
      surfaceHigh:   Color.lerp(surfaceHigh,   other.surfaceHigh,   t)!,
      textPrimary:   Color.lerp(textPrimary,   other.textPrimary,   t)!,
      textMuted:     Color.lerp(textMuted,     other.textMuted,     t)!,
      border:        Color.lerp(border,        other.border,        t)!,
      gradientAccent: Color.lerp(gradientAccent, other.gradientAccent, t)!,
    );
  }
}
