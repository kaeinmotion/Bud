import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app/colors.dart';

const _kTermsKey = 'terms_accepted';

class TermsScreen extends StatelessWidget {
  final VoidCallback onAccepted;
  const TermsScreen({super.key, required this.onAccepted});

  static Future<bool> hasAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kTermsKey) ?? false;
  }

  static Future<void> markAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kTermsKey, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Terms of Use',
                        style: GoogleFonts.poppins(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary)),
                    const SizedBox(height: 8),
                    Text('Please read before continuing.',
                        style: GoogleFonts.poppins(
                            fontSize: 14, color: c.textMuted)),
                    const SizedBox(height: 32),
                    _section('Personal use', context,
                        'Bud is for personal, non-commercial use. Do not redistribute or repackage the app.'),
                    _section('Community Buds', context,
                        'Buds you publish are visible to all users. You are responsible for what you publish. Do not publish harmful, misleading, or illegal content.'),
                    _section('Model licenses', context,
                        'AI models you download are governed by their respective licenses. Bud is not responsible for model outputs.'),
                    _section('No warranty', context,
                        'Bud is provided as-is. AI responses may be inaccurate. Do not rely on them for medical, legal, or safety decisions.'),
                    _section('User responsibility', context,
                        'You are responsible for complying with applicable laws when using AI-generated content.'),
                    const SizedBox(height: 8),
                    Text('klyne@inventivlabs.io',
                        style: GoogleFonts.poppins(
                            fontSize: 12, color: c.textMuted)),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: BudsColors.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    textStyle: GoogleFonts.poppins(
                        fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  onPressed: () async {
                    await markAccepted();
                    onAccepted();
                  },
                  child: const Text('I Agree'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title, BuildContext context, String body) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: GoogleFonts.poppins(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary)),
          const SizedBox(height: 4),
          Text(body,
              style: GoogleFonts.poppins(
                  fontSize: 13, color: c.textMuted, height: 1.6)),
        ],
      ),
    );
  }
}
