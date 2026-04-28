import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/bud_catalog.dart';
import '../app/colors.dart';
import '../models/bud_persona.dart';
import '../state/buds_state.dart';
import '../state/chat_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';

class BudsScreen extends StatelessWidget {
  const BudsScreen({super.key});

  static const _categories = ['Productivity', 'Technical', 'Education', 'Lifestyle'];

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return GradientScaffold(
      appBar: AppBar(
        leading: Builder(
          builder: (ctx) => IconButton(
            icon: HugeIcon(icon: HugeIcons.strokeRoundedMenu01, color: c.textPrimary, size: 24),
            onPressed: () => Scaffold.of(ctx).openDrawer(),
          ),
        ),
        title: Text('Buds', style: GoogleFonts.poppins(fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      drawer: const AppDrawer(active: DrawerItem.buds),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(
              height: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
            ),
          ),
          for (final category in _categories) ...[
            SliverToBoxAdapter(child: _SectionLabel(category)),
            SliverToBoxAdapter(
              child: FloatingCard(
                padding: EdgeInsets.zero,
                child: _CategorySection(category: category),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 48)),
        ],
      ),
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
  const _CategorySection({required this.category});

  @override
  Widget build(BuildContext context) {
    final buds = budCatalog.where((b) => b.category == category).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < buds.length; i++) ...[
          _BudRow(bud: buds[i]),
          if (i < buds.length - 1)
            const Divider(height: 1, indent: 48, endIndent: 0),
        ],
      ],
    );
  }
}

class _BudRow extends StatelessWidget {
  final BudPersona bud;
  const _BudRow({required this.bud});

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
                      color: isActive ? BudsColors.primary : c.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    bud.tagline,
                    style: GoogleFonts.poppins(fontSize: 12, color: c.textMuted),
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

  Widget _trailing(BuildContext context, BudsState buds, bool isInstalled, bool isActive) {
    final chat = context.read<ChatState>();

    if (isActive) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const HugeIcon(icon: HugeIcons.strokeRoundedCheckmarkCircle01, color: BudsColors.primary, size: 16),
          const SizedBox(width: 4),
          Text(
            'Active',
            style: GoogleFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: BudsColors.primary,
            ),
          ),
        ],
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
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            textStyle: GoogleFonts.poppins(fontSize: 12, fontWeight: FontWeight.w600),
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
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: GoogleFonts.poppins(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        onPressed: () {
          HapticFeedback.mediumImpact();
          buds.install(bud.id);
        },
        child: const Text('Add'),
      ),
    );
  }

  void _showDetail(BuildContext context, BudsState buds, bool isInstalled, bool isActive) {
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
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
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
                style: GoogleFonts.poppins(fontSize: 13, color: c.textMuted),
              ),
              const SizedBox(height: 12),
              Text(
                bud.description,
                style: GoogleFonts.poppins(fontSize: 13.5, color: c.textPrimary, height: 1.6),
              ),
              const SizedBox(height: 24),
              if (isInstalled)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: BudsColors.error,
                    textStyle: GoogleFonts.poppins(fontSize: 13, fontWeight: FontWeight.w500),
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
                )
              else
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: BudsColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      textStyle: GoogleFonts.poppins(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    onPressed: () {
                      HapticFeedback.mediumImpact();
                      buds.install(bud.id);
                      Navigator.of(sheetCtx).pop();
                    },
                    child: const Text('Add to my buds'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
