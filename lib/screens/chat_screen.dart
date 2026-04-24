import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/colors.dart';
import '../state/chat_state.dart';
import '../state/models_state.dart';
import '../state/settings_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import 'models_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _send() {
    final text = _inputController.text.trim();
    if (text.isEmpty) return;
    _inputController.clear();
    context.read<ChatState>().sendMessage(text);
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return GradientScaffold(
      appBar: _buildAppBar(context),
      drawer: const AppDrawer(active: DrawerItem.chat),
      body: Builder(
        builder: (ctx) => Column(
          children: [
            Expanded(child: _body(ctx)),
            _InputBar(
              controller: _inputController,
              onSend: _send,
              scrollToBottom: _scrollToBottom,
            ),
          ],
        ),
      ),
    );
  }

  AppBar _buildAppBar(BuildContext context) {
    final showMem = context.watch<SettingsState>().displayMemoryUsage;
    return AppBar(
      leading: Builder(
        builder: (ctx) => IconButton(
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedMenu01,
            color: BudsColors.of(context).textPrimary,
            size: 24,
          ),
          onPressed: () => Scaffold.of(ctx).openDrawer(),
        ),
      ),
      title: showMem ? _MemoryLabel() : null,
      actions: [
        IconButton(
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedCommentAdd01,
            color: BudsColors.of(context).textPrimary,
            size: 24,
          ),
          tooltip: 'New chat',
          onPressed: () => context.read<ChatState>().clear(),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _body(BuildContext context) {
    return Consumer<ModelsState>(
      builder: (_, models, __) {
        if (models.loadedPath == null) {
          return _EmptyState(onDownload: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ModelsScreen()),
            );
          });
        }

        return Consumer<ChatState>(
          builder: (_, chat, __) {
            if (chat.messages.isEmpty) {
              return Center(
                child: Text(
                  'Ask anything',
                  style: GoogleFonts.poppins(
                    color: BudsColors.of(context).textMuted,
                    fontSize: 14,
                  ),
                ),
              );
            }
            _scrollToBottom();
            return ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              itemCount: chat.messages.length,
              itemBuilder: (_, i) => _Bubble(message: chat.messages[i]),
            );
          },
        );
      },
    );
  }
}

class _MemoryLabel extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final rss = ProcessInfo.currentRss;
    final mb = (rss / (1024 * 1024)).toStringAsFixed(0);
    return Text(
      '${mb}MB',
      style: GoogleFonts.poppins(
        color: BudsColors.of(context).textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onDownload;
  const _EmptyState({required this.onDownload});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final logoAsset = c.logoAsset(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(logoAsset, width: 130, height: 130, fit: BoxFit.contain),
            const SizedBox(height: 20),
            Text(
              'No Bud Loaded',
              style: GoogleFonts.poppins(
                color: c.textPrimary,
                fontSize: 22,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Download a model to start chatting',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onDownload,
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedDownload01,
                color: Colors.white,
                size: 18,
              ),
              label: const Text('Download Model'),
            ),
          ],
        ),
      ),
    );
  }
}

class _InputBar extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback scrollToBottom;

  const _InputBar({
    required this.controller,
    required this.onSend,
    required this.scrollToBottom,
  });

  @override
  Widget build(BuildContext context) {
    final canChat = context.watch<ModelsState>().loadedPath != null;
    final isGenerating = context.watch<ChatState>().isGenerating;
    final c = BudsColors.of(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16, 8, 16,
        MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: FloatingCard(
        margin: EdgeInsets.zero,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        color: c.surfaceHigh,
        radius: 28,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                enabled: canChat && !isGenerating,
                maxLines: 5,
                minLines: 1,
                textInputAction: TextInputAction.newline,
                style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Ask Anything',
                  hintStyle: GoogleFonts.poppins(color: c.textMuted, fontSize: 14),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            _SendButton(
              enabled: canChat && !isGenerating,
              isGenerating: isGenerating,
              onTap: onSend,
            ),
          ],
        ),
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  final bool enabled;
  final bool isGenerating;
  final VoidCallback onTap;

  const _SendButton({
    required this.enabled,
    required this.isGenerating,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = enabled ? BudsColors.primary : BudsColors.of(context).textMuted;
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 8, 10),
        child: isGenerating
            ? SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: BudsColors.primary,
                ),
              )
            : HugeIcon(
                icon: HugeIcons.strokeRoundedSent,
                color: color,
                size: 26,
              ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatMessage message;
  const _Bubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == MessageRole.user;
    final c = BudsColors.of(context);
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints:
            BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        decoration: BoxDecoration(
          color: isUser ? BudsColors.primary : c.surface,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18),
            topRight: const Radius.circular(18),
            bottomLeft: Radius.circular(isUser ? 18 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 18),
          ),
          border: isUser
              ? null
              : Border.all(color: c.border, width: 0.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Flexible(
              child: SelectableText(
                message.content.isEmpty && message.isStreaming ? '...' : message.content,
                style: GoogleFonts.poppins(
                  color: isUser ? Colors.white : c.textPrimary,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
            ),
            if (message.isStreaming) ...[
              const SizedBox(width: 8),
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: BudsColors.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
