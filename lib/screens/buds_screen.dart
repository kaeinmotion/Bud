import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/colors.dart';
import '../models/bud_persona.dart';
import '../state/buds_state.dart';
import '../state/chat_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/bud_toast.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import '../services/bud_repository.dart';
import 'create_bud_screen.dart';

class BudsScreen extends StatefulWidget {
  const BudsScreen({super.key});

  @override
  State<BudsScreen> createState() => _BudsScreenState();
}

class _BudsScreenState extends State<BudsScreen> {
  String? _deviceId;

  static const _categories = [
    'Personal',
    'Productivity',
    'Technical',
    'Education',
    'Lifestyle',
    'Healthcare',
  ];

  @override
  void initState() {
    super.initState();
    BudRepository.getOrCreateDeviceId().then((id) {
      if (mounted) setState(() => _deviceId = id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return GradientScaffold(
      appBar: AppBar(
        leading: Builder(
          builder: (ctx) => IconButton(
            icon: HugeIcon(
                icon: HugeIcons.strokeRoundedMenu01,
                color: c.textPrimary,
                size: 24),
            onPressed: () => Scaffold.of(ctx).openDrawer(),
          ),
        ),
        title: Text('Buds',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            icon: HugeIcon(
                icon: HugeIcons.strokeRoundedPencilEdit01,
                color: c.textPrimary,
                size: 22),
            onPressed: () {
              HapticFeedback.selectionClick();
              Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const CreateBudScreen()),
              );
            },
          ),
        ],
      ),
      drawer: const AppDrawer(active: DrawerItem.buds),
      body: Consumer<BudsState>(
        builder: (context, budsState, _) {
          final topPad =
              MediaQuery.of(context).padding.top + kToolbarHeight;

          if (budsState.isLoadingCatalog) {
            return const Center(child: CircularProgressIndicator());
          }

          final isOffline = budsState.catalog.isEmpty;

          if (isOffline) {
            return _OfflineView(
              installed: budsState.installed,
              topPad: topPad,
              deviceId: _deviceId,
            );
          }

          // Online: full marketplace
          final catalogCategories = _categories
              .where((cat) =>
                  budsState.catalog.any((b) => b.category == cat))
              .toList();

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: topPad + 8)),
              for (final category in catalogCategories) ...[
                SliverToBoxAdapter(child: _SectionLabel(category)),
                SliverToBoxAdapter(
                  child: FloatingCard(
                    padding: EdgeInsets.zero,
                    child: _CategorySection(
                      category: category,
                      deviceId: _deviceId,
                      buds: budsState.catalog
                          .where((b) => b.category == category)
                          .toList(),
                    ),
                  ),
                ),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 48)),
            ],
          );
        },
      ),
    );
  }
}

// Offline state: slide-down panel + installed buds list
class _OfflineView extends StatefulWidget {
  final List<BudPersona> installed;
  final double topPad;
  final String? deviceId;
  const _OfflineView({
    required this.installed,
    required this.topPad,
    required this.deviceId,
  });

  @override
  State<_OfflineView> createState() => _OfflineViewState();
}

