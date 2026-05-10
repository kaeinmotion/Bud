import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/attachment.dart';
import '../models/bud_persona.dart';
import '../services/audio_classifier_service.dart';
import '../services/context_compactor.dart';
import '../services/conversation_store.dart';
import '../services/core_ml_service.dart';
import '../services/intent_prefetcher.dart';
import '../services/llm_service.dart';
import '../services/mobile_tools_service.dart';
import '../services/remote_llm_service.dart';
import '../services/skill_service.dart';
import '../models/bud_skill.dart';
import '../state/settings_state.dart';

export '../services/conversation_store.dart' show ConversationSummary;

class _ToolRound {
  final String assistantText;
  final String toolResult;
  const _ToolRound({required this.assistantText, required this.toolResult});
}

enum MessageRole { user, assistant }

class ChatMessage {
  final MessageRole role;
  final String content;
  final bool isStreaming;
  // Session-only — not persisted to SQLite (images move, context is re-injected on reload)
  final String? imagePath;
  final String? attachmentName;
  final bool isAudioAttachment;
  final String? contextText; // injected into prompt, not displayed

  const ChatMessage({
    required this.role,
    required this.content,
    this.isStreaming = false,
    this.imagePath,
    this.attachmentName,
    this.isAudioAttachment = false,
    this.contextText,
  });

  ChatMessage copyWith({String? content, bool? isStreaming}) => ChatMessage(
        role: role,
        content: content ?? this.content,
        isStreaming: isStreaming ?? this.isStreaming,
        imagePath: imagePath,
        attachmentName: attachmentName,
        isAudioAttachment: isAudioAttachment,
        contextText: contextText,
      );

  Map<String, dynamic> toJson() => {'role': role.name, 'content': content};

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: MessageRole.values.byName(j['role'] as String),
        content: j['content'] as String,
      );
}

// Full conversation with messages — used only for the active session.
// The history list uses ConversationSummary (no messages array).
class ChatConversation {
  final String id;
  final String title;
  final DateTime createdAt;
  final List<ChatMessage> messages;
  final String? modelId;

  const ChatConversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.messages,
    this.modelId,
  });
}

class ChatState extends ChangeNotifier {
  final LlmService _llmService;
  final SettingsState _settings;
  final RemoteLlmService _remoteLlmService = RemoteLlmService();
  CoreMLService? _coreMLService;
  AudioClassifierService? _audioClassifierService;

  final List<ChatMessage> _messages = [];
  List<ConversationSummary> _history = [];
  bool _isGenerating = false;
  String? _error;
  double _tokensPerSec = 0;
  StreamSubscription<String>? _generationSub;
  Completer<void>? _generationCompleter;

  // Active conversation tracking — all persisted to SharedPreferences.
  String? _activeConversationId;
  DateTime? _activeConversationCreatedAt;
  String? _currentModelId;

  // How many non-streaming messages have already been written to SQLite.
  // Only messages at index >= this value are new and need to be appended.
  // Reset to 0 to force a full save (used after regenerate).
  int _lastSavedMsgCount = 0;

  // Opt-1: stream throttle
  DateTime? _lastStreamFlush;

  // Opt-2: chat template cache
  String? _cachedTemplate;
  String? _cachedTemplateForModelId;

  // Opt-3: skill block cache
  String? _cachedSkillBlock;

  // Opt-5: unmodifiable messages view cache
  List<ChatMessage>? _messagesView;

  // Tier-2 long context: LLM-generated rolling summary of messages that have
  // dropped out of the prompt window. Persisted in conversation row.
  String? _rollingSummary;
  int _summarySeq = 0; // highest message index already folded into the summary
  bool _summarizing = false;

  final streamingContent = ValueNotifier<String>('');
  final toolStatus = ValueNotifier<String?>(null);
  bool _stopRequested = false;
  String? remoteAddress;
  BudPersona? _activeBud;
  List<BudSkill> _activeSkills = [];

  BudPersona? get activeBud => _activeBud;
  set activeBud(BudPersona? bud) {
    _activeBud = bud;
    if (bud != null) {
      SkillService.loadSkills(bud.id).then((s) {
        _activeSkills = s;
        _cachedSkillBlock = null;
      });
    } else {
      _activeSkills = [];
      _cachedSkillBlock = null;
    }
  }

