import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../app/colors.dart';
import '../screens/chat_screen.dart';
import '../state/chat_state.dart';

class GradientScaffold extends StatefulWidget {
  final Widget body;
  final AppBar? appBar;
  final Widget? drawer;
  final Widget? floatingActionButton;
  final FloatingActionButtonLocation? floatingActionButtonLocation;
  final double gradientOpacity;
  // When true (ChatScreen only), suppress the "AI is responding" return banner.
  final bool isChatScreen;

  const GradientScaffold({
    super.key,
    required this.body,
    this.appBar,
    this.drawer,
    this.floatingActionButton,
    this.floatingActionButtonLocation,
    this.gradientOpacity = 1.0,
    this.isChatScreen = false,
  });

  @override
  State<GradientScaffold> createState() => _GradientScaffoldState();
}

class _GradientScaffoldState extends State<GradientScaffold>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blurCtrl;

  @override
  void initState() {
    super.initState();
    _blurCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
  }

  @override
  void dispose() {
    _blurCtrl.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    final shouldBlur = n.metrics.pixels > 0;
    if (shouldBlur) {
      if (!_blurCtrl.isCompleted) _blurCtrl.forward();
    } else {
      if (!_blurCtrl.isDismissed) _blurCtrl.reverse();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: Colors.transparent,
      extendBodyBehindAppBar: true,
      appBar: widget.appBar,
      drawer: widget.drawer,
      floatingActionButton: widget.floatingActionButton,
      floatingActionButtonLocation: widget.floatingActionButtonLocation,
      body: Stack(
        children: [
          // Solid base so screens that clip gradient still have a background.
          Positioned.fill(child: ColoredBox(color: c.background)),
          AnimatedOpacity(
            opacity: widget.gradientOpacity,
            duration: const Duration(milliseconds: 600),
            child: Stack(
              children: [
                Positioned(
                  bottom: -120,
                  left: -120,
                  child: _GradientOrb(
                    color: c.gradientAccent,
                    opacity: isDark ? 0.55 : 0.45,
                  ),
                ),
                Positioned(
                  top: -160,
                  right: -140,
                  child: _GradientOrb(
                    color: isDark
                        ? const Color(0xFF3B2A7A)
                        : const Color(0xFF7EB3F8),
                    opacity: isDark ? 0.45 : 0.35,
                  ),
                ),
                Positioned(
                  top: MediaQuery.of(context).size.height * 0.35,
                  left: MediaQuery.of(context).size.width * 0.15,
                  child: _GradientOrb(
                    color: BudsColors.primary,
                    opacity: isDark ? 0.08 : 0.06,
                    sizeFactor: 0.5,
                  ),
                ),
              ],
            ),
          ),
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: widget.body,
          ),
          if (!widget.isChatScreen)
            Selector<ChatState, bool>(
              selector: (_, chat) => chat.isGenerating,
              builder: (ctx, isGenerating, _) => AnimatedSlide(
                offset: isGenerating ? Offset.zero : const Offset(0, 1.5),
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: isGenerating ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.of(ctx).padding.bottom + 16,
                        left: 24,
                        right: 24,
                      ),
                      child: _GeneratingReturnBanner(
                        onTap: () => Navigator.pushReplacement(
                          ctx,
                          PageRouteBuilder(
                            pageBuilder: (_, __, ___) => const ChatScreen(),
                            transitionsBuilder: (_, anim, __, child) =>
                                FadeTransition(opacity: anim, child: child),
                            transitionDuration: const Duration(milliseconds: 200),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (widget.appBar != null)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.of(context).padding.top + kToolbarHeight,
              child: AnimatedBuilder(
                animation: _blurCtrl,
                builder: (context, _) {
                  final t = _blurCtrl.value;
                  if (t == 0) return const SizedBox.shrink();
                  return ClipRect(
                    child: BackdropFilter(
                      filter: ImageFilter.blur(
                        sigmaX: t * 24,
                        sigmaY: t * 24,
                      ),
                      child: Container(
                        color: c.background.withValues(
                          alpha: t * (isDark ? 0.28 : 0.55),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _GeneratingReturnBanner extends StatelessWidget {
  final VoidCallback onTap;
  const _GeneratingReturnBanner({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 13),
        decoration: BoxDecoration(
          color: BudsColors.primary,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: BudsColors.primary.withValues(alpha: 0.35),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Text(
          'Go back to chat',
          style: GoogleFonts.poppins(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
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
