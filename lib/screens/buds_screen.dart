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
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedMenu01,
              color: c.textPrimary,
              size: 24,
            ),
            onPressed: () => Scaffold.of(ctx).openDrawer(),
          ),
        ),
        title: Text('Buds',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      drawer: const AppDrawer(active: DrawerItem.buds),
      body: ListView(
        padding: EdgeInsets.only(
            top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
            bottom: 32),
        children: [
          FloatingCard(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: BudsColors.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: BudsColors.primary.withValues(alpha: 0.4)),
                  ),
                  child: Text('Coming Soon',
                      style: GoogleFonts.poppins(
                          color: BudsColors.primary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Bud Marketplace',
                    style: GoogleFonts.poppins(
                      color: c.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          ..._agents.map((a) => _AgentCard(agent: a)),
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
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: agent.color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Center(
              child: HugeIcon(icon: agent.icon, color: agent.color, size: 22),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(agent.name,
                    style: GoogleFonts.poppins(
                        color: c.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
                Text(agent.description,
                    style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
              ],
            ),
          ),
          OutlinedButton(
            onPressed: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Available soon')),
              );
            },
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }
}