  ChatState(this._llmService, {required SettingsState settings})
      : _settings = settings {
    _init();
  }

  List<ChatMessage> get messages => _messagesView ??= List.unmodifiable(_messages);
  List<ConversationSummary> get history => List.unmodifiable(_history);
  bool get isGenerating => _isGenerating;
  String? get error => _error;
  double get tokensPerSec => _tokensPerSec;
  String? get activeConversationId => _activeConversationId;

  bool get isUsingRemote =>
      !_llmService.isLoaded &&
      _coreMLService?.isLoaded != true &&
      remoteAddress != null &&
      remoteAddress!.isNotEmpty;

  bool get isUsingCoreML => _coreMLService?.isLoaded == true;
  bool get isAudioClassifier => _audioClassifierService?.isLoaded == true;
  AudioClassifierService? get audioClassifierService => _audioClassifierService;

  void setCurrentModelId(String? modelId) => _currentModelId = modelId;

  void setCoreMLService(CoreMLService? svc) {
    _coreMLService = svc;
  }

  void setAudioClassifierService(AudioClassifierService? svc) {
    _audioClassifierService = svc;
    notifyListeners();
  }

  Future<void> _init() async {
    await ConversationStore.init();
    _history = await ConversationStore.loadSummaries();
    await _restoreActiveConversation();
    notifyListeners();
  }

