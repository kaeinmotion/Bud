import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/attachment.dart';
import '../models/bud_persona.dart';
import '../services/attachment_service.dart';
import '../services/audio_classifier_service.dart';
import '../services/conversation_store.dart';
import '../services/core_ml_service.dart';
import '../services/llm_service.dart';
import '../services/remote_llm_service.dart';

export '../services/conversation_store.dart' show ConversationSummary;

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
  final RemoteLlmService _remoteLlmService = RemoteLlmService();
  CoreMLService? _coreMLService;
  AudioClassifierService? _audioClassifierService;

  final List<ChatMessage> _messages = [];
  List<ConversationSummary> _history = [];
  bool _isGenerating = false;
  String? _error;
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

  final streamingContent = ValueNotifier<String>('');
  String? remoteAddress;
  BudPersona? activeBud;

  ChatState(this._llmService) {
    _init();
  }

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<ConversationSummary> get history => List.unmodifiable(_history);
  bool get isGenerating => _isGenerating;
  String? get error => _error;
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
    _activeConversationId = id;
    _activeConversationCreatedAt = summary.createdAt;
    _lastSavedMsgCount = msgs.length; // all existing messages are already saved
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

    if (results.isEmpty) {
      _messages.add(const ChatMessage(
        role: MessageRole.assistant,
        content: 'No results returned. The audio may be too short or silent.',
      ));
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
    }

    notifyListeners();
    _autosave();
  }

  Future<void> sendMessage(String text, {Attachment? attachment}) async {
    if (isAudioClassifier) return; // text chat not available in classifier mode
    final userText = text.trim();
    final hasContent = userText.isNotEmpty || attachment != null;
    if (!hasContent || _isGenerating) return;

    // Determine display content
    final displayContent = userText.isNotEmpty
        ? userText
        : attachment!.isImage
            ? ''
            : 'Summarize this document.';

    // Build context injection for documents and image OCR
    String? contextText;
    String? imageBase64;

    if (attachment != null) {
      if (attachment.isDocument && attachment.extractedText != null) {
        final truncated = _truncateContext(attachment.extractedText!);
        contextText =
            '[Document: ${attachment.fileName}]\n$truncated\n[End of document]';
      } else if (attachment.isImage) {
        if (isUsingRemote && attachment.imageBytes != null) {
          imageBase64 = base64Encode(attachment.imageBytes!);
        } else {
          // Local model: try OCR to extract text from image
          final ocrText = await AttachmentService.ocrImage(attachment.filePath);
          if (ocrText != null && ocrText.trim().isNotEmpty) {
            contextText = '[Image — OCR extracted text]\n${ocrText.trim()}';
          } else {
            contextText =
                '[Image attached. You cannot view images — ask the user to describe what is relevant in the image.]';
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

    // Save the user message immediately so closing the app mid-generation
    // doesn't lose it. The assistant reply is saved after streaming completes.
    _autosave();

    // Build effective prompt text for remote — include context directly in text
    String remoteText = displayContent;
    if (contextText != null) remoteText = '$contextText\n\n$displayContent';
    if (imageBase64 != null) remoteText = '<image>\n$displayContent';

    final prompt = isUsingRemote ? remoteText : _buildPrompt();
    _messages.add(const ChatMessage(
        role: MessageRole.assistant, content: '', isStreaming: true));
    _isGenerating = true;
    _error = null;
    notifyListeners();

    final buffer = StringBuffer();

    try {
      final Stream<String> tokenStream;
      if (isUsingRemote) {
        tokenStream = _remoteLlmService.chat(remoteText, remoteAddress!,
            imageBase64: imageBase64);
      } else if (isUsingCoreML) {
        tokenStream = _coreMLService!.chat(prompt);
      } else {
        tokenStream = _llmService.chat(
          prompt,
          temperature: activeBud?.temperature,
          maxTokens: activeBud?.maxResponseTokens,
        );
      }

      _generationCompleter = Completer<void>();
      _generationSub = tokenStream.listen(
        (token) {
          buffer.write(token);
          streamingContent.value = buffer.toString();
        },
        onDone: () => _generationCompleter?.complete(),
        onError: (e) => _generationCompleter?.completeError(e),
        cancelOnError: true,
      );
      await _generationCompleter!.future;
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      if (!msg.contains('cancel') && !msg.contains('Cancel')) {
        _error = msg;
      }
    } finally {
      _generationSub = null;
      _generationCompleter = null;
    }

    streamingContent.value = '';
    _isGenerating = false;

    if (buffer.isEmpty && _error == null) {
      _messages.removeLast();
      _error = 'No response generated. Try reloading the model.';
    } else {
      _messages[_messages.length - 1] = _messages.last
          .copyWith(content: _stripStopTokens(buffer.toString()), isStreaming: false);
    }

    notifyListeners();
    _autosave();
  }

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
    await _generationSub?.cancel();
    _generationSub = null;
    if (isUsingCoreML) {
      await _coreMLService?.stopGeneration();
    } else {
      await _llmService.stopGeneration();
    }
    _generationCompleter?.complete();
    _generationCompleter = null;
  }

  static String _stripStopTokens(String text) {
    const stops = ['<|im_end|>', '<|endoftext|>', '<|eot_id|>', '</s>'];
    for (final stop in stops) {
      final idx = text.indexOf(stop);
      if (idx != -1) return text.substring(0, idx).trimRight();
    }
    return text;
  }

  static String _truncateContext(String text) {
    const limit = 8000;
    if (text.length <= limit) return text;
    return '${text.substring(0, limit)}\n[Truncated — document too long]';
  }

  String _buildPrompt() {
    final buf = StringBuffer();
    final template = _detectChatTemplate();
    final msgs = _messages
        .where((m) => !(m.isStreaming && m.content.isEmpty))
        .toList();
    // Token-aware truncation: keep as many recent messages as fit in ~6000 chars
    // (~1500 tokens at 4 chars/token), leaving headroom for the system prompt and
    // the model's response. Always keeps at least the last 2 messages.
    const charBudget = 6000;
    int charTotal = 0;
    int windowStart = msgs.length;
    while (windowStart > 0) {
      final m = msgs[windowStart - 1];
      final len = (m.contextText?.length ?? 0) + m.content.length;
      if (charTotal + len > charBudget && windowStart < msgs.length) break;
      charTotal += len;
      windowStart--;
    }
    final minStart = msgs.length > 2 ? msgs.length - 2 : 0;
    final window = msgs.sublist(windowStart.clamp(0, minStart));

    String effectiveContent(ChatMessage msg) => msg.contextText != null
        ? '${msg.contextText}\n\n${msg.content}'
        : msg.content;

    switch (template) {
      case 'llama3':
        buf.write(
            '<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\n'
            '${activeBud?.systemPrompt ?? 'You are a helpful AI assistant.'}<|eot_id|>');
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<|start_header_id|>user<|end_header_id|>\n\n'
                '${effectiveContent(msg)}<|eot_id|>');
          } else if (msg.content.isNotEmpty) {
            buf.write('<|start_header_id|>assistant<|end_header_id|>\n\n'
                '${msg.content}<|eot_id|>');
          }
        }
        buf.write('<|start_header_id|>assistant<|end_header_id|>\n\n');

      case 'mistral':
        // Mistral: no system token — inject persona as a preamble in the first [INST].
        final mistralSystem = activeBud?.systemPrompt;
        String? pendingUser;
        bool firstUser = true;
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            final content = effectiveContent(msg);
            pendingUser = (firstUser && mistralSystem != null)
                ? '$mistralSystem\n\n$content'
                : content;
            firstUser = false;
          } else if (msg.content.isNotEmpty && pendingUser != null) {
            buf.write('[INST] $pendingUser [/INST] ${msg.content}</s>');
            pendingUser = null;
          }
        }
        if (pendingUser != null) buf.write('[INST] $pendingUser [/INST]');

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
        buf.write('<start_of_turn>model\n');

      default: // ChatML — Qwen, Phi-3, OpenHermes, many instruct models
        buf.write(
            '<|im_start|>system\n${activeBud?.systemPrompt ?? 'You are a helpful AI assistant.'}<|im_end|>\n');
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<|im_start|>user\n'
                '${effectiveContent(msg)}<|im_end|>\n');
          } else if (msg.content.isNotEmpty) {
            buf.write('<|im_start|>assistant\n'
                '${msg.content}<|im_end|>\n');
          }
        }
        buf.write('<|im_start|>assistant\n');
    }

    return buf.toString();
  }

  String _detectChatTemplate() {
    final id = (_currentModelId ?? '').toLowerCase();
    if (id.contains('llama-3') ||
        id.contains('llama3') ||
        id.contains('meta-llama/llama-3')) {
      return 'llama3';
    }
    if (id.contains('mistral') || id.contains('mixtral')) {
      return 'mistral';
    }
    if (id.contains('gemma')) {
      return 'gemma';
    }
    return 'chatml';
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
    // Force a full save on next autosave to delete orphaned DB rows.
    _lastSavedMsgCount = 0;
    notifyListeners();
    await sendMessage(lastUser.content);
  }

  void dismissError() {
    _error = null;
    notifyListeners();
  }

  void clear() {
    _messages.clear();
    _activeConversationId = null;
    _activeConversationCreatedAt = null;
    _lastSavedMsgCount = 0;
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
    _activeConversationId = summary.id;
    _activeConversationCreatedAt = summary.createdAt;
    _lastSavedMsgCount = msgs.length;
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
      _activeConversationId = null;
      _activeConversationCreatedAt = null;
      _lastSavedMsgCount = 0;
      SharedPreferences.getInstance()
          .then((p) => p.remove('bud_active_conv_id'));
    }
    notifyListeners();
  }

  Future<void> reloadHistory() async {
    _history = await ConversationStore.loadSummaries();
    notifyListeners();
  }
}
