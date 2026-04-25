import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import '../app/colors.dart';
import '../widgets/app_drawer.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';

class BudsScreen extends StatelessWidget {
  const BudsScreen({super.key});

  static const _agents = [
    _Agent('Code Buddy', 'Writes & reviews code', Color(0xFF4F8EF7), HugeIcons.strokeRoundedCode),
    _Agent('Writer', 'Drafts & edits text', Color(0xFF9B59B6), HugeIcons.strokeRoundedPencilEdit01),
    _Agent('Translator', 'Translates any language', Color(0xFF27AE60), HugeIcons.strokeRoundedTranslate),
    _Agent('Tutor', 'Explains concepts clearly', Color(0xFFE67E22), HugeIcons.strokeRoundedMortarboard01),
  ];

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
      body: ListView(
        padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + kToolbarHeight + 12,
          left: 16,
          right: 16,
          bottom: 32,
        ),
        children: [
          _ComingSoonBanner(),
          const SizedBox(height: 16),
          ..._agents.map((a) => _AgentCard(agent: a)),
        ],
      ),
    );
  }
}

class _ComingSoonBanner extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: BudsColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Center(
              child: HugeIcon(icon: HugeIcons.strokeRoundedRocket01, color: BudsColors.primary, size: 20),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Bud Marketplace',
                    style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
                Text('Specialized agents, coming soon.',
                    style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: BudsColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text('Soon',
                style: GoogleFonts.poppins(color: BudsColors.primary, fontSize: 11, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class _Agent {
  final String name;
  final String description;
  final Color color;
  final List<List<dynamic>> icon;

  const _Agent(this.name, this.description, this.color, this.icon);
}

class _AgentCard extends StatelessWidget {
  final _Agent agent;
  const _AgentCard({required this.agent});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: agent.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Center(
                child: HugeIcon(icon: agent.icon, color: agent.color, size: 21),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(agent.name,
                      style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
                  Text(agent.description,
                      style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: c.surfaceHigh,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: c.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  HugeIcon(icon: HugeIcons.strokeRoundedLockKey, color: c.textMuted, size: 12),
                  const SizedBox(width: 4),
                  Text('Soon', style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11, fontWeight: FontWeight.w500)),
                ],
              ),
            ),
          ],
        ),
      );
  }
}
