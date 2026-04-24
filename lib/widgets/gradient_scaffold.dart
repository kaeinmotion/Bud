import 'dart:ui';
import 'package:flutter/material.dart';
import '../app/colors.dart';

class GradientScaffold extends StatelessWidget {
  final Widget body;
  final AppBar? appBar;
  final Widget? drawer;
  final Widget? floatingActionButton;
  final FloatingActionButtonLocation? floatingActionButtonLocation;

  const GradientScaffold({
    super.key,
    required this.body,
    this.appBar,
    this.drawer,
    this.floatingActionButton,
    this.floatingActionButtonLocation,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: c.background,
      extendBodyBehindAppBar: true,
      appBar: appBar,
      drawer: drawer,
      floatingActionButton: floatingActionButton,
      floatingActionButtonLocation: floatingActionButtonLocation,
      body: Stack(
        children: [
          // Bottom-left orb
          Positioned(
            bottom: -120,
            left: -120,
            child: _GradientOrb(
              color: c.gradientAccent,
              opacity: isDark ? 0.55 : 0.45,
            ),
          ),
          // Top-right orb
          Positioned(
            top: -160,
            right: -140,
            child: _GradientOrb(
              color: isDark ? const Color(0xFF3B2A7A) : const Color(0xFF7EB3F8),
              opacity: isDark ? 0.45 : 0.35,
            ),
          ),
          // Subtle mid accent
          Positioned(
            top: MediaQuery.of(context).size.height * 0.35,
            left: MediaQuery.of(context).size.width * 0.15,
            child: _GradientOrb(
              color: BudsColors.primary,
              opacity: isDark ? 0.08 : 0.06,
              sizeFactor: 0.5,
            ),
          ),
          body,
          // Glass app bar overlay
          if (appBar != null)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.of(context).padding.top + kToolbarHeight,
              child: ClipRect(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                  child: Container(
                    color: c.background.withValues(alpha: isDark ? 0.28 : 0.55),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _GradientOrb extends StatelessWidget {
  final Color color;
  final double opacity;
  final double sizeFactor;

  const _GradientOrb({
    required this.color,
    required this.opacity,
    this.sizeFactor = 1.0,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size.width * 1.1 * sizeFactor;
    return ImageFiltered(
      imageFilter: ImageFilter.blur(sigmaX: 60, sigmaY: 60),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: opacity),
              color.withValues(alpha: opacity * 0.55),
              color.withValues(alpha: opacity * 0.18),
              Colors.transparent,
            ],
            stops: const [0.0, 0.35, 0.65, 1.0],
          ),
        ),
      ),
    );
  }
}
