import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/colors.dart';
import '../app/constants.dart';
import '../services/hf_api_service.dart';
import '../state/chat_state.dart';
import '../widgets/app_drawer.dart';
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
            return _emptyState(context, c);
          }
          final grouped = _group(chat.history);
          final sections = _sectionOrder
              .where((k) => grouped.containsKey(k))
              .toList();

          final topPadding = MediaQuery.of(context).padding.top + kToolbarHeight;

          return ListView.builder(
            padding: EdgeInsets.only(top: topPadding + 8, bottom: 32),
            itemCount: _itemCount(sections, grouped),
            itemBuilder: (_, i) {
              final resolved = _resolveIndex(i, sections, grouped);
              if (resolved is String) {
                return _SectionHeader(label: resolved);
              }
              final conv = resolved as ConversationSummary;
              return _ConversationTile(
                conversation: conv,
                isActive: chat.activeConversationId == conv.id,
                onTap: () async {
                  HapticFeedback.lightImpact();
                  await chat.loadConversation(conv);
                  if (context.mounted) {
                    Navigator.pushReplacement(
                      context,
                      PageRouteBuilder(
                        pageBuilder: (_, __, ___) => const ChatScreen(),
                        transitionsBuilder: (_, anim, __, child) =>
                            FadeTransition(opacity: anim, child: child),
                        transitionDuration: const Duration(milliseconds: 200),
                      ),
                    );
                  }
                },
                onDelete: () => chat.deleteConversation(conv.id),
              );
            },
          );
        },
      ),
    );
  }

  Widget _emptyState(BuildContext context, dynamic c) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedMessageMultiple01,
            color: c.textMuted,
            size: 48,
          ),
          const SizedBox(height: 16),
          Text('No conversations yet',
              style: GoogleFonts.poppins(
                  color: c.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Your chats will appear here.',
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
        ],
      ),
    );
  }

  static const _sectionOrder = [
    'Today',
    'Yesterday',
    'This Week',
    'This Month',
    'Earlier',
  ];

  static Map<String, List<ConversationSummary>> _group(
      List<ConversationSummary> convs) {
    final now = DateTime.now();
    final groups = <String, List<ConversationSummary>>{};
    for (final conv in convs) {
      final diff = now.difference(conv.createdAt).inDays;
      final label = diff == 0
          ? 'Today'
          : diff == 1
              ? 'Yesterday'
              : diff < 7
                  ? 'This Week'
                  : diff < 30
                      ? 'This Month'
                      : 'Earlier';
      groups.putIfAbsent(label, () => []).add(conv);
    }
    return groups;
  }

  static int _itemCount(
      List<String> sections, Map<String, List<ConversationSummary>> grouped) {
    int count = 0;
    for (final s in sections) {
      count += 1 + (grouped[s]?.length ?? 0); // header + items
    }
    return count;
  }

  // Returns a String (section label) or ConversationSummary for the given flat index.
  static dynamic _resolveIndex(
      int flatIndex, List<String> sections, Map<String, List<ConversationSummary>> grouped) {
    int cursor = 0;
    for (final s in sections) {
      if (flatIndex == cursor) return s; // section header
      cursor++;
      final items = grouped[s]!;
      if (flatIndex < cursor + items.length) {
        return items[flatIndex - cursor];
      }
      cursor += items.length;
    }
    return sections.first; // fallback (never reached)
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;
  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
      child: Text(
        label,
        style: GoogleFonts.poppins(
          color: c.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class _ConversationTile extends StatelessWidget {
  final ConversationSummary conversation;
  final bool isActive;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  const _ConversationTile({
    required this.conversation,
    required this.isActive,
    required this.onTap,
    required this.onDelete,
  });


  String _fmtTime(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24 && dt.day == now.day) {
      final h = dt.hour > 12 ? dt.hour - 12 : dt.hour == 0 ? 12 : dt.hour;
      final m = dt.minute.toString().padLeft(2, '0');
      return '$h:$m ${dt.hour >= 12 ? "PM" : "AM"}';
    }
    final yesterday = now.subtract(const Duration(days: 1));
    if (dt.day == yesterday.day && dt.month == yesterday.month) return 'Yesterday';
    if (diff.inDays < 7) {
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return days[dt.weekday - 1];
    }
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
                    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    if (dt.year == now.year) return '${months[dt.month - 1]} ${dt.day}';
    return "${months[dt.month - 1]} '${dt.year % 100}";
  }

  String _avatarLetter() {
    final modelId = conversation.modelId;
    if (modelId == null || modelId.isEmpty) return 'B';
    final namePart =
        modelId.contains('/') ? modelId.split('/').last : modelId;
    return namePart.split('').firstWhere(
          (ch) => ch == ch.toUpperCase() && ch != ch.toLowerCase(),
          orElse: () => namePart[0].toUpperCase(),
        );
  }

  String? _avatarAuthor() {
    final modelId = conversation.modelId;
    if (modelId == null || !modelId.contains('/')) return null;
    return modelId.split('/').first;
  }

  String get _preview => conversation.preview ?? conversation.title;

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final author = _avatarAuthor();
    final letter = _avatarLetter();

    return Dismissible(
      key: Key(conversation.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        color: BudsColors.error,
        child: const HugeIcon(
          icon: HugeIcons.strokeRoundedDelete01,
          color: Colors.white,
          size: 22,
        ),
      ),
      confirmDismiss: (_) async {
        return await showDialog<bool>(
              context: context,
              builder: (ctx) {
                final dc = BudsColors.of(ctx);
                return AlertDialog(
                  backgroundColor: dc.surface,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20)),
                  title: Text('Delete conversation?',
                      style: GoogleFonts.poppins(color: dc.textPrimary)),
                  content: Text(conversation.title,
                      style:
                          GoogleFonts.poppins(color: dc.textMuted, fontSize: 13)),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text('Cancel',
                          style: GoogleFonts.poppins(color: dc.textMuted)),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text('Delete',
                          style:
                              GoogleFonts.poppins(color: BudsColors.error)),
                    ),
                  ],
                );
              },
            ) ??
            false;
      },
      onDismissed: (_) => onDelete(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 2),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: isActive
                ? c.surfaceHigh
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Builder(builder: (ctx) {
                final curated = curatedModels.cast<CuratedModel?>().firstWhere(
                  (m) => m!.hfRepoId == conversation.modelId,
                  orElse: () => null,
                );
                return curated != null
                    ? Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Color(curated.iconColor).withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: HugeIcon(
                            icon: curated.icon,
                            color: Color(curated.iconColor),
                            size: 20,
                          ),
                        ),
                      )
                    : _Avatar(author: author, letter: letter);
              }),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      conversation.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                        color: c.textPrimary,
                        fontSize: 14,
                        fontWeight: isActive
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                          color: c.textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: isActive
                      ? c.surfaceHigh
                      : c.surfaceHigh,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isActive
                        ? BudsColors.primaryMuted
                        : c.border,
                    width: 0.5,
                  ),
                ),
                child: Text(
                  _fmtTime(conversation.updatedAt),
                  style: GoogleFonts.poppins(
                    color: isActive ? BudsColors.primary : c.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  final String? author;
  final String letter;
  const _Avatar({this.author, required this.letter});

  @override
  Widget build(BuildContext context) {
    if (author != null) {
      return FutureBuilder<String?>(
        future: HfApiService().getAvatarUrl(author!),
        builder: (_, snap) {
          final url = snap.data;
          if (url != null) {
            return CircleAvatar(
              radius: 20,
              backgroundImage: NetworkImage(url),
              backgroundColor: Colors.transparent,
            );
          }
          return _LetterAvatar(letter: letter);
        },
      );
    }
    return _LetterAvatar(letter: letter);
  }
}

class _LetterAvatar extends StatelessWidget {
  final String letter;
  const _LetterAvatar({required this.letter});

  @override
  Widget build(BuildContext context) {
    return CircleAvatar(
      radius: 20,
      backgroundColor: Colors.transparent,
      child: Text(
        letter,
        style: GoogleFonts.poppins(
          color: BudsColors.primary,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
