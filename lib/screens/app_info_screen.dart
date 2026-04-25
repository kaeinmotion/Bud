import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:url_launcher/url_launcher.dart';
import '../app/colors.dart';
import '../widgets/app_drawer.dart';
import '../widgets/gradient_scaffold.dart';

class AppInfoScreen extends StatelessWidget {
  const AppInfoScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final logoColor = ColorFilter.mode(c.logoColor(context), BlendMode.srcIn);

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
        title: Text('About',
            style:
                GoogleFonts.poppins(fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      drawer: const AppDrawer(active: DrawerItem.appInfo),
      body: ListView(
        padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + kToolbarHeight + 24,
          left: 20,
          right: 20,
          bottom: 40,
        ),
        children: [
          // Hero
          Column(
            children: [
              SvgPicture.asset(c.logoAsset,
                  width: 64, height: 64, colorFilter: logoColor),
              const SizedBox(height: 12),
              Text('Bud',
                  style: GoogleFonts.poppins(
                      color: c.textPrimary,
                      fontSize: 24,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('Version 1.0.0',
                  style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
              const SizedBox(height: 4),
              Text('On-device AI.',
                  style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 28),

          // Info card
          _Card(
            children: [
              const _Row(
                  icon: HugeIcons.strokeRoundedInformationCircle,
                  label: 'Version',
                  value: '1.0.0'),
              _Divider(c),
              const _Row(
                  icon: HugeIcons.strokeRoundedPackage,
                  label: 'Build',
                  value: '1'),
              _Divider(c),
              _TappableRow(
                icon: HugeIcons.strokeRoundedCopyright,
                label: 'Developer',
                value: 'Klyne Chrysler',
                onTap: () => launchUrl(
                    Uri.parse('https://www.linkedin.com/in/klynechrysler/'),
                    mode: LaunchMode.externalApplication),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Legal card
          _Card(
            children: [
              _TappableRow(
                icon: HugeIcons.strokeRoundedShield01,
                label: 'Privacy Policy',
                onTap: () =>
                    _showModal(context, 'Privacy Policy', _privacyPolicy),
              ),
              _Divider(c),
              _TappableRow(
                icon: HugeIcons.strokeRoundedFile01,
                label: 'Terms of Use',
                onTap: () => _showModal(context, 'Terms of Use', _termsOfUse),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Footer
          Center(
            child: Text(
              'Made in Philippines',
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  void _showModal(BuildContext context, String title, String body) {
    final c = BudsColors.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        maxChildSize: 0.9,
        builder: (_, ctrl) => Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                      color: c.border, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 20),
              Text(title,
                  style: GoogleFonts.poppins(
                      color: c.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  controller: ctrl,
                  child: Text(body,
                      style: GoogleFonts.poppins(
                          color: c.textMuted, fontSize: 13, height: 1.7)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static const _privacyPolicy = '''
Bud is a fully offline AI assistant. All processing happens on your device.

Data we do NOT collect:
• Your conversations or chat history
• Personal information of any kind
• Usage analytics or telemetry
• Device identifiers

Network access:
Bud connects to HuggingFace (huggingface.co) only to browse and download AI models you choose. No conversation data is ever sent.

Model files:
Downloaded models are stored privately in your device's application storage, not accessible through the Files app.

Third-party models:
Model weights downloaded from HuggingFace are subject to their respective licenses and the policies of their creators.

Contact: klyne@inventivlabs.io''';

  static const _termsOfUse = '''
By using Bud, you agree to the following:

1. Personal use
Bud is provided for personal, non-commercial use. You may not redistribute or repackage the app.

2. Model licenses
AI models you download are governed by their respective licenses from their original authors. Bud is not responsible for model outputs.

3. No warranty
Bud is provided "as-is" without warranties of any kind. AI responses may be inaccurate — do not rely on them for medical, legal, or safety decisions.

4. User responsibility
You are responsible for complying with applicable laws when using AI-generated content.

5. Changes
Terms may be updated with new app versions.

Contact: klyne@inventivlabs.io''';

}

// ── Shared widgets ──────────────────────────────────────────────────────────────

class _Card extends StatelessWidget {
  final List<Widget> children;
  const _Card({required this.children});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border, width: 0.8),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 2))
        ],
      ),
      child: Column(children: children),
    );
  }
}

class _Divider extends StatelessWidget {
  final BudsColors c;
  const _Divider(this.c);

  @override
  Widget build(BuildContext context) =>
      Divider(height: 1, indent: 16, endIndent: 16, color: c.border);
}

class _Row extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final String value;
  const _Row({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          HugeIcon(icon: icon, color: c.textMuted, size: 18),
          const SizedBox(width: 12),
          Expanded(
              child: Text(label,
                  style:
                      GoogleFonts.poppins(color: c.textPrimary, fontSize: 14))),
          Text(value,
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
        ],
      ),
    );
  }
}

class _TappableRow extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final String? value;
  final VoidCallback onTap;
  const _TappableRow(
      {required this.icon,
      required this.label,
      this.value,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            HugeIcon(icon: icon, color: c.textMuted, size: 18),
            const SizedBox(width: 12),
            Expanded(
                child: Text(label,
                    style: GoogleFonts.poppins(
                        color: c.textPrimary, fontSize: 14))),
            if (value != null)
              Text(value!,
                  style: GoogleFonts.poppins(
                      color: BudsColors.primary, fontSize: 13)),
            const SizedBox(width: 4),
            HugeIcon(
                icon: HugeIcons.strokeRoundedArrowRight01,
                color: c.textMuted,
                size: 16),
          ],
        ),
      ),
    );
  }
}
