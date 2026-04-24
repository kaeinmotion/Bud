import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import '../app/colors.dart';
import '../widgets/app_drawer.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';

class AppInfoScreen extends StatelessWidget {
  const AppInfoScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final logoAsset = c.logoAsset(context);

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
        title: Text('App Info',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      drawer: const AppDrawer(active: DrawerItem.appInfo),
      body: ListView(
        padding: EdgeInsets.only(
            top: MediaQuery.of(context).padding.top + kToolbarHeight + 16,
            bottom: 32),
        children: [
          Center(
            child: Column(
              children: [
                // Logo — no background container
                SvgPicture.asset(logoAsset, width: 72, height: 72, fit: BoxFit.contain),
                const SizedBox(height: 12),
                Text('Buds',
                    style: GoogleFonts.poppins(
                        color: c.textPrimary,
                        fontSize: 22,
                        fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('Version 1.0.0',
                    style: GoogleFonts.poppins(
                        color: c.textMuted, fontSize: 13)),
              ],
            ),
          ),
          const SizedBox(height: 28),
          FloatingCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                const _InfoRow(
                  icon: HugeIcons.strokeRoundedInformationCircle,
                  label: 'Version',
                  value: '1.0.0',
                ),
                Divider(height: 1, color: c.border),
                const _InfoRow(
                  icon: HugeIcons.strokeRoundedPackage,
                  label: 'Build',
                  value: '1',
                ),
                Divider(height: 1, color: c.border),
                const _InfoRow(
                  icon: HugeIcons.strokeRoundedCopyright,
                  label: 'Owner',
                  value: 'Klyne Chrysler',
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          FloatingCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _LinkRow(
                  icon: HugeIcons.strokeRoundedShield01,
                  label: 'Privacy Policy',
                  onTap: () => _dialog(context, 'Privacy Policy',
                      'Buds processes all data locally on your device. No data is transmitted to external servers.'),
                ),
                Divider(height: 1, color: c.border),
                _LinkRow(
                  icon: HugeIcons.strokeRoundedFile01,
                  label: 'Terms of Use',
                  onTap: () => _dialog(context, 'Terms of Use',
                      'Buds is provided as-is for personal, non-commercial use. Model weights are subject to their respective licenses.'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _dialog(BuildContext context, String title, String body) {
    final c = BudsColors.of(context);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title,
            style: GoogleFonts.poppins(
                color: c.textPrimary, fontWeight: FontWeight.w600)),
        content: Text(body,
            style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('OK',
                style: GoogleFonts.poppins(color: BudsColors.primary)),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final String value;

  const _InfoRow({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          HugeIcon(icon: icon, color: c.textMuted, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label,
                style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14)),
          ),
          Text(value,
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
        ],
      ),
    );
  }
}

class _LinkRow extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final VoidCallback onTap;

  const _LinkRow({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            HugeIcon(icon: icon, color: c.textMuted, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label,
                  style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14)),
            ),
            HugeIcon(
              icon: HugeIcons.strokeRoundedArrowRight01,
              color: c.textMuted,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }
}
