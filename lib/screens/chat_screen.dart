import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/atom-one-light.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import '../app/colors.dart';
import '../models/attachment.dart';
import '../services/attachment_service.dart';
import '../state/chat_state.dart';
import '../state/models_state.dart';
import '../state/settings_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/bud_toast.dart';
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
  Attachment? _attachment;

  bool _streamingContentRich = false;
  bool _footerGlass = false;
  ChatState? _trackedChatState;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cs = context.read<ChatState>();
    if (_trackedChatState != cs) {
      _trackedChatState?.streamingContent.removeListener(_onStreamingChanged);
      _trackedChatState?.removeListener(_onChatError);
      _trackedChatState = cs;
      cs.streamingContent.addListener(_onStreamingChanged);
      cs.addListener(_onChatError);
    }
  }

  void _onChatError() {
    if (!mounted) return;
    final error = _trackedChatState?.error;
    if (error != null) {
      BudToast.show(context, error, isError: true, duration: const Duration(seconds: 4));
      _trackedChatState?.dismissError();
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onFooterGlass);
  }

  @override
  void dispose() {
    _trackedChatState?.streamingContent.removeListener(_onStreamingChanged);
    _trackedChatState?.removeListener(_onChatError);
    _scrollController.removeListener(_onFooterGlass);
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onFooterGlass() {
    if (!_scrollController.hasClients) return;
    final glass = _scrollController.position.maxScrollExtent > 0;
    if (glass != _footerGlass) setState(() => _footerGlass = glass);
  }

  void _onStreamingChanged() {
    final content = _trackedChatState?.streamingContent.value ?? '';
    if (content.isEmpty) {
      // Streaming ended — reset flag; hasSubstantialContent covers completed msgs.
      if (_streamingContentRich) setState(() => _streamingContentRich = false);
      return;
    }
    final words = content.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    final rich = words >= 10;
    if (rich != _streamingContentRich) setState(() => _streamingContentRich = rich);
  }

  void _send() {
    final text = _inputController.text.trim();
    final attachment = _attachment;
    if (text.isEmpty && attachment == null) return;
    _inputController.clear();
    setState(() => _attachment = null);
    context.read<ChatState>().sendMessage(text, attachment: attachment);
    _scrollToBottomForce();
  }

  // Unconditional scroll — used at send time so the new message is always visible.
  void _scrollToBottomForce() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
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
      isChatScreen: true,
      gradientOpacity: (hasSubstantialContent || _streamingContentRich) ? 0.0 : 1.0,
      appBar: _buildAppBar(context),
      drawer: const AppDrawer(active: DrawerItem.chat),
      body: Builder(
        builder: (ctx) => Stack(
          children: [
            Positioned.fill(child: _body(ctx)),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _InputBar(
                controller: _inputController,
                onSend: _send,
                scrollToBottom: _scrollToBottom,
                attachment: _attachment,
                onAttachmentChanged: (a) => setState(() => _attachment = a),
                footerGlass: _footerGlass,
              ),
            ),
          ],
        ),
      ),
    );
  }

  AppBar _buildAppBar(BuildContext context) {
    final showMem = context.select<SettingsState, bool>((s) => s.displayMemoryUsage);
    final modelLoaded = context.select<ModelsState, bool>((m) => m.loadedPath != null);
    final hasMessages = context.select<ChatState, bool>((c) => c.messages.isNotEmpty);

    return AppBar(
      leading: Builder(
        builder: (ctx) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: HugeIcon(
                icon: HugeIcons.strokeRoundedMenu01,
                color: BudsColors.of(context).textPrimary,
                size: 24,
              ),
              onPressed: () => Scaffold.of(ctx).openDrawer(),
            ),
            if (modelLoaded) const _InferenceChip(),
          ],
        ),
      ),
      leadingWidth: modelLoaded ? 140 : 56,
      title: showMem ? _MemoryLabel() : null,
      actions: [
        if (hasMessages)
          IconButton(
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedShare08,
              color: BudsColors.of(context).textPrimary,
              size: 24,
            ),
            tooltip: 'Export',
            onPressed: () => _exportChat(context),
          ),
        IconButton(
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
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

  void _exportChat(BuildContext context) {
    final messages = context.read<ChatState>().messages;
    final buf = StringBuffer();
    for (final msg in messages) {
      final label = msg.role == MessageRole.user ? 'You' : 'Bud';
      buf.writeln('$label: ${msg.content}');
      buf.writeln();
    }
    Share.share(buf.toString().trim());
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

            final topInset = MediaQuery.of(context).padding.top + kToolbarHeight;
            return Stack(
              children: [
                // Messages — full height, existing top padding creates space for AppBar
                if (chat.messages.isNotEmpty)
                  RepaintBoundary(
                    child: ListView.builder(
                      controller: _scrollController,
                      padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 100),
                      itemCount: chat.messages.length,
                      itemBuilder: (_, i) {
                        final isLastMsg = i == chat.messages.length - 1;
                        final cs = context.read<ChatState>();
                        return _Bubble(
                          message: chat.messages[i],
                          streamingNotifier: (isLastMsg && chat.isGenerating)
                              ? cs.streamingContent
                              : null,
                          toolStatusNotifier: (isLastMsg && chat.isGenerating)
                              ? cs.toolStatus
                              : null,
                          isLast: isLastMsg,
                        );
                      },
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

// ── Inference chip ─────────────────────────────────────────────────────────────

class _InferenceChip extends StatelessWidget {
  const _InferenceChip();

  @override
  Widget build(BuildContext context) {
    final backend = context.select<SettingsState, String>((s) => s.computeBackend);
    final tps = context.select<ChatState, double>((c) => c.tokensPerSec);
    final isGenerating = context.select<ChatState, bool>((c) => c.isGenerating);

    final isGpu = backend == 'metal';
    final label = isGpu ? 'Metal' : 'CPU';
    final chipColor = isGpu ? BudsColors.primary : const Color(0xFF6B5BE6);

    return GestureDetector(
      onTap: () => _showInfoDrawer(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: chipColor,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          (tps > 0 && !isGenerating)
              ? '$label ${tps.toInt()}t/s'
              : label,
          style: GoogleFonts.poppins(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  void _showInfoDrawer(BuildContext context) {
    final settings = context.read<SettingsState>();
    final models = context.read<ModelsState>();
    final chat = context.read<ChatState>();

    final backend = settings.computeBackend;
    final isGpu = backend == 'metal';
    final modelName = models.loadedPath?.split('/').last ?? 'None';
    final tps = chat.tokensPerSec;

    final c = BudsColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36, height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: c.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  'Inference',
                  style: GoogleFonts.poppins(
                    color: c.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 16),
                _InfoRow(label: 'Backend', value: isGpu ? 'Metal GPU' : 'CPU'),
                _InfoRow(label: 'Model', value: modelName.replaceAll('.gguf', '')),
                _InfoRow(label: 'Context', value: '${settings.contextSize} tokens'),
                _InfoRow(label: 'GPU layers', value: isGpu ? settings.gpuLayers.toInt().toString() : 'off'),
                _InfoRow(label: 'KV cache', value: settings.keyCacheType),
                if (tps > 0)
                  _InfoRow(label: 'Speed', value: '${tps.toStringAsFixed(1)} t/s'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;
  const _InfoRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13)),
          Text(value, style: GoogleFonts.poppins(
            color: c.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border(
          left: const BorderSide(color: BudsColors.error, width: 3),
          top: BorderSide(color: c.border, width: 0.5),
          right: BorderSide(color: c.border, width: 0.5),
          bottom: BorderSide(color: c.border, width: 0.5),
        ),
      ),
      child: Text(
        message,
        style: GoogleFonts.poppins(
          color: c.textPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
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
    final imgSize = (MediaQuery.of(context).size.width * 0.38).clamp(0.0, 160.0);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: imgSize,
            height: imgSize,
            child: SvgPicture.asset(
              'assets/logo2.svg',
              fit: BoxFit.contain,
              colorFilter: ColorFilter.mode(c.textPrimary, BlendMode.srcIn),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'No model loaded',
            style: GoogleFonts.poppins(
              color: c.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Download a model to get started.',
            style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13),
          ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: onDownload,
            child: const Text('Browse Models'),
          ),
        ],
      ),
    );
  }
}

class _InputBar extends StatefulWidget {
  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback scrollToBottom;
  final Attachment? attachment;
  final ValueChanged<Attachment?> onAttachmentChanged;
  final bool footerGlass;

  const _InputBar({
    required this.controller,
    required this.onSend,
    required this.scrollToBottom,
    required this.attachment,
    required this.onAttachmentChanged,
    required this.footerGlass,
  });

  @override
  State<_InputBar> createState() => _InputBarState();
}

class _InputBarState extends State<_InputBar> {
  // Lazy — not touched until first tap so model loading doesn't race with AVAudioSession.
  SpeechToText? _stt;
  bool _sttAvailable = false;
  bool _listening = false;  // dictation-mode listening
  bool _hasText = false;

  // Voice conversation mode
  bool _voiceMode = false;
  bool _voiceListening = false;
  bool _pendingVoiceResponse = false;
  String _lastInterimWords = '';
  FlutterTts? _tts;
  bool _ttsSpeaking = false;
  ChatState? _chatState;

  // Audio classifier mode
  bool _classifying = false;

  // Watchdog: if listen() never reaches a result/status callback, force-reset
  // so the mic button doesn't stay stuck in "listening" forever.
  Timer? _voiceWatchdog;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cs = context.read<ChatState>();
    if (_chatState != cs) {
      _chatState?.removeListener(_onChatStateChanged);
      _chatState = cs;
      cs.addListener(_onChatStateChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _chatState?.removeListener(_onChatStateChanged);
    _voiceWatchdog?.cancel();
    _stt?.stop();
    _tts?.stop();
    super.dispose();
  }

  void _resetVoiceState() {
    if (!mounted) return;
    _voiceWatchdog?.cancel();
    setState(() {
      _voiceListening = false;
      _listening = false;
    });
  }

  void _armVoiceWatchdog() {
    _voiceWatchdog?.cancel();
    _voiceWatchdog = Timer(const Duration(seconds: 30), () {
      if (!mounted) return;
      // listen() promised to fire results/status but didn't — recover.
      _stt?.stop();
      _resetVoiceState();
      if (mounted) {
        BudToast.show(context, 'Voice timed out, tap to retry', isError: true);
      }
    });
  }

  void _onTextChanged() {
    final has = widget.controller.text.trim().isNotEmpty;
    if (has != _hasText) setState(() => _hasText = has);
  }

  void _onChatStateChanged() {
    if (!_voiceMode || !mounted) return;
    final isGenerating = _chatState?.isGenerating ?? true;
    if (!isGenerating && _pendingVoiceResponse && !_ttsSpeaking) {
      _pendingVoiceResponse = false;
      _speakLastResponse();
    }
  }

  Future<void> _ensureStt() async {
    if (_stt != null) return;
    // Explicit mic permission gate — speech_to_text infers this internally
    // but failures aren't surfaced clearly, leaving _voiceListening stuck.
    final perm = await Permission.microphone.request();
    if (!perm.isGranted) {
      if (mounted) {
        setState(() => _sttAvailable = false);
        BudToast.show(
          context,
          'Microphone permission needed for voice mode',
          isError: true,
        );
      }
      return;
    }
    _stt = SpeechToText();
    final ok = await _stt!.initialize(
      onError: (e) {
        debugPrint('[stt] error: $e');
        if (!mounted) return;
        _resetVoiceState();
        setState(() => _sttAvailable = false);
      },
      onStatus: (status) {
        debugPrint('[stt] status: $status');
        if (status != 'notListening') return;
        _voiceWatchdog?.cancel();
        if (_listening && mounted) setState(() => _listening = false);
        if (_voiceMode && _voiceListening && mounted) {
          setState(() => _voiceListening = false);
          // finalResult may never fire on some iOS versions — send whatever was heard.
          if (_lastInterimWords.isNotEmpty && !_pendingVoiceResponse) {
            final words = _lastInterimWords;
            _lastInterimWords = '';
            widget.controller.text = words;
            widget.controller.selection =
                TextSelection.collapsed(offset: widget.controller.text.length);
            setState(() => _pendingVoiceResponse = true);
            widget.onSend();
          } else if (!_pendingVoiceResponse) {
            Future.delayed(const Duration(milliseconds: 400), () {
              if (_voiceMode && mounted) _startVoiceListen();
            });
          }
        }
      },
    );
    if (mounted) setState(() => _sttAvailable = ok);
  }

  Future<FlutterTts> _ensureTts() async {
    if (_tts != null) return _tts!;
    _tts = FlutterTts();
    await _tts!.setLanguage('en-US');
    await _tts!.setSpeechRate(0.5);
    _tts!.setCompletionHandler(() {
      if (!mounted) return;
      setState(() => _ttsSpeaking = false);
      if (_voiceMode) _startVoiceListen();
    });
    _tts!.setCancelHandler(() {
      if (mounted) setState(() => _ttsSpeaking = false);
    });
    return _tts!;
  }

  ChatMessage? _lastAssistantMessage() {
    final msgs = _chatState?.messages ?? [];
    for (int i = msgs.length - 1; i >= 0; i--) {
      if (msgs[i].role == MessageRole.assistant && msgs[i].content.isNotEmpty) {
        return msgs[i];
      }
    }
    return null;
  }

  Future<void> _speakLastResponse() async {
    if (!_voiceMode || !mounted) return;
    final msg = _lastAssistantMessage();
    if (msg == null) {
      _startVoiceListen();
      return;
    }
    final tts = await _ensureTts();
    if (!_voiceMode || !mounted) return;
    setState(() => _ttsSpeaking = true);
    await tts.speak(msg.content);
  }

  Future<void> _startVoiceListen() async {
    if (!_voiceMode || !mounted) return;
    await _ensureStt();
    if (!_sttAvailable || !_voiceMode || _stt == null) return;
    _lastInterimWords = '';
    setState(() => _voiceListening = true);
    _armVoiceWatchdog();
    try {
      await _stt!.listen(
        onResult: (r) {
          if (!_voiceMode || !mounted) return;
          _voiceWatchdog?.cancel();
          // Track all recognized words — finalResult may never fire on some iOS versions.
          if (r.recognizedWords.isNotEmpty) {
            _lastInterimWords = r.recognizedWords;
          }
          if (r.finalResult && r.recognizedWords.isNotEmpty) {
            _lastInterimWords = '';
            widget.controller.text = r.recognizedWords;
            widget.controller.selection =
                TextSelection.collapsed(offset: widget.controller.text.length);
            setState(() {
              _voiceListening = false;
              _pendingVoiceResponse = true;
            });
            widget.onSend();
          }
        },
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 3),
      );
    } catch (e) {
      debugPrint('[stt] listen() threw: $e');
      _resetVoiceState();
      if (mounted) {
        BudToast.show(context, 'Voice unavailable, tap to retry', isError: true);
      }
    }
  }

  Future<void> _toggleVoiceMode() async {
    if (_voiceMode) {
      await _stt?.stop();
      await _tts?.stop();
      setState(() {
        _voiceMode = false;
        _voiceListening = false;
        _ttsSpeaking = false;
        _pendingVoiceResponse = false;
      });
    } else {
      setState(() => _voiceMode = true);
      await _startVoiceListen();
    }
  }

  Future<void> _startDictation() async {
    await _ensureStt();
    if (!_sttAvailable || _listening || _stt == null) return;
    final prev = widget.controller.text;
    setState(() => _listening = true);
    _armVoiceWatchdog();
    try {
      await _stt!.listen(
        onResult: (r) {
          _voiceWatchdog?.cancel();
          if (r.recognizedWords.isNotEmpty) {
            widget.controller.text =
                prev.isEmpty ? r.recognizedWords : '$prev ${r.recognizedWords}';
            widget.controller.selection =
                TextSelection.collapsed(offset: widget.controller.text.length);
          }
        },
        listenFor: const Duration(seconds: 30),
        pauseFor: const Duration(seconds: 3),
      );
    } catch (e) {
      debugPrint('[stt] dictation listen() threw: $e');
      _resetVoiceState();
      if (mounted) {
        BudToast.show(context, 'Mic unavailable, tap to retry', isError: true);
      }
    }
  }

  Future<void> _stopDictation() async {
    await _stt?.stop();
    if (mounted) setState(() => _listening = false);
  }

  Future<void> _startClassifying() async {
    final chat = context.read<ChatState>();
    try {
      await chat.audioClassifierService!.startRecording();
      if (mounted) setState(() => _classifying = true);
    } on Exception catch (e) {
      if (mounted) BudToast.show(context, e.toString(), isError: true);
    }
  }

  Future<void> _stopAndClassify() async {
    if (mounted) setState(() => _classifying = false);
    final chat = context.read<ChatState>();
    try {
      final results = await chat.audioClassifierService!.stopAndClassify(topK: 5);
      chat.addClassificationResult(results, source: 'Microphone recording');
    } on Exception catch (e) {
      if (mounted) BudToast.show(context, e.toString(), isError: true);
    }
  }

  Future<void> _pickAndClassifyAudioFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp3', 'wav', 'm4a', 'aac', 'caf', 'aiff', 'mp4'],
      allowMultiple: false,
    );
    final path = result?.files.firstOrNull?.path;
    if (path == null || !mounted) return;
    final chat = context.read<ChatState>();
    try {
      final results = await chat.audioClassifierService!.classifyFile(path, topK: 5);
      if (mounted) chat.addClassificationResult(results, source: path);
    } on Exception catch (e) {
      if (mounted) BudToast.show(context, e.toString(), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final remoteAddr = context.select<SettingsState, String?>((s) => s.remoteModelAddress);
    final hasLocal = context.select<ModelsState, bool>((m) => m.loadedPath != null);
    final isGenerating = context.select<ChatState, bool>((c) => c.isGenerating);
    final isClassifier = context.select<ChatState, bool>((c) => c.isAudioClassifier);
    final canChat = hasLocal || (remoteAddr != null && remoteAddr.isNotEmpty);
    final c = BudsColors.of(context);

    final borderActive = _listening || _voiceListening || _classifying;
    final hasAttachment = widget.attachment != null;
    final showVoiceRight =
        !isClassifier && (_voiceMode || (canChat && !isGenerating && !_hasText && !hasAttachment));

    final hintText = isClassifier
        ? (_classifying ? 'Recording... tap to stop' : 'Tap mic to record audio')
        : _voiceListening
            ? 'Listening...'
            : _ttsSpeaking
                ? 'Speaking...'
                : _voiceMode
                    ? 'Voice mode'
                    : _listening
                        ? 'Listening...'
                        : 'Message';

    final inputPadding = EdgeInsets.fromLTRB(
      16, 8, 16,
      MediaQuery.of(context).viewInsets.bottom + 16,
    );

    if (!widget.footerGlass) {
      return Container(
        color: Colors.transparent,
        child: Padding(
          padding: inputPadding,
          child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              decoration: BoxDecoration(
                color: c.surfaceHigh,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(
                  color: borderActive ? BudsColors.primary : c.border,
                  width: borderActive ? 1.5 : 0.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 20,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasAttachment) ...[
              _AttachmentChip(
                attachment: widget.attachment!,
                onRemove: () => widget.onAttachmentChanged(null),
              ),
              Divider(height: 1, thickness: 0.5, color: c.border),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Audio file picker — shown only in classifier mode
                if (isClassifier && !_classifying)
                  GestureDetector(
                    onTap: _pickAndClassifyAudioFile,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 2, 0),
                      child: HugeIcon(
                        icon: HugeIcons.strokeRoundedAttachment01,
                        color: c.textMuted,
                        size: 22,
                      ),
                    ),
                  ),
                // Attachment (+) button — hidden in classifier mode
                if (canChat && !_voiceMode && !isClassifier)
                  GestureDetector(
                    onTap: _showAttachmentMenu,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 2, 0),
                      child: HugeIcon(
                        icon: HugeIcons.strokeRoundedAttachment01,
                        color: c.textMuted,
                        size: 22,
                      ),
                    ),
                  ),
                Expanded(
                  child: TextField(
                    controller: widget.controller,
                    enabled: canChat && !_voiceMode && !isClassifier,
                    maxLines: 5,
                    minLines: 1,
                    textInputAction: TextInputAction.newline,
                    style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15),
                    decoration: InputDecoration(
                      hintText: hintText,
                      hintStyle: GoogleFonts.poppins(
                        color: (borderActive || _voiceMode || isClassifier)
                            ? BudsColors.primary
                            : c.textMuted,
                        fontSize: 15,
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: EdgeInsets.fromLTRB(
                        (canChat && !_voiceMode && !isClassifier) ? 6 : 18, 13, 8, 13,
                      ),
                    ),
                  ),
                ),
                // Mic (dictation only) — hidden during voice/classifier mode
                if (canChat && !isGenerating && !_voiceMode && !isClassifier)
                  GestureDetector(
                    onTapDown: (_) => _startDictation(),
                    onTapUp: (_) => _stopDictation(),
                    onTapCancel: _stopDictation,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: _listening
                            ? c.surfaceHigh
                            : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: HugeIcon(
                          icon: HugeIcons.strokeRoundedMic01,
                          color: _listening ? BudsColors.primary : c.textMuted,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                // Right button: classify mic OR voice toggle OR send/stop
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
                  child: isClassifier
                      ? _ClassifyButton(
                          classifying: _classifying,
                          onTap: _classifying ? _stopAndClassify : _startClassifying,
                        )
                      : showVoiceRight
                          ? _VoiceModeButton(
                              active: _voiceMode,
                              listening: _voiceListening,
                              speaking: _ttsSpeaking,
                              onTap: _toggleVoiceMode,
                            )
                          : _SendButton(
                              enabled: canChat && !isGenerating,
                              isGenerating: isGenerating,
                              onTap: widget.onSend,
                              onStop: () => context.read<ChatState>().stopGeneration(),
                            ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
    );
    }

    // Glass branch — blur + gradient when content overflows
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                c.background.withValues(alpha: 0.0),
                c.background.withValues(alpha: 0.85),
                c.background.withValues(alpha: 0.95),
              ],
              stops: const [0.0, 0.3, 1.0],
            ),
          ),
          child: Padding(
            padding: inputPadding,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              decoration: BoxDecoration(
                color: c.surfaceHigh,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(
                  color: borderActive ? BudsColors.primary : c.border,
                  width: borderActive ? 1.5 : 0.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 20,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasAttachment) ...[
                    _AttachmentChip(
                      attachment: widget.attachment!,
                      onRemove: () => widget.onAttachmentChanged(null),
                    ),
                    Divider(height: 1, thickness: 0.5, color: c.border),
                  ],
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (isClassifier && !_classifying)
                        GestureDetector(
                          onTap: _pickAndClassifyAudioFile,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 2, 0),
                            child: HugeIcon(
                              icon: HugeIcons.strokeRoundedAttachment01,
                              color: c.textMuted,
                              size: 22,
                            ),
                          ),
                        ),
                      if (canChat && !_voiceMode && !isClassifier)
                        GestureDetector(
                          onTap: _showAttachmentMenu,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 2, 0),
                            child: HugeIcon(
                              icon: HugeIcons.strokeRoundedAttachment01,
                              color: c.textMuted,
                              size: 22,
                            ),
                          ),
                        ),
                      Expanded(
                        child: TextField(
                          controller: widget.controller,
                          enabled: canChat && !_voiceMode && !isClassifier,
                          maxLines: 5,
                          minLines: 1,
                          textInputAction: TextInputAction.newline,
                          style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15),
                          decoration: InputDecoration(
                            hintText: hintText,
                            hintStyle: GoogleFonts.poppins(
                              color: (borderActive || _voiceMode || isClassifier)
                                  ? BudsColors.primary
                                  : c.textMuted,
                              fontSize: 15,
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: EdgeInsets.fromLTRB(
                              (canChat && !_voiceMode && !isClassifier) ? 6 : 18, 13, 8, 13,
                            ),
                          ),
                        ),
                      ),
                      if (canChat && !isGenerating && !_voiceMode && !isClassifier)
                        GestureDetector(
                          onTapDown: (_) => _startDictation(),
                          onTapUp: (_) => _stopDictation(),
                          onTapCancel: _stopDictation,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: _listening ? c.surfaceHigh : Colors.transparent,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: HugeIcon(
                                icon: HugeIcons.strokeRoundedMic01,
                                color: _listening ? BudsColors.primary : c.textMuted,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
                        child: isClassifier
                            ? _ClassifyButton(
                                classifying: _classifying,
                                onTap: _classifying ? _stopAndClassify : _startClassifying,
                              )
                            : showVoiceRight
                                ? _VoiceModeButton(
                                    active: _voiceMode,
                                    listening: _voiceListening,
                                    speaking: _ttsSpeaking,
                                    onTap: _toggleVoiceMode,
                                  )
                                : _SendButton(
                                    enabled: canChat && !isGenerating,
                                    isGenerating: isGenerating,
                                    onTap: widget.onSend,
                                    onStop: () => context.read<ChatState>().stopGeneration(),
                                  ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showAttachmentMenu() {
    final c = BudsColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: c.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Text(
                  'Add attachment',
                  style: GoogleFonts.poppins(
                    color: c.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _AttachmentGridOption(
                      icon: HugeIcons.strokeRoundedCamera01,
                      label: 'Camera',
                      onTap: () async {
                        Navigator.pop(context);
                        final a = await AttachmentService.pickImage(fromCamera: true);
                        if (a != null && mounted) widget.onAttachmentChanged(a);
                      },
                    ),
                    _AttachmentGridOption(
                      icon: HugeIcons.strokeRoundedImage01,
                      label: 'Gallery',
                      onTap: () async {
                        Navigator.pop(context);
                        final a = await AttachmentService.pickImage(fromCamera: false);
                        if (a != null && mounted) widget.onAttachmentChanged(a);
                      },
                    ),
                    _AttachmentGridOption(
                      icon: HugeIcons.strokeRoundedFile01,
                      label: 'File',
                      onTap: () async {
                        Navigator.pop(context);
                        final a = await AttachmentService.pickDocument();
                        if (a != null && mounted) widget.onAttachmentChanged(a);
                      },
                    ),
                    _AttachmentGridOption(
                      icon: HugeIcons.strokeRoundedScan,
                      label: 'Scan',
                      onTap: () async {
                        final onChanged = widget.onAttachmentChanged;
                        final ctx = context;
                        Navigator.pop(context);
                        // Small delay so the bottom sheet fully dismisses before
                        // the permission dialog or scanner presents itself.
                        await Future<void>.delayed(const Duration(milliseconds: 400));
                        // VNDocumentCameraViewController does NOT request camera
                        // permission itself — it calls didFailWithError if the
                        // permission was previously denied. Gate explicitly so we
                        // can surface a useful message instead of a cryptic error.
                        final camPerm = await Permission.camera.request();
                        if (!camPerm.isGranted) {
                          if (ctx.mounted) {
                            BudToast.show(
                              ctx,
                              'Camera permission required for scanning. Enable it in Settings > Privacy > Camera.',
                              isError: true,
                              duration: const Duration(seconds: 5),
                            );
                          }
                          return;
                        }
                        try {
                          final paths = await CunningDocumentScanner.getPictures(
                            noOfPages: 1,
                            isGalleryImportAllowed: false,
                          );
                          if (paths == null || paths.isEmpty) return;
                          final path = paths.first;
                          final fileSize = await File(path).length();
                          final text = await AttachmentService.ocrImage(path);
                          onChanged(Attachment(
                            kind: AttachmentKind.image,
                            fileName: 'scan.jpg',
                            filePath: path,
                            extractedText: text,
                            fileSize: fileSize,
                          ));
                        } catch (e) {
                          if (ctx.mounted) {
                            BudToast.show(
                              ctx,
                              'Scan failed: ${e.toString().split('\n').first}',
                              isError: true,
                              duration: const Duration(seconds: 4),
                            );
                          }
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 4),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Tap-to-record audio classifier button.
// Idle = grey + mic icon. Recording = pulsing primary + stop icon.
class _ClassifyButton extends StatefulWidget {
  final bool classifying;
  final VoidCallback onTap;

  const _ClassifyButton({required this.classifying, required this.onTap});

  @override
  State<_ClassifyButton> createState() => _ClassifyButtonState();
}

class _ClassifyButtonState extends State<_ClassifyButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _scale = Tween<double>(begin: 1.0, end: 1.2).animate(
      CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
    );
  }

  @override
  void didUpdateWidget(_ClassifyButton old) {
    super.didUpdateWidget(old);
    if (widget.classifying && !old.classifying) {
      _pulse.repeat(reverse: true);
    } else if (!widget.classifying && old.classifying) {
      _pulse.stop();
      _pulse.reset();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      child: ScaleTransition(
        scale: _scale,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: widget.classifying ? BudsColors.primary : BudsColors.of(context).border,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: widget.classifying
                ? const Icon(Icons.stop_rounded, color: Colors.white, size: 20)
                : const HugeIcon(
                    icon: HugeIcons.strokeRoundedMic01,
                    color: Colors.white,
                    size: 20,
                  ),
          ),
        ),
      ),
    );
  }
}

// Tap-to-toggle voice conversation button.
// Inactive = grey + waveform. Listening = primary + mic. Speaking = primary + volume.
class _VoiceModeButton extends StatelessWidget {
  final bool active;
  final bool listening;
  final bool speaking;
  final VoidCallback onTap;

  const _VoiceModeButton({
    required this.active,
    required this.listening,
    required this.speaking,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final icon = speaking
        ? HugeIcons.strokeRoundedVolumeHigh
        : listening
            ? HugeIcons.strokeRoundedMic01
            : HugeIcons.strokeRoundedVoice;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: active ? BudsColors.primary : BudsColors.of(context).border,
          shape: BoxShape.circle,
        ),
        child: Center(
          child: HugeIcon(icon: icon, color: Colors.white, size: 20),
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
  final ValueNotifier<String?>? toolStatusNotifier;
  final bool isLast;
  const _Bubble({
    required this.message,
    this.streamingNotifier,
    this.toolStatusNotifier,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return message.role == MessageRole.user
        ? _UserBubble(message: message)
        : _AssistantText(
            message: message,
            streamingNotifier: streamingNotifier,
            toolStatusNotifier: toolStatusNotifier,
            isLast: isLast);
  }
}

class _UserBubble extends StatelessWidget {
  final ChatMessage message;
  const _UserBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final hasImage = message.imagePath != null;
    final hasDoc = message.attachmentName != null;
    final hasText = message.content.isNotEmpty;
    final fontSize = context.select<SettingsState, double>((s) => s.fontSize);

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
        child: ClipRRect(
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(20),
            topRight: Radius.circular(20),
            bottomLeft: Radius.circular(20),
            bottomRight: Radius.circular(4),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasImage)
                Image.file(
                  File(message.imagePath!),
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: 180,
                  // Cap the decoded bitmap in Flutter's ImageCache to ~480px wide.
                  // Without this, a 1280px image decodes to ~6MB per message and
                  // the cache grows unbounded across the conversation.
                  cacheWidth: 480,
                  errorBuilder: (_, __, ___) => const SizedBox(height: 180),
                ),
              if (hasDoc)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    hasImage ? 6 : 10,
                    12,
                    hasText ? 2 : 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        message.isAudioAttachment
                            ? Icons.music_note_outlined
                            : Icons.insert_drive_file_outlined,
                        color: Colors.white70,
                        size: 13,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          message.attachmentName!,
                          style: GoogleFonts.poppins(
                              color: Colors.white70, fontSize: 11),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              if (hasText)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    14,
                    hasImage || hasDoc ? 4 : 10,
                    14,
                    10,
                  ),
                  child: SelectableText(
                    message.content,
                    style: GoogleFonts.poppins(
                        color: Colors.white, fontSize: fontSize, height: 1.5),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AssistantText extends StatelessWidget {
  final ChatMessage message;
  final ValueNotifier<String>? streamingNotifier;
  final ValueNotifier<String?>? toolStatusNotifier;
  final bool isLast;
  const _AssistantText({
    required this.message,
    this.streamingNotifier,
    this.toolStatusNotifier,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    if (message.isStreaming && streamingNotifier != null) {
      return ValueListenableBuilder<String>(
        valueListenable: streamingNotifier!,
        builder: (_, content, __) {
          // During tool execution content is cleared — show tool status instead
          if (content.isEmpty && toolStatusNotifier != null) {
            return ValueListenableBuilder<String?>(
              valueListenable: toolStatusNotifier!,
              builder: (_, status, __) => status != null
                  ? _buildToolStatus(context, status)
                  : _buildContent(context, content, isStreaming: true),
            );
          }
          return _buildContent(context, content, isStreaming: true);
        },
      );
    }
    return _buildContent(context, message.content, isStreaming: message.isStreaming);
  }

  Widget _buildToolStatus(BuildContext context, String status) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 24, 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              color: BudsColors.primaryMuted,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            status,
            style: GoogleFonts.poppins(
              color: c.textMuted,
              fontSize: 13,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }

  // Pre-process LaTeX math delimiters into tagged markdown constructs so the
  // element builder can intercept and render them with flutter_math_fork.
  // Display math ($$...$$, \[...\]) → ```math code block.
  // Inline math ($...$, \(...\)) → `imath:...` inline code.
  static String _preprocessMath(String text) {
    // Display: $$...$$ — must run before single-$ to avoid double-match
    text = text.replaceAllMapped(
      RegExp(r'\$\$([\s\S]+?)\$\$'),
      (m) => '\n```math\n${m[1]!.trim()}\n```\n',
    );
    // Display: \[...\]
    text = text.replaceAllMapped(
      RegExp(r'\\\[([\s\S]+?)\\\]'),
      (m) => '\n```math\n${m[1]!.trim()}\n```\n',
    );
    // Inline: \(...\)
    text = text.replaceAllMapped(
      RegExp(r'\\\((.+?)\\\)', dotAll: false),
      (m) => '`imath:${m[1]!.trim()}`',
    );
    // Inline: $...$ — skips currency ($100, $1.50) and already-replaced $$
    text = text.replaceAllMapped(
      RegExp(r'(?<!\$)\$(?!\$)(?!\d)([^\n\$]{1,120}?)\$(?!\$)'),
      (m) => '`imath:${m[1]!.trim()}`',
    );
    return text;
  }

  Widget _buildContent(BuildContext context, String content, {required bool isStreaming}) {
    if (content.isEmpty && !isStreaming) return const SizedBox.shrink();
    final c = BudsColors.of(context);
    final showDots = content.isEmpty && isStreaming;
    final fontSize = context.select<SettingsState, double>((s) => s.fontSize);

    final baseText = GoogleFonts.poppins(color: c.textPrimary, fontSize: fontSize, height: 1.7);
    final sheet = MarkdownStyleSheet(
      p: baseText,
      strong: baseText.copyWith(fontWeight: FontWeight.w700),
      em: baseText.copyWith(fontStyle: FontStyle.italic),
      del: baseText.copyWith(
        color: c.textMuted,
        decoration: TextDecoration.lineThrough,
      ),
      h1: GoogleFonts.poppins(color: c.textPrimary, fontSize: 22, fontWeight: FontWeight.w700, height: 1.4),
      h2: GoogleFonts.poppins(color: c.textPrimary, fontSize: 19, fontWeight: FontWeight.w700, height: 1.4),
      h3: GoogleFonts.poppins(color: c.textPrimary, fontSize: 17, fontWeight: FontWeight.w600, height: 1.4),
      h4: GoogleFonts.poppins(color: c.textPrimary, fontSize: 15, fontWeight: FontWeight.w600, height: 1.4),
      // Inline code — monospace, subtle surface highlight, primary-tinted text
      code: GoogleFonts.sourceCodePro(
        color: BudsColors.primary,
        fontSize: 13,
        backgroundColor: c.surfaceHigh,
      ),
      codeblockDecoration: const BoxDecoration(),
      codeblockPadding: EdgeInsets.zero,
      // Blockquote — left rule in primary color, muted italic text
      blockquoteDecoration: BoxDecoration(
        color: c.surfaceHigh,
        border: Border(left: BorderSide(color: BudsColors.primaryMuted, width: 3)),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(4),
          bottomRight: Radius.circular(4),
        ),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
      blockquote: GoogleFonts.poppins(
        color: c.textMuted,
        fontSize: 14,
        height: 1.6,
        fontStyle: FontStyle.italic,
      ),
      listBullet: GoogleFonts.poppins(color: c.textMuted, fontSize: 15),
      listIndent: 20,
      // Tables
      tableHead: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
      tableBody: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13),
      tableBorder: TableBorder.all(color: c.border, width: 0.8),
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      tableHeadAlign: TextAlign.left,
      // Links
      a: GoogleFonts.poppins(
        color: BudsColors.primary,
        fontSize: 15,
        decoration: TextDecoration.underline,
        decorationColor: BudsColors.primaryMuted,
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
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
              data: _preprocessMath(content),
              selectable: !isStreaming,
              softLineBreak: true,
              extensionSet: md.ExtensionSet.gitHubFlavored,
              builders: {'code': _CodeElementBuilder()},
              onTapLink: (_, href, __) async {
                if (href == null) return;
                final uri = Uri.tryParse(href);
                if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
              },
              sizedImageBuilder: (config) {
                final alt = config.alt;
                final title = config.title;
                final uri = config.uri;
                final label = (alt != null && alt.isNotEmpty)
                    ? alt
                    : (title != null && title.isNotEmpty ? title : uri.toString());
                return Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: c.surfaceHigh,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      HugeIcon(
                        icon: HugeIcons.strokeRoundedImage01,
                        color: c.textMuted,
                        size: 14,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          style: GoogleFonts.poppins(
                            color: c.textMuted,
                            fontSize: 12,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                );
              },
              checkboxBuilder: (checked) => Padding(
                padding: const EdgeInsets.only(right: 6, bottom: 1),
                child: Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    color: checked ? BudsColors.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(
                      color: checked ? BudsColors.primary : c.border,
                      width: 1.5,
                    ),
                  ),
                  child: checked
                      ? const Icon(Icons.check_rounded, color: Colors.white, size: 10)
                      : null,
                ),
              ),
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
                      if (context.mounted) BudToast.show(context, 'Copied');
                    },
                  ),
                  const SizedBox(width: 8),
                  _TtsSpeaker(text: content),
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

class _TtsSpeaker extends StatefulWidget {
  final String text;
  const _TtsSpeaker({required this.text});

  @override
  State<_TtsSpeaker> createState() => _TtsSpeakerState();
}

class _TtsSpeakerState extends State<_TtsSpeaker> {
  // Lazy — created only on first tap so model loading doesn't race
  // with AVAudioSession initialization.
  FlutterTts? _tts;
  bool _speaking = false;

  @override
  void dispose() {
    _tts?.stop();
    super.dispose();
  }

  Future<FlutterTts> _ensureTts() async {
    if (_tts != null) return _tts!;
    _tts = FlutterTts();
    await _tts!.setLanguage('en-US');
    await _tts!.setSpeechRate(0.5);
    _tts!.setCompletionHandler(() {
      if (mounted) setState(() => _speaking = false);
    });
    _tts!.setCancelHandler(() {
      if (mounted) setState(() => _speaking = false);
    });
    return _tts!;
  }

  Future<void> _toggle() async {
    if (_speaking) {
      await _tts?.stop();
      if (mounted) setState(() => _speaking = false);
    } else {
      final tts = await _ensureTts();
      await tts.speak(widget.text);
      if (mounted) setState(() => _speaking = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Tooltip(
      message: _speaking ? 'Stop' : 'Read aloud',
      child: GestureDetector(
        onTap: _toggle,
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: _speaking
                ? c.surfaceHigh
                : c.surfaceHigh,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _speaking ? BudsColors.primary : c.border,
            ),
          ),
          child: HugeIcon(
            icon: _speaking
                ? HugeIcons.strokeRoundedStop
                : HugeIcons.strokeRoundedVolumeHigh,
            color: _speaking ? BudsColors.primary : c.textMuted,
            size: 14,
          ),
        ),
      ),
    );
  }
}

// ── Code syntax highlighting ───────────────────────────────────────────────

String _normalizeLanguage(String lang) => switch (lang.toLowerCase()) {
      'py' => 'python',
      'js' => 'javascript',
      'ts' => 'typescript',
      'rs' => 'rust',
      'rb' => 'ruby',
      'sh' || 'zsh' => 'bash',
      'yml' => 'yaml',
      'cpp' || 'c++' => 'cpp',
      'golang' => 'go',
      '' => 'plaintext',
      final s => s,
    };

class _CodeElementBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final classAttr = element.attributes['class'] ?? '';
    final text = element.textContent;

    // Inline math — `imath:...` pre-processed from $...$ and \(...\)
    if (classAttr.isEmpty && text.startsWith('imath:')) {
      final tex = text.substring(6);
      final c = BudsColors.of(context);
      final style = preferredStyle ?? TextStyle(color: c.textPrimary, fontSize: 15);
      return Math.tex(
        tex,
        mathStyle: MathStyle.text,
        textStyle: style.copyWith(fontSize: style.fontSize ?? 15),
        onErrorFallback: (_) => Text(
          tex,
          style: GoogleFonts.sourceCodePro(
            color: BudsColors.primary,
            fontSize: 13,
            backgroundColor: BudsColors.of(context).surfaceHigh,
          ),
        ),
      );
    }

    // Fenced code block with no language tag: the markdown block parser always
    // appends a trailing '\n' to the code content; inline code never has one.
    if (classAttr.isEmpty && text.endsWith('\n')) {
      return _CodeBlock(code: text.trimRight(), language: '');
    }

    // Only intercept fenced code blocks from here
    if (!classAttr.startsWith('language-')) return null;
    final lang = classAttr.substring('language-'.length);

    // Display math block — ```math ... ```
    if (lang == 'math') {
      return _MathBlock(tex: text.trimRight());
    }

    return _CodeBlock(code: text.trimRight(), language: lang);
  }
}

class _MathBlock extends StatelessWidget {
  final String tex;
  const _MathBlock({required this.tex});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 14),
      decoration: BoxDecoration(
        color: c.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border, width: 0.8),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Math.tex(
          tex,
          mathStyle: MathStyle.display,
          textStyle: TextStyle(color: c.textPrimary, fontSize: 16),
          onErrorFallback: (_) => Text(
            tex,
            style: GoogleFonts.sourceCodePro(color: c.textMuted, fontSize: 13),
          ),
        ),
      ),
    );
  }
}

class _CodeBlock extends StatefulWidget {
  final String code;
  final String language;
  const _CodeBlock({required this.code, required this.language});

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final displayLang = widget.language.isEmpty ? 'code' : widget.language;
    final normalizedLang = _normalizeLanguage(widget.language);

    // Strip the theme's background so our container color shows through.
    final baseTheme = isDark ? atomOneDarkTheme : atomOneLightTheme;
    final theme = {
      ...baseTheme,
      'root': (baseTheme['root'] ?? const TextStyle()).copyWith(
        backgroundColor: Colors.transparent,
        color: c.textPrimary,
      ),
    };

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: c.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border, width: 0.8),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
            child: Row(
              children: [
                Text(
                  displayLang,
                  style: GoogleFonts.sourceCodePro(
                    color: c.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.3,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: _copy,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: _copied
                          ? c.surfaceHigh
                          : c.surface,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _copied
                            ? BudsColors.primary
                            : c.border,
                      ),
                    ),
                    child: Text(
                      _copied ? 'Copied!' : 'Copy',
                      style: GoogleFonts.poppins(
                        color: _copied ? BudsColors.success : c.textMuted,
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 0.5, color: c.border),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(14),
            child: HighlightView(
              widget.code,
              language: normalizedLang,
              theme: theme,
              padding: EdgeInsets.zero,
              textStyle: GoogleFonts.sourceCodePro(fontSize: 13, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────────────────────────

class _StreamingDots extends StatefulWidget {
  const _StreamingDots();

  @override
  State<_StreamingDots> createState() => _StreamingDotsState();
}

// ── Attachment UI ─────────────────────────────────────────────────────────────

class _AttachmentChip extends StatelessWidget {
  final Attachment attachment;
  final VoidCallback onRemove;
  const _AttachmentChip({required this.attachment, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Row(
        children: [
          if (attachment.isImage)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(
                File(attachment.filePath),
                width: 48,
                height: 48,
                fit: BoxFit.cover,
                cacheWidth: 96,
                errorBuilder: (_, __, ___) => _docIcon(c),
              ),
            )
          else
            _docIcon(c),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  attachment.fileName,
                  style: GoogleFonts.poppins(
                    color: c.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  attachment.formattedSize,
                  style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: onRemove,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.close, color: c.textMuted, size: 18),
            ),
          ),
        ],
      ),
    );
  }

  Widget _docIcon(BudsColors c) => Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: c.surfaceHigh,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(Icons.insert_drive_file_outlined,
            color: BudsColors.primary, size: 24),
      );
}

class _AttachmentGridOption extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final VoidCallback onTap;
  const _AttachmentGridOption({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HugeIcon(icon: icon, color: BudsColors.primary, size: 40),
          const SizedBox(height: 10),
          Text(
            label,
            style: GoogleFonts.poppins(
              color: c.textMuted,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────────────────────────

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
