import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../app/colors.dart';
import '../widgets/app_drawer.dart';
import '../widgets/gradient_scaffold.dart';

const String _kBugNotifyEmail = 'klynechrislu@gmail.com';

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
              Text('Offline AI.',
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
          const SizedBox(height: 12),

          // Support card
          _Card(
            children: [
              _TappableRow(
                icon: HugeIcons.strokeRoundedBug01,
                label: 'Report a Bug',
                onTap: () => _showBugReport(context),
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

  static void showTerms(BuildContext context) {
    const AppInfoScreen()._showModal(context, 'Terms of Use', _termsOfUse);
  }

  void _showBugReport(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _BugReportSheet(),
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
Bud runs AI models entirely on your device. Your conversations never leave your phone.

What we collect:
Nothing. No chat history, no personal data, no analytics, no device identifiers.

Network access:
Bud connects to the internet only for two things:
1. Downloading AI models you choose from HuggingFace (huggingface.co).
2. Fetching the shared Buds catalog from our database (Supabase). This includes names, icons, and system prompts of community-published Buds. No conversation data is ever sent.

If you publish a Bud, its name, tagline, icon, and system prompt are stored in the shared database and visible to all users.

Model storage:
Downloaded models are stored in your app's private storage directory.

Third-party models:
Model weights from HuggingFace are subject to their respective licenses and creator policies.

Contact: klyne@inventivlabs.io''';

  static const _termsOfUse = '''
By using Bud, you agree to these terms.

1. Personal use
Bud is for personal, non-commercial use. Do not redistribute or repackage the app.

2. Community Buds
Buds you publish become visible to all users immediately. You are responsible for the content you publish. Do not publish harmful, misleading, or illegal content.

3. Model licenses
AI models you download are governed by their respective licenses. Bud is not responsible for model outputs.

4. No warranty
Bud is provided as-is. AI responses may be inaccurate. Do not rely on them for medical, legal, or safety decisions.

5. User responsibility
You are responsible for complying with applicable laws when using AI-generated content.

6. Changes
Terms may be updated with new app versions.

Contact: klyne@inventivlabs.io''';

}

// ── Bug report sheet ────────────────────────────────────────────────────────────

class _BugReportSheet extends StatefulWidget {
  const _BugReportSheet();

  @override
  State<_BugReportSheet> createState() => _BugReportSheetState();
}

class _BugReportSheetState extends State<_BugReportSheet> {
  final _controller = TextEditingController();
  bool _submitting = false;
  bool _done = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final desc = _controller.text.trim();
    if (desc.isEmpty) return;
    setState(() { _submitting = true; _error = null; });
    try {
      await Supabase.instance.client.from('bug_reports').insert({
        'description': desc,
        'device_info': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
        'app_version': '1.0.0',
        'notify_email': _kBugNotifyEmail,
      }).timeout(const Duration(seconds: 10));
      if (mounted) setState(() { _submitting = false; _done = true; });
    } catch (e) {
      if (mounted) setState(() { _submitting = false; _error = 'Submit failed.'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      maxChildSize: 0.85,
      builder: (_, ctrl) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(24, 0, 24, MediaQuery.of(context).viewInsets.bottom + 32),
        child: SingleChildScrollView(
          controller: ctrl,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 36, height: 4,
                  decoration: BoxDecoration(
                      color: c.border, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 20),
              Text('Report Bug',
                  style: GoogleFonts.poppins(
                      color: c.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              if (_done) ...[
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: BudsColors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle_outline, color: BudsColors.primary),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text('Report submitted.',
                            style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text('Close', style: GoogleFonts.poppins(color: BudsColors.primary)),
                  ),
                ),
              ] else ...[
                TextField(
                  controller: _controller,
                  minLines: 4,
                  maxLines: 8,
                  style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'What went wrong?',
                    hintStyle: GoogleFonts.poppins(color: c.textMuted, fontSize: 13),
                    filled: true,
                    fillColor: c.surfaceHigh,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: c.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: c.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: BudsColors.primary),
                    ),
                    contentPadding: const EdgeInsets.all(14),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(_error!, style: GoogleFonts.poppins(color: Colors.red, fontSize: 12)),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    onPressed: _submitting ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: BudsColors.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: _submitting
                        ? const SizedBox(
                            width: 20, height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Text('Submit Report',
                            style: GoogleFonts.poppins(fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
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
