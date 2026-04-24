import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/colors.dart';
import '../state/chat_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import 'chat_screen.dart';

class ChatHistoryScreen extends StatelessWidget {
  const ChatHistoryScreen({super.key});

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
        title: Text('Chats',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      drawer: const AppDrawer(active: DrawerItem.chats),
      body: Consumer<ChatState>(
        builder: (_, chat, __) {
          if (chat.history.isEmpty) {
            return _EmptyHistory();
          }
          return ListView.builder(
            padding: EdgeInsets.only(
                top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
                bottom: 32),
            itemCount: chat.history.length,
            itemBuilder: (_, i) =>
                _ConversationCard(conv: chat.history[i]),
          );
        },
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: BudsColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                  color: BudsColors.primary.withValues(alpha: 0.25)),
            ),
            child: const HugeIcon(
              icon: HugeIcons.strokeRoundedMessageMultiple01,
              color: BudsColors.primary,
              size: 32,
            ),
          ),
          const SizedBox(height: 16),
          Text('No conversations yet',
              style: GoogleFonts.poppins(
                  color: c.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Start chatting and your history\nwill appear here.',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
        ],
      ),
    );
  }
}

class _ConversationCard extends StatelessWidget {
  final ChatConversation conv;
  const _ConversationCard({required this.conv});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final userCount =
        conv.messages.where((m) => m.role == MessageRole.user).length;
    final date = _formatDate(conv.createdAt);

    return FloatingCard(
      onTap: () {
        context.read<ChatState>().loadConversation(conv);
        Navigator.pushReplacement(
          context,
          PageRouteBuilder(
            pageBuilder: (_, __, ___) => const ChatScreen(),
            transitionsBuilder: (_, anim, __, child) =>
                FadeTransition(opacity: anim, child: child),
            transitionDuration: const Duration(milliseconds: 200),
          ),
        );
      },
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: BudsColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const HugeIcon(
              icon: HugeIcons.strokeRoundedMessage01,
              color: BudsColors.primary,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  conv.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.poppins(
                    color: c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$userCount message${userCount == 1 ? '' : 's'} · $date',
                  style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => _confirmDelete(context),
            child: HugeIcon(
              icon: HugeIcons.strokeRoundedDelete01,
              color: c.textMuted,
              size: 18,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final c = BudsColors.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete conversation?',
            style: GoogleFonts.poppins(
                color: c.textPrimary, fontWeight: FontWeight.w600)),
        content: Text('This cannot be undone.',
            style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel',
                style: GoogleFonts.poppins(color: c.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete',
                style: GoogleFonts.poppins(color: BudsColors.error)),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      context.read<ChatState>().deleteConversation(conv.id);
    }
  }

  String _formatDate(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }
}