  Future<void> _restoreActiveConversation() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString('bud_active_conv_id');
    if (id == null) return;
    final summary = _history.where((c) => c.id == id).firstOrNull;
    if (summary == null) return;
    final msgs = await ConversationStore.loadMessages(id);
    _messages.addAll(msgs);
    _messagesView = null;
    _activeConversationId = id;
    _activeConversationCreatedAt = summary.createdAt;
    _lastSavedMsgCount = msgs.length; // all existing messages are already saved
    final ss = await ConversationStore.loadSummaryState(id);
    _rollingSummary = ss.summary;
    _summarySeq = ss.summarySeq;
  }

  void addClassificationResult(List<ClassificationResult> results, {String? source}) {
    // User bubble — shows what was submitted for classification.
    final label = source != null
        ? source.split('/').last.split('\\').last // basename only
        : 'Microphone recording';
    _messages.add(ChatMessage(
      role: MessageRole.user,
      content: '',
      attachmentName: label,
      isAudioAttachment: true,
    ));
    _messagesView = null;

    if (results.isEmpty) {
      _messages.add(const ChatMessage(
        role: MessageRole.assistant,
        content: 'No results returned. The audio may be too short or silent.',
      ));
      _messagesView = null;
    } else {
      final buf = StringBuffer('**Classification Results:**\n\n');
      for (int i = 0; i < results.length; i++) {
        final r = results[i];
        final pct = (r.probability * 100).toStringAsFixed(1);
        buf.writeln('${i + 1}. **${r.label}** — $pct%');
      }
      _messages.add(ChatMessage(
        role: MessageRole.assistant,
        content: buf.toString().trimRight(),
      ));
      _messagesView = null;
    }

    notifyListeners();
    _autosave();
  }

  Future<void> sendMessage(String text, {Attachment? attachment}) async {
    if (isAudioClassifier) return;
    final userText = text.trim();
    final hasContent = userText.isNotEmpty || attachment != null;
    if (!hasContent || _isGenerating) return;

    _stopRequested = false;

    final displayContent = userText.isNotEmpty
        ? userText
        : attachment!.isImage
            ? ''
            : 'Summarize this document.';

    String? contextText;
    String? imageBase64;

    if (attachment != null) {
      if (attachment.isDocument) {
        final raw = attachment.extractedText ?? '';
        if (raw.trim().isNotEmpty) {
          final truncated = _truncateContext(
              raw,
              contextChars: (_llmService.contextSize * 3).clamp(4000, 24000));
          contextText =
              '[Document: ${attachment.fileName}]\n$truncated\n[End of document]';
        } else {
          contextText =
              '[Document: ${attachment.fileName}]\n[Text could not be extracted from this file — it may be a scanned image PDF or an unsupported format. Ask the user to paste the relevant content directly.]\n[End of document]';
        }
      } else if (attachment.isImage) {
        if (isUsingRemote) {
          final bytes = await File(attachment.filePath).readAsBytes();
          imageBase64 = base64Encode(bytes);
        } else {
          // OCR runs at pick-time (see AttachmentService.pickImage / Scan
          // handler). The local LLM is text-only; if OCR found nothing we
          // tell the model the image had no readable text rather than asking
          // the user to describe it.
          final ocr = attachment.extractedText?.trim() ?? '';
          if (ocr.isNotEmpty) {
            final ocrTruncated = _truncateContext(
                ocr,
                contextChars: (_llmService.contextSize * 3).clamp(1200, 12000));
            contextText = '[Image: ${attachment.fileName}]\n$ocrTruncated\n[End of image text]';
          } else {
            contextText = '[Image: ${attachment.fileName} — no readable text detected. Ask the user what they want to know about it.]';
          }
        }
      }
    }

    _messages.add(ChatMessage(
      role: MessageRole.user,
      content: displayContent,
      imagePath: attachment?.isImage == true ? attachment!.filePath : null,
      attachmentName:
          attachment?.isDocument == true ? attachment!.fileName : null,
      contextText: contextText,
    ));
    _messagesView = null;
    _autosave();

    String remoteText = displayContent;
    if (contextText != null) remoteText = '$contextText\n\n$displayContent';
    if (imageBase64 != null) remoteText = '<image>\n$displayContent';

    _messages.add(const ChatMessage(
        role: MessageRole.assistant, content: '', isStreaming: true));
    _messagesView = null;
    _isGenerating = true;
    _error = null;
    notifyListeners();

    final buffer = StringBuffer();

    try {
      // Pre-fetch live device data before the LLM runs — The Bud only.
      // Small models can't reliably emit tool-call JSON; injecting facts as
      // context bypasses the ReAct loop entirely for common read queries.
      String? prefetchedFacts;
      if (!isUsingRemote && activeBud?.id == 'the_bud' && userText.isNotEmpty) {
        toolStatus.value = 'Checking your device...';
        notifyListeners();
        prefetchedFacts = await IntentPrefetcher.prefetch(userText);
        toolStatus.value = null;
        notifyListeners();
      }

      // Memory pre-flight for local inference — check Jetsam headroom before
      // committing to prompt decode. On 4 GB devices (iPhone 11/12/SE) the kill
      // limit is ~1.35 GB; decoding a long prompt can spike past it mid-decode.
      // Clear the KV cache first if we're low — loses prefix reuse but avoids crash.
      if (!isUsingRemote && _llmService.isLoaded) {
        final headroom = await _llmService.getAvailableMemory();
        if (headroom > 0 && headroom < 200 * 1024 * 1024) {
          debugPrint('[chat] low headroom before inference (${headroom ~/ (1024*1024)} MB) — clearing KV cache');
          await _llmService.clearKvCache();
        }
      }

      final String firstPrompt = isUsingRemote
          ? remoteText
          : _buildPrompt(prefetchedFacts: prefetchedFacts);
      await _streamIntoBuffer(firstPrompt, buffer, imageBase64: imageBase64);

      // Tool-calling loop — works for all buds with skills, and The Bud for write ops.
      final hasSkills = _activeSkills.isNotEmpty;
      final isTheBud  = _activeBud?.id == 'the_bud';
      if (!_stopRequested && !isUsingRemote && (isTheBud || hasSkills)) {
        final toolRounds = <_ToolRound>[];
        for (int i = 0; i < 5; i++) {
          final rawResponse = _stripStopTokens(buffer.toString());
          final toolCall = MobileToolsService.parse(rawResponse);
          if (toolCall == null) break;

          toolStatus.value = _toolDisplayName(toolCall.name);
          streamingContent.value = '';
          notifyListeners();

          // Try built-in tools first, then fall back to user-defined skills.
          final skillResult = hasSkills
              ? await SkillService.execute(_activeSkills, toolCall.name, toolCall.params)
              : null;
          final result = skillResult ?? await MobileToolsService.execute(toolCall);

          toolRounds.add(_ToolRound(assistantText: rawResponse, toolResult: result));

          if (_stopRequested) break;

          buffer.clear();
          toolStatus.value = null;
          await _streamIntoBuffer(
              _buildPrompt(toolRounds: toolRounds, prefetchedFacts: prefetchedFacts),
              buffer);
          if (_stopRequested) break;
        }
        toolStatus.value = null;
      }
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      if (!msg.contains('cancel') && !msg.contains('Cancel')) {
        _error = msg;
      }
    } finally {
      _generationSub = null;
      _generationCompleter = null;
      toolStatus.value = null;
    }

    streamingContent.value = '';
    _isGenerating = false;

    // Sample tok/s at end of generation — one method-channel call instead of per-token.
    if (!isUsingRemote && _llmService.isLoaded) {
      _llmService.getTokensPerSec().then((v) {
        if (v > 0) { _tokensPerSec = v; notifyListeners(); }
      });
    }

    final finalText = _stripStopTokens(buffer.toString());
    // Strip tool_call tags — model should never expose these in the final reply.
    final displayText = finalText.replaceAll(
        RegExp(r'<tool_call>.*?</tool_call>', dotAll: true), '').trim();

    if (displayText.isEmpty && _error == null) {
      // If the model only output a tool call but parse failed (wrong format),
      // don't show the raw XML — ask the user to try a larger model instead.
      final hadToolTag = finalText.contains('<tool_call>');
      if (hadToolTag) {
        _messages[_messages.length - 1] = _messages.last.copyWith(
          content: 'I tried to use a tool but couldn\'t format the request. '
              'Try a larger model (Qwen 2.5 3B or bigger) for tool support.',
          isStreaming: false,
        );
        _messagesView = null;
      } else {
        _messages.removeLast();
        _messagesView = null;
        _error = 'No response generated. Try reloading the model.';
      }
    } else {
      _messages[_messages.length - 1] = _messages.last
          .copyWith(content: displayText, isStreaming: false);
      _messagesView = null;
    }

    notifyListeners();
    _autosave();
  }

  // Streams LLM output into [buffer], updating [streamingContent] each token.
  // A 45-second no-token watchdog cancels generation if the model freezes.
  Future<void> _streamIntoBuffer(String prompt, StringBuffer buffer,
      {String? imageBase64}) async {
    final Stream<String> tokenStream;
    if (isUsingRemote) {
      tokenStream = _remoteLlmService.chat(
          prompt, remoteAddress!,
          imageBase64: imageBase64);
    } else if (isUsingCoreML) {
      tokenStream = _coreMLService!.chat(prompt);
    } else {
      tokenStream = _llmService.chat(
        prompt,
        temperature: activeBud?.temperature,
        maxTokens: activeBud?.maxResponseTokens,
        topP: _settings.defaultTopP,
        topK: _settings.defaultTopK,
        repeatPenalty: _settings.defaultRepeatPenalty,
        minP: _settings.defaultMinP,
      );
    }

    _lastStreamFlush = null;
    _generationCompleter = Completer<void>();
    Timer? watchdog;

    void resetWatchdog() {
      watchdog?.cancel();
      watchdog = Timer(const Duration(seconds: 45), () {
        if (!(_generationCompleter?.isCompleted ?? true)) {
          _generationSub?.cancel();
          _generationCompleter
              ?.completeError(Exception('Generation stalled. Try again.'));
        }
      });
    }

    resetWatchdog();

    _generationSub = tokenStream.listen(
      (token) {
        buffer.write(token);
        resetWatchdog();
        final now = DateTime.now();
        if (_lastStreamFlush == null ||
            now.difference(_lastStreamFlush!).inMilliseconds >= 33) {
          streamingContent.value = buffer.toString();
          _lastStreamFlush = now;
        }
      },
      onDone: () {
        watchdog?.cancel();
        streamingContent.value = buffer.toString(); // final flush
        _lastStreamFlush = null;
        _generationCompleter?.complete();
      },
      onError: (e) {
        watchdog?.cancel();
        _generationCompleter?.completeError(e);
      },
      cancelOnError: true,
    );
    await _generationCompleter!.future;
  }

  static String _toolDisplayName(String toolName) => switch (toolName) {
        'get_datetime'           => 'Checking the time...',
        'get_battery'            => 'Checking battery...',
        'get_storage_info'       => 'Checking storage...',
        'get_clipboard'          => 'Reading clipboard...',
        'set_clipboard'          => 'Copying to clipboard...',
        'get_calendar_events'    => 'Reading your calendar...',
        'create_calendar_event'  => 'Adding to your calendar...',
        'get_reminders'          => 'Reading your reminders...',
        'create_reminder'        => 'Setting a reminder...',
        'search_contacts'        => 'Searching your contacts...',
        'get_contact_details'    => 'Looking up contact...',
        'web_search'             => 'Searching the web...',
        'fetch_webpage'          => 'Reading webpage...',
        'open_url'               => 'Opening...',
        'get_weather'            => 'Checking the weather...',
        _                        => 'Thinking...',
      };

  // Incremental autosave — only new messages appended to SQLite.
  // startSeq == 0 triggers a full delete+reinsert (safe after regenerate).
  // _lastSavedMsgCount is updated only after a successful write so a failed
  // write is retried on the next call rather than silently skipped.
  void _autosave() {
    _runAutosave().catchError((e) {
      _error = 'Save error: $e';
      notifyListeners();
    });
  }

  Future<void> _runAutosave() async {
    final nonStreaming =
        _messages.where((m) => !m.isStreaming).toList();
    if (nonStreaming.isEmpty) return;

    _activeConversationCreatedAt ??= DateTime.now();
    _activeConversationId ??=
        DateTime.now().millisecondsSinceEpoch.toString();

    final id = _activeConversationId!;
    final startSeq = _lastSavedMsgCount;
    final newMsgs = nonStreaming.sublist(startSeq);
    if (newMsgs.isEmpty && startSeq > 0) return;

    final firstUser = nonStreaming
        .where((m) => m.role == MessageRole.user)
        .firstOrNull;
    final title = firstUser == null
        ? 'Untitled'
        : firstUser.content.length > 60
            ? '${firstUser.content.substring(0, 60)}…'
            : firstUser.content;
    final preview = firstUser?.content;

    await ConversationStore.appendMessages(
      id: id,
      messages: startSeq == 0 ? nonStreaming : newMsgs,
      startSeq: startSeq,
      title: title,
      preview: preview,
      modelId: _currentModelId,
      createdAt: _activeConversationCreatedAt!,
    );

    // Only advance the cursor after a confirmed write.
    _lastSavedMsgCount = nonStreaming.length;

    final summary = ConversationSummary(
      id: id,
      title: title,
      preview: preview,
      modelId: _currentModelId,
      createdAt: _activeConversationCreatedAt!,
      updatedAt: DateTime.now(),
      msgCount: nonStreaming.length,
    );
    final idx = _history.indexWhere((c) => c.id == id);
    if (idx == -1) {
      _history.insert(0, summary);
    } else {
      _history.removeAt(idx);
      _history.insert(0, summary);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('bud_active_conv_id', id);
  }

  // Called by LifecycleObserver when the app goes to background/closes.
  // Commits any unsaved messages (including partial mid-stream content) so the
  // session survives a force-quit between sends.
  Future<void> flushPending() async {
    if (_messages.isEmpty) return;
    // If still streaming, write the partial assistant reply as non-streaming
    // so the saved row has real content rather than an empty placeholder.
    final msgs = _messages.map((m) {
      if (m.isStreaming) {
        final partial = streamingContent.value;
        return m.copyWith(
          content: partial.isNotEmpty ? partial : '…',
          isStreaming: false,
        );
      }
      return m;
    }).toList();

    final saved = _lastSavedMsgCount;
    final newMsgs = msgs.sublist(saved);
    if (newMsgs.isEmpty) return;

    _activeConversationCreatedAt ??= DateTime.now();
    _activeConversationId ??= DateTime.now().millisecondsSinceEpoch.toString();
    final id = _activeConversationId!;

    final firstUser = msgs.where((m) => m.role == MessageRole.user).firstOrNull;
    final title = firstUser == null
        ? 'Untitled'
        : firstUser.content.length > 60
            ? '${firstUser.content.substring(0, 60)}…'
            : firstUser.content;

    await ConversationStore.appendMessages(
      id: id,
      messages: saved == 0 ? msgs : newMsgs,
      startSeq: saved,
      title: title,
      preview: firstUser?.content,
      modelId: _currentModelId,
      createdAt: _activeConversationCreatedAt!,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('bud_active_conv_id', id);
  }

  Future<void> stopGeneration() async {
    if (!_isGenerating) return;
    _stopRequested = true;
    await _generationSub?.cancel();
    _generationSub = null;
    if (isUsingCoreML) {
      await _coreMLService?.stopGeneration();
    } else {
      await _llmService.stopGeneration();
    }
    _generationCompleter?.complete();
    _generationCompleter = null;
    toolStatus.value = null;
  }

  static String _stripStopTokens(String text) {
    const stops = ['<|im_end|>', '<|endoftext|>', '<|eot_id|>', '</s>'];
    for (final stop in stops) {
      final idx = text.indexOf(stop);
      if (idx != -1) return text.substring(0, idx).trimRight();
    }
    return text;
  }

  static String _truncateContext(String text, {int contextChars = 8000}) {
    if (text.length <= contextChars) return text;
    return '${text.substring(0, contextChars)}\n[Truncated]';
  }

  // Tiered compaction of dropped messages. Tier 1 (extractive, fast) is used
  // until the dropped count crosses ContextCompactor.llmTierThreshold, after
  // which we fold the prefix into a persisted LLM-driven rolling summary
  // (computed off the critical path) and use the summary as the preamble.
  String? _compactDropped(List<ChatMessage> dropped) {
    if (dropped.isEmpty) return _rollingSummary;
    if (_rollingSummary != null && _rollingSummary!.isNotEmpty) {
      // Anything not yet folded into the summary is still summarised
      // extractively so we don't lose the bridge between summary and window.
      final unfolded = dropped.length > _summarySeq
          ? dropped.sublist(_summarySeq)
          : const <ChatMessage>[];
      final ext = ContextCompactor.condense(unfolded);
      return ext == null
          ? _rollingSummary
          : '${_rollingSummary!}\n[Recent earlier turns]:\n$ext';
    }
    return ContextCompactor.condense(dropped);
  }

  /// Kick off background summarisation when enough messages have dropped
  /// out of the prompt window. Runs at most once per send and never blocks
  /// the user — failures are silently absorbed and retried next turn.
  void _maybeUpdateRollingSummary(List<ChatMessage> dropped) {
    if (_summarizing) return;
    if (dropped.length < ContextCompactor.llmTierThreshold) return;
    if (dropped.length <= _summarySeq) return;
    if (_isGenerating) return; // never run concurrently with a user turn
    _summarizing = true;
    Future.microtask(() async {
      try {
        final segment = dropped.sublist(_summarySeq);
        final fresh = await ContextCompactor.summarize(
          llm: _llmService,
          dropped: segment,
          previous: _rollingSummary,
        );
        if (fresh == null || fresh.isEmpty) return;
        _rollingSummary = fresh;
        _summarySeq = dropped.length;
        final convId = _activeConversationId;
        if (convId != null) {
          await ConversationStore.saveSummary(
            convId: convId,
            summary: fresh,
            summarySeq: _summarySeq,
          );
        }
      } catch (_) {
        // Best effort — extractive tier covers us until next attempt.
      } finally {
        _summarizing = false;
      }
    });
  }

  String _effectiveSystemPrompt() {
    final global = _settings.globalSystemPrompt.trim();
    final budPrompt = activeBud?.systemPrompt ?? '';
    if (global.isEmpty) return budPrompt;
    if (budPrompt.isEmpty) return global;
    return '$global\n\n$budPrompt';
  }

  String _buildPrompt({List<_ToolRound> toolRounds = const [], String? prefetchedFacts}) {
    final buf = StringBuffer();
    final template = _detectChatTemplate();
    final msgs = _messages
        .where((m) => !(m.isStreaming && m.content.isEmpty))
        .toList();
    // Dynamic token budget: reserve 700 tokens for system prompt + model response,
    // use the rest for conversation history. Scales with the loaded context window.
    // ~3.5 chars per token is conservative for mixed English/code content.
    final tokenBudget = (_llmService.contextSize - 700).clamp(512, 24000);
    final charBudget = (tokenBudget * 3.5).round();
    int charTotal = 0;
    int windowStart = msgs.length;
    while (windowStart > 0) {
      final m = msgs[windowStart - 1];
      final len = (m.contextText?.length ?? 0) + m.content.length;
      if (charTotal + len > charBudget && windowStart < msgs.length) break;
      charTotal += len;
      windowStart--;
    }
    // On very small contexts keep only the last exchange to avoid overflow.
    final keepLast = _llmService.contextSize <= 512 ? 1 : 2;
    final minStart = msgs.length > keepLast ? msgs.length - keepLast : 0;
    final window = msgs.sublist(windowStart.clamp(0, minStart));
    // Tiered compaction: extractive bullets always; LLM rolling summary
    // injected when dropped count crossed ContextCompactor.llmTierThreshold.
    final dropped = msgs.sublist(0, windowStart);
    final condensed = _compactDropped(dropped);
    if (windowStart > 0) {
      _maybeUpdateRollingSummary(dropped);
    }

    String effectiveContent(ChatMessage msg) => msg.contextText != null
        ? '${msg.contextText}\n\n${msg.content}'
        : msg.content;

    String systemBody(String? base) {
      final parts = <String>[];
      if (base != null && base.isNotEmpty) parts.add(base);
      if (condensed != null) parts.add('[Earlier conversation]:\n$condensed');
      if (prefetchedFacts != null) parts.add(prefetchedFacts);
      _cachedSkillBlock ??= SkillService.buildSystemPromptBlock(_activeSkills);
      if (_cachedSkillBlock!.isNotEmpty) parts.add(_cachedSkillBlock!);
      return parts.join('\n\n');
    }

    switch (template) {
      case 'llama3':
        buf.write(
            '<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\n'
            '${systemBody(_effectiveSystemPrompt())}<|eot_id|>');
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<|start_header_id|>user<|end_header_id|>\n\n'
                '${effectiveContent(msg)}<|eot_id|>');
          } else if (msg.content.isNotEmpty) {
            buf.write('<|start_header_id|>assistant<|end_header_id|>\n\n'
                '${msg.content}<|eot_id|>');
          }
        }
        for (final round in toolRounds) {
          buf.write('<|start_header_id|>assistant<|end_header_id|>\n\n'
              '${round.assistantText}<|eot_id|>'
              '<|start_header_id|>user<|end_header_id|>\n\n'
              '[Tool result]: ${round.toolResult}<|eot_id|>');
        }
        buf.write('<|start_header_id|>assistant<|end_header_id|>\n\n');

      case 'mistral':
        // Mistral: no system token — inject persona + condensed history as preamble in the first [INST].
        final mistralSystem = systemBody(_effectiveSystemPrompt());
        String? pendingUser;
        bool firstUser = true;
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            final content = effectiveContent(msg);
            pendingUser = firstUser && mistralSystem.isNotEmpty
                ? '$mistralSystem\n\n$content'
                : content;
            firstUser = false;
          } else if (msg.content.isNotEmpty && pendingUser != null) {
            buf.write('[INST] $pendingUser [/INST] ${msg.content}</s>');
            pendingUser = null;
          }
        }
        if (toolRounds.isEmpty) {
          if (pendingUser != null) buf.write('[INST] $pendingUser [/INST]');
        } else {
          // Write pending user turn then tool rounds
          if (pendingUser != null) {
            buf.write('[INST] $pendingUser [/INST]');
          }
          for (final round in toolRounds) {
            buf.write(' ${round.assistantText}</s>'
                '[INST] [Tool result]: ${round.toolResult} [/INST]');
          }
        }

      case 'gemma':
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<start_of_turn>user\n'
                '${effectiveContent(msg)}<end_of_turn>\n');
          } else if (msg.content.isNotEmpty) {
            buf.write('<start_of_turn>model\n'
                '${msg.content}<end_of_turn>\n');
          }
        }
        for (final round in toolRounds) {
          buf.write('<start_of_turn>model\n'
              '${round.assistantText}<end_of_turn>\n'
              '<start_of_turn>user\n'
              '[Tool result]: ${round.toolResult}<end_of_turn>\n');
        }
        buf.write('<start_of_turn>model\n');

      default: // ChatML — Qwen, Phi-3, OpenHermes, many instruct models
        buf.write('<|im_start|>system\n${systemBody(_effectiveSystemPrompt())}<|im_end|>\n');
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<|im_start|>user\n'
                '${effectiveContent(msg)}<|im_end|>\n');
          } else if (msg.content.isNotEmpty) {
            buf.write('<|im_start|>assistant\n'
                '${msg.content}<|im_end|>\n');
          }
        }
        for (final round in toolRounds) {
          buf.write('<|im_start|>assistant\n'
              '${round.assistantText}<|im_end|>\n'
              '<|im_start|>user\n'
              '[Tool result]: ${round.toolResult}<|im_end|>\n');
        }
        buf.write('<|im_start|>assistant\n');
    }

    return buf.toString();
  }

  String _detectChatTemplate() {
    if (_cachedTemplateForModelId == _currentModelId && _cachedTemplate != null) {
      return _cachedTemplate!;
    }
    final id = (_currentModelId ?? '').toLowerCase();
    String template;
    if (id.contains('llama-3') ||
        id.contains('llama3') ||
        id.contains('meta-llama/llama-3')) {
      template = 'llama3';
    } else if (id.contains('mistral') || id.contains('mixtral')) {
      template = 'mistral';
    } else if (id.contains('gemma')) {
      template = 'gemma';
    } else {
      template = 'chatml';
    }
    _cachedTemplate = template;
    _cachedTemplateForModelId = _currentModelId;
    return template;
  }

  Future<void> regenerate() async {
    if (_isGenerating) return;
    final lastUser = _messages.lastWhere(
      (m) => m.role == MessageRole.user,
      orElse: () =>
          const ChatMessage(role: MessageRole.user, content: ''),
    );
    if (lastUser.content.isEmpty) return;
    final idx = _messages.lastIndexOf(lastUser);
    _messages.removeRange(idx, _messages.length);
    _messagesView = null;
    // Force a full save on next autosave to delete orphaned DB rows.
    _lastSavedMsgCount = 0;
    notifyListeners();
    await sendMessage(lastUser.content);
  }

  void dismissError() {
    _error = null;
    notifyListeners();
  }

  void notifyError(String msg) {
    _error = msg;
    notifyListeners();
  }

  void clear() {
    _messages.clear();
    _messagesView = null;
    _activeConversationId = null;
    _activeConversationCreatedAt = null;
    _lastSavedMsgCount = 0;
    _rollingSummary = null;
    _summarySeq = 0;
    _error = null;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.remove('bud_active_conv_id'));
  }

  /// Loads a conversation from history. Async — fetches messages from SQLite.
  Future<void> loadConversation(ConversationSummary summary) async {
    _messages.clear();
    final msgs = await ConversationStore.loadMessages(summary.id);
    _messages.addAll(msgs);
    _messagesView = null;
    _activeConversationId = summary.id;
    _activeConversationCreatedAt = summary.createdAt;
    _lastSavedMsgCount = msgs.length;
    final ss = await ConversationStore.loadSummaryState(summary.id);
    _rollingSummary = ss.summary;
    _summarySeq = ss.summarySeq;
    _error = null;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.setString('bud_active_conv_id', summary.id));
  }

  Future<void> deleteConversation(String id) async {
    await ConversationStore.delete(id);
    _history.removeWhere((c) => c.id == id);
    if (_activeConversationId == id) {
      _messages.clear();
      _messagesView = null;
      _activeConversationId = null;
      _activeConversationCreatedAt = null;
      _lastSavedMsgCount = 0;
      _rollingSummary = null;
      _summarySeq = 0;
      SharedPreferences.getInstance()
          .then((p) => p.remove('bud_active_conv_id'));
    }
    notifyListeners();
  }

  void clearIfAutoClear(SettingsState settings) {
    if (settings.autoClearChat) clear();
  }

  Future<void> reloadHistory() async {
    _history = await ConversationStore.loadSummaries();
    notifyListeners();
  }
}