class _OfflineViewState extends State<_OfflineView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<Offset> _slide;
  late final Animation<double> _fade;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, -1),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Stack(
      children: [
        // Content list
        CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
                child: SizedBox(height: widget.topPad + 52)),
            if (widget.installed.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 32),
                  child: Center(
                    child: Text(
                      'No buds added yet',
                      style: GoogleFonts.poppins(
                          fontSize: 14, color: c.textMuted),
                    ),
                  ),
                ),
              )
            else ...[
              const SliverToBoxAdapter(child: _SectionLabel('My Buds')),
              SliverToBoxAdapter(
                child: FloatingCard(
                  padding: EdgeInsets.zero,
                  child: _CategorySection(
                      category: '', deviceId: widget.deviceId, buds: widget.installed),
                ),
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 48)),
          ],
        ),

        // Offline drawer panel sliding from above
        Positioned(
          top: widget.topPad,
          left: 0,
          right: 0,
          child: SlideTransition(
            position: _slide,
            child: FadeTransition(
              opacity: _fade,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E1E2C)
                      : const Color(0xFFF0F0F8),
                  borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(18)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 20,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: c.surfaceHigh,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Center(
                        child: HugeIcon(
                          icon: HugeIcons.strokeRoundedWifi02,
                          color: c.textMuted,
                          size: 18,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'You are offline',
                            style: GoogleFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                          Text(
                            'Showing your added buds only',
                            style: GoogleFonts.poppins(
                              fontSize: 11,
                              color: c.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 6),
      child: Text(
        text.toUpperCase(),
        style: GoogleFonts.poppins(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: BudsColors.of(context).textMuted,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

class _CategorySection extends StatelessWidget {
  final String category;
  final List<BudPersona> buds;
  final String? deviceId;
  const _CategorySection({
    required this.category,
    required this.buds,
    required this.deviceId,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < buds.length; i++) ...[
          _BudRow(bud: buds[i], deviceId: deviceId),
          if (i < buds.length - 1)
            const Divider(height: 1, indent: 48, endIndent: 0),
        ],
      ],
    );
  }
}

class _BudRow extends StatelessWidget {
  final BudPersona bud;
  final String? deviceId;
  const _BudRow({required this.bud, required this.deviceId});

  @override
  Widget build(BuildContext context) {
    final budsState = context.watch<BudsState>();
    final c = BudsColors.of(context);
    final isActive = budsState.isActive(bud.id);
    final isInstalled = budsState.isInstalled(bud.id);

    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        _showDetail(context, budsState, isInstalled, isActive);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            HugeIcon(icon: bud.icon, color: c.textMuted, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    bud.name,
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color:
                          isActive ? BudsColors.primary : c.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    bud.tagline,
                    style: GoogleFonts.poppins(
                        fontSize: 12, color: c.textMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _trailing(context, budsState, isInstalled, isActive),
          ],
        ),
      ),
    );
  }

  Widget _trailing(BuildContext context, BudsState buds, bool isInstalled,
      bool isActive) {
    final chat = context.read<ChatState>();

    if (isActive) {
      return const HugeIcon(
        icon: HugeIcons.strokeRoundedCheckmarkCircle01,
        color: BudsColors.primary,
        size: 20,
      );
    }

    if (isInstalled) {
      return SizedBox(
        height: 30,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: BudsColors.primary,
            side: const BorderSide(color: BudsColors.primary),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8)),
            textStyle: GoogleFonts.poppins(
                fontSize: 12, fontWeight: FontWeight.w600),
          ),
          onPressed: () {
            HapticFeedback.lightImpact();
            buds.setActive(bud.id);
            chat.activeBud = bud;
          },
          child: const Text('Use'),
        ),
      );
    }

    return SizedBox(
      height: 30,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: BudsColors.primary,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8)),
          textStyle: GoogleFonts.poppins(
              fontSize: 12, fontWeight: FontWeight.w600),
        ),
        onPressed: () {
          HapticFeedback.mediumImpact();
          buds.install(bud.id);
        },
        child: const Text('Add'),
      ),
    );
  }

  void _reportBud(BuildContext context, BuildContext sheetCtx) {
    Navigator.of(sheetCtx).pop();
    final c = BudsColors.of(context);
    final reasons = [
      'Harmful or dangerous content',
      'Misleading or deceptive',
      'Spam or low quality',
      'Inappropriate for all ages',
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                    color: c.surfaceHigh,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            Text('Report Bud',
                style: GoogleFonts.poppins(
                    fontSize: 16, fontWeight: FontWeight.w700, color: c.textPrimary)),
            const SizedBox(height: 4),
            Text('Select a reason',
                style: GoogleFonts.poppins(fontSize: 13, color: c.textMuted)),
            const SizedBox(height: 16),
            for (final reason in reasons)
              InkWell(
                onTap: () {
                  HapticFeedback.lightImpact();
                  BudRepository.reportBud(bud.id, reason);
                  Navigator.pop(context);
                  BudToast.show(context, 'Report submitted');
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(reason,
                      style: GoogleFonts.poppins(
                          fontSize: 14, color: c.textPrimary)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _showDetail(BuildContext context, BudsState buds, bool isInstalled,
      bool isActive) {
    final c = BudsColors.of(context);
    final chat = context.read<ChatState>();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.48,
        minChildSize: 0.3,
        maxChildSize: 0.85,
        builder: (sheetCtx, controller) => Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: c.surfaceHigh,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  HugeIcon(icon: bud.icon, color: c.textMuted, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      bud.name,
                      style: GoogleFonts.poppins(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                bud.tagline,
                style:
                    GoogleFonts.poppins(fontSize: 13, color: c.textMuted),
              ),
              const SizedBox(height: 12),
              Text(
                bud.description,
                style: GoogleFonts.poppins(
                    fontSize: 13.5, color: c.textPrimary, height: 1.6),
              ),
              const SizedBox(height: 24),
              if (isInstalled) ...[
                if (bud.publisherId != null &&
                    bud.publisherId == deviceId) ...[
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: BudsColors.primary,
                        side: const BorderSide(color: BudsColors.primary),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        textStyle: GoogleFonts.poppins(
                            fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        Navigator.of(sheetCtx).pop();
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CreateBudScreen(editBud: bud),
                          ),
                        );
                      },
                      child: const Text('Edit'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: BudsColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        textStyle: GoogleFonts.poppins(
                            fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      onPressed: () async {
                        HapticFeedback.mediumImpact();
                        await buds.publishToMarket(bud);
                        if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                      },
                      child: const Text('Publish to Community'),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (bud.publisherId == null || bud.publisherId != deviceId)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: c.textMuted,
                      textStyle: GoogleFonts.poppins(
                          fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                    onPressed: () => _reportBud(context, sheetCtx),
                    child: const Text('Report this Bud'),
                  ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: BudsColors.error,
                    textStyle: GoogleFonts.poppins(
                        fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    if (isActive) {
                      buds.setActive(null);
                      chat.activeBud = null;
                    }
                    buds.uninstall(bud.id);
                    Navigator.of(sheetCtx).pop();
                  },
                  child: const Text('Remove'),
                ),
              ]
              else ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: BudsColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      textStyle: GoogleFonts.poppins(
                          fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    onPressed: () {
                      HapticFeedback.mediumImpact();
                      buds.install(bud.id);
                      Navigator.of(sheetCtx).pop();
                    },
                    child: const Text('Add'),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: c.textMuted,
                    textStyle: GoogleFonts.poppins(
                        fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  onPressed: () => _reportBud(context, sheetCtx),
                  child: const Text('Report this Bud'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
