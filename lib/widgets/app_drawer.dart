import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/colors.dart';
import '../state/chat_state.dart';
import '../screens/chat_screen.dart';
import '../screens/chat_history_screen.dart';
import '../screens/models_screen.dart';
import '../screens/buds_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/app_info_screen.dart';

enum DrawerItem { chat, chats, buds, models, settings, appInfo }

class AppDrawer extends StatelessWidget {
  final DrawerItem active;

  const AppDrawer({super.key, required this.active});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Drawer(
      backgroundColor: c.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _DrawerHeader(),
            const SizedBox(height: 8),
            _newChatItem(context, active == DrawerItem.chat),
            _item(context, DrawerItem.chats,
                HugeIcons.strokeRoundedMessageMultiple01, 'Chats'),
            _item(context, DrawerItem.buds, HugeIcons.strokeRoundedBot, 'Buds'),
            _item(context, DrawerItem.models, HugeIcons.strokeRoundedCpu, 'Models'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Divider(color: c.border),
            ),
            _item(context, DrawerItem.settings,
                HugeIcons.strokeRoundedSettings01, 'Settings'),
            _item(context, DrawerItem.appInfo,
                HugeIcons.strokeRoundedInformationCircle, 'App Info'),
          ],
        ),
      ),
    );
  }

  Widget _newChatItem(BuildContext context, bool isActive) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: GestureDetector(
        onTap: () {
          HapticFeedback.lightImpact();
          context.read<ChatState>().clear();
          Navigator.pop(context);
          if (active != DrawerItem.chat) {
            Navigator.pushReplacement(context, _fade(const ChatScreen()));
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              AnimatedOpacity(
                opacity: isActive ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 220),
                child: Container(
                  width: 3,
                  height: 16,
                  decoration: BoxDecoration(
                    color: BudsColors.primary,
                    borderRadius: BorderRadius.circular(3),
                    boxShadow: [
                      BoxShadow(
                        color: BudsColors.primary.withValues(alpha: 0.5),
                        blurRadius: 6,
                        spreadRadius: 0,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 11),
              HugeIcon(
                icon: HugeIcons.strokeRoundedCommentAdd01,
                color: isActive ? BudsColors.primary : c.textMuted,
                size: 22,
              ),
              const SizedBox(width: 14),
              Text(
                'New Chat',
                style: GoogleFonts.poppins(
                  color: isActive ? BudsColors.primary : c.textPrimary,
                  fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, DrawerItem item,
      List<List<dynamic>> icon, String label) {
    final isActive = active == item;
    return _AnimatedDrawerItem(
      isActive: isActive,
      icon: icon,
      label: label,
      onTap: () {
        HapticFeedback.lightImpact();
        Navigator.pop(context);
        if (item == active) return;
        _navigate(context, item);
      },
    );
  }

  void _navigate(BuildContext context, DrawerItem item) {
    final Widget screen;
    switch (item) {
      case DrawerItem.chat:
        screen = const ChatScreen();
      case DrawerItem.chats:
        screen = const ChatHistoryScreen();
      case DrawerItem.buds:
        screen = const BudsScreen();
      case DrawerItem.models:
        screen = const ModelsScreen();
      case DrawerItem.settings:
        screen = const SettingsScreen();
      case DrawerItem.appInfo:
        screen = const AppInfoScreen();
    }
    Navigator.pushReplacement(context, _fade(screen));
  }

  static PageRoute _fade(Widget page) => PageRouteBuilder(
        pageBuilder: (_, __, ___) => page,
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        transitionDuration: const Duration(milliseconds: 200),
      );
}

class _AnimatedDrawerItem extends StatefulWidget {
  final bool isActive;
  final List<List<dynamic>> icon;
  final String label;
  final VoidCallback onTap;

  const _AnimatedDrawerItem({
    required this.isActive,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  State<_AnimatedDrawerItem> createState() => _AnimatedDrawerItemState();
}

class _AnimatedDrawerItemState extends State<_AnimatedDrawerItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 120),
    );
    _scale = Tween<double>(begin: 1.0, end: 0.92).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOut),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    await _ctrl.forward();
    await _ctrl.reverse();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final isActive = widget.isActive;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: ScaleTransition(
        scale: _scale,
        child: GestureDetector(
          onTap: _handleTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                // LED indicator — left side of icon
                AnimatedOpacity(
                  opacity: isActive ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 220),
                  child: Container(
                    width: 3,
                    height: 16,
                    decoration: BoxDecoration(
                      color: BudsColors.primary,
                      borderRadius: BorderRadius.circular(3),
                      boxShadow: [
                        BoxShadow(
                          color: BudsColors.primary.withValues(alpha: 0.5),
                          blurRadius: 6,
                          spreadRadius: 0,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 11),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: HugeIcon(
                    key: ValueKey(isActive),
                    icon: widget.icon,
                    color: isActive ? BudsColors.primary : c.textMuted,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  widget.label,
                  style: GoogleFonts.poppins(
                    color: isActive ? BudsColors.primary : c.textPrimary,
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DrawerHeader extends StatelessWidget {
  const _DrawerHeader();

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
      child: Row(
        children: [
          SvgPicture.asset(c.logoAsset, width: 36, height: 36, fit: BoxFit.contain, colorFilter: ColorFilter.mode(c.logoColor(context), BlendMode.srcIn)),
          const SizedBox(width: 12),
          Text(
            'Bud',
            style: GoogleFonts.poppins(
              color: c.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

