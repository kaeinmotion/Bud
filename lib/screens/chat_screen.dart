import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../app/colors.dart';
import '../state/chat_state.dart';
import '../state/models_state.dart';
import '../state/settings_state.dart';
import '../widgets/app_drawer.dart';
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
      if (!_scrollController.hasClients) return;
      final pos = _scrollController.position;
      // Only auto-scroll when user is within 120px of the bottom —
      // respects manual scroll-up during generation.
      if (pos.maxScrollExtent - pos.pixels < 120) {
        _scrollController.animateTo(
          pos.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasSubstantialContent = context.select<ChatState, bool>((c) =>
        c.messages.any((m) =>
            m.role == MessageRole.assistant &&
            m.content.trim().split(RegExp(r'\s+')).length >= 10));

    return GradientScaffold(
      gradientOpacity: hasSubstantialContent ? 0.0 : 1.0,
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
    final showMem = context.select<SettingsState, bool>((s) => s.displayMemoryUsage);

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
        final remoteAddr = context.watch<SettingsState>().remoteModelAddress;
        context.read<ChatState>().remoteAddress = remoteAddr;

        final hasLocal = models.loadedPath != null;
        final hasRemote = remoteAddr != null && remoteAddr.isNotEmpty;
        final canChat = hasLocal || hasRemote;

        return Consumer<ChatState>(
          builder: (_, chat, __) {
            // Only show the download prompt when there are no messages AND no
            // model is loaded. If the user is browsing history (messages exist)
            // we always show the conversation regardless of model state.
            if (!canChat && chat.messages.isEmpty) {
              return _EmptyState(onDownload: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ModelsScreen()),
                );
              });
            }

            return Column(
              children: [
                if (chat.error != null)
                  RepaintBoundary(
                    child: _ErrorBanner(
                      message: chat.error!,
                      onDismiss: chat.dismissError,
                    ),
                  ),
                Expanded(
                  child: chat.messages.isEmpty
                      ? const SizedBox.shrink()
                      : RepaintBoundary(
                          child: ListView.builder(
                            controller: _scrollController,
                            padding: EdgeInsets.fromLTRB(
                              16,
                              MediaQuery.of(context).padding.top +
                                  kToolbarHeight +
                                  8,
                              16,
                              16,
                            ),
                            itemCount: chat.messages.length,
                            itemBuilder: (_, i) => _Bubble(
                              message: chat.messages[i],
                              streamingNotifier: (i == chat.messages.length - 1 &&
                                      chat.isGenerating)
                                  ? context.read<ChatState>().streamingContent
                                  : null,
                              isLast: i == chat.messages.length - 1,
                            ),
                          ),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _MemoryLabel extends StatefulWidget {
  @override
  State<_MemoryLabel> createState() => _MemoryLabelState();
}

class _MemoryLabelState extends State<_MemoryLabel> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mb = (ProcessInfo.currentRss / (1024 * 1024)).toStringAsFixed(0);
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

class _ErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onDismiss;
  const _ErrorBanner({required this.message, required this.onDismiss});

  String get _hint {
    final m = message.toLowerCase();
    if (m.contains('no model') || m.contains('not loaded')) return 'Go to Models and load one.';
    if (m.contains('reload') || m.contains('reloading')) return 'Open Models and tap Load.';
    if (m.contains('no response')) return 'Try reloading the model in Models.';
    if (m.contains('ram') || m.contains('memory')) return 'Try a smaller model.';
    if (m.contains('connection') || m.contains('network')) return 'Check your internet connection.';
    return 'Tap × to dismiss.';
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: BudsColors.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: BudsColors.error.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: HugeIcon(
              icon: HugeIcons.strokeRoundedAlert02,
              color: BudsColors.error,
              size: 16,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: GoogleFonts.poppins(
                    color: c.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  _hint,
                  style: GoogleFonts.poppins(
                    color: c.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: onDismiss,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: HugeIcon(
                icon: HugeIcons.strokeRoundedCancel01,
                color: c.textMuted,
                size: 15,
              ),
            ),
          ),
        ],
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(c.logoAsset, width: 130, height: 130, fit: BoxFit.contain, colorFilter: ColorFilter.mode(c.logoColor(context), BlendMode.srcIn)),
            const SizedBox(height: 20),
            Text(
              'No model loaded',
              style: GoogleFonts.poppins(
                color: c.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Download a model to start chatting.',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: onDownload,
              child: const Text('Browse Models'),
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
    final remoteAddr = context.select<SettingsState, String?>((s) => s.remoteModelAddress);
    final hasLocal = context.select<ModelsState, bool>((m) => m.loadedPath != null);
    final isGenerating = context.select<ChatState, bool>((c) => c.isGenerating);
    final canChat = hasLocal || (remoteAddr != null && remoteAddr.isNotEmpty);
    final c = BudsColors.of(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16, 8, 16,
        MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: c.border, width: 0.8),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                enabled: canChat,
                maxLines: 5,
                minLines: 1,
                textInputAction: TextInputAction.newline,
                style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15),
                decoration: InputDecoration(
                  hintText: 'Message',
                  hintStyle: GoogleFonts.poppins(
                    color: c.textMuted,
                    fontSize: 15,
                  ),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: const EdgeInsets.fromLTRB(18, 14, 8, 14),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
              child: _SendButton(
                enabled: canChat && !isGenerating,
                isGenerating: isGenerating,
                onTap: onSend,
                onStop: () => context.read<ChatState>().stopGeneration(),
              ),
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
  final VoidCallback onStop;

  const _SendButton({
    required this.enabled,
    required this.isGenerating,
    required this.onTap,
    required this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    final active = enabled || isGenerating;
    return GestureDetector(
      onTap: isGenerating ? onStop : (active ? onTap : null),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: active ? BudsColors.primary : BudsColors.of(context).border,
          shape: BoxShape.circle,
        ),
        child: Center(
          child: isGenerating
              ? const Icon(Icons.stop_rounded, color: Colors.white, size: 20)
              : SvgPicture.asset(
                  'assets/sent.svg',
                  width: 20,
                  height: 20,
                  colorFilter: const ColorFilter.mode(
                    Colors.white,
                    BlendMode.srcIn,
                  ),
                ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatMessage message;
  final ValueNotifier<String>? streamingNotifier;
  final bool isLast;
  const _Bubble({required this.message, this.streamingNotifier, this.isLast = false});

  @override
  Widget build(BuildContext context) {
    return message.role == MessageRole.user
        ? _UserBubble(message: message)
        : _AssistantText(message: message, streamingNotifier: streamingNotifier, isLast: isLast);
  }
}

class _UserBubble extends StatelessWidget {
  final ChatMessage message;
  const _UserBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        decoration: BoxDecoration(
          color: BudsColors.primary,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(20),
            topRight: Radius.circular(20),
            bottomLeft: Radius.circular(20),
            bottomRight: Radius.circular(4),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: SelectableText(
          message.content,
          style: GoogleFonts.poppins(color: Colors.white, fontSize: 14, height: 1.5),
        ),
      ),
    );
  }
}

class _AssistantText extends StatelessWidget {
  final ChatMessage message;
  final ValueNotifier<String>? streamingNotifier;
  final bool isLast;
  const _AssistantText({required this.message, this.streamingNotifier, this.isLast = false});

  @override
  Widget build(BuildContext context) {
    if (message.isStreaming && streamingNotifier != null) {
      return ValueListenableBuilder<String>(
        valueListenable: streamingNotifier!,
        builder: (_, content, __) => _buildContent(context, content, isStreaming: true),
      );
    }
    return _buildContent(context, message.content, isStreaming: message.isStreaming);
  }

  Widget _buildContent(BuildContext context, String content, {required bool isStreaming}) {
    if (content.isEmpty && !isStreaming) return const SizedBox.shrink();
    final c = BudsColors.of(context);
    final showDots = content.isEmpty && isStreaming;

    final sheet = MarkdownStyleSheet(
      p: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15, height: 1.7),
      strong: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15, height: 1.7, fontWeight: FontWeight.w700),
      em: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15, height: 1.7, fontStyle: FontStyle.italic),
      h1: GoogleFonts.poppins(color: c.textPrimary, fontSize: 22, fontWeight: FontWeight.w700, height: 1.4),
      h2: GoogleFonts.poppins(color: c.textPrimary, fontSize: 19, fontWeight: FontWeight.w700, height: 1.4),
      h3: GoogleFonts.poppins(color: c.textPrimary, fontSize: 17, fontWeight: FontWeight.w600, height: 1.4),
      h4: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15, fontWeight: FontWeight.w600, height: 1.4),
      code: GoogleFonts.sourceCodePro(color: BudsColors.primary, fontSize: 13, backgroundColor: c.surfaceHigh),
      codeblockDecoration: BoxDecoration(
        color: c.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      codeblockPadding: const EdgeInsets.all(12),
      blockquoteDecoration: BoxDecoration(border: Border(left: BorderSide(color: c.border, width: 3))),
      blockquotePadding: const EdgeInsets.only(left: 12),
      blockquote: GoogleFonts.poppins(color: c.textMuted, fontSize: 14, height: 1.6),
      listBullet: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15),
      tableHead: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
      tableBody: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13),
      tableBorder: TableBorder.all(color: c.border, width: 0.8),
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      a: GoogleFonts.poppins(color: BudsColors.primary, fontSize: 15, decoration: TextDecoration.underline),
      horizontalRuleDecoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border, width: 1))),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 24, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showDots)
            const Padding(padding: EdgeInsets.only(bottom: 12), child: _StreamingDots())
          else
            MarkdownBody(
              data: content,
              selectable: !isStreaming,
              onTapLink: (_, href, __) async {
                if (href == null) return;
                final uri = Uri.tryParse(href);
                if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
              },
              styleSheet: sheet,
            ),
          // Action buttons — shown only on completed messages
          if (!isStreaming && content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 8),
              child: Row(
                children: [
                  _MessageAction(
                    icon: HugeIcons.strokeRoundedCopy01,
                    tooltip: 'Copy',
                    onTap: () async {
                      await Clipboard.setData(ClipboardData(text: content));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Copied'), duration: Duration(seconds: 1)),
                        );
                      }
                    },
                  ),
                  if (isLast) ...[
                    const SizedBox(width: 8),
                    _MessageAction(
                      icon: HugeIcons.strokeRoundedRefresh,
                      tooltip: 'Regenerate',
                      onTap: () => context.read<ChatState>().regenerate(),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MessageAction extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String tooltip;
  final VoidCallback onTap;
  const _MessageAction({required this.icon, required this.tooltip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: c.surfaceHigh,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.border),
          ),
          child: HugeIcon(icon: icon, color: c.textMuted, size: 14),
        ),
      ),
    );
  }
}

class _StreamingDots extends StatefulWidget {
  const _StreamingDots();

  @override
  State<_StreamingDots> createState() => _StreamingDotsState();
}

class _StreamingDotsState extends State<_StreamingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _fade;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    )..repeat(reverse: true);
    _fade = Tween<double>(begin: 0.3, end: 1.0).animate(_ctrl);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: Text(
        '•••',
        style: GoogleFonts.poppins(
          color: BudsColors.of(context).textMuted,
          fontSize: 18,
          letterSpacing: 4,
        ),
      ),
    );
  }
}
