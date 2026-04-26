import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/conversation_store.dart';
import '../services/llm_service.dart';
import '../services/remote_llm_service.dart';

export '../services/conversation_store.dart' show ConversationSummary;

enum MessageRole { user, assistant }

class ChatMessage {
  final MessageRole role;
  final String content;
  final bool isStreaming;

  const ChatMessage({
    required this.role,
    required this.content,
    this.isStreaming = false,
  });

  ChatMessage copyWith({String? content, bool? isStreaming}) => ChatMessage(
        role: role,
        content: content ?? this.content,
        isStreaming: isStreaming ?? this.isStreaming,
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
      remoteAddress != null &&
      remoteAddress!.isNotEmpty;

  void setCurrentModelId(String? modelId) => _currentModelId = modelId;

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

  Future<void> sendMessage(String text) async {
    final userText = text.trim();
    if (userText.isEmpty || _isGenerating) return;

    _messages.add(ChatMessage(role: MessageRole.user, content: userText));
    final prompt = isUsingRemote ? userText : _buildPrompt();
    _messages.add(const ChatMessage(
        role: MessageRole.assistant, content: '', isStreaming: true));
    _isGenerating = true;
    _error = null;
    notifyListeners();

    final buffer = StringBuffer();

    try {
      final tokenStream = isUsingRemote
          ? _remoteLlmService.chat(userText, remoteAddress!)
          : _llmService.chat(prompt);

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
          .copyWith(content: buffer.toString(), isStreaming: false);
    }

    notifyListeners();
    _autosave();
  }

  // Incremental autosave — only new messages appended to SQLite.
  // startSeq == 0 triggers a full delete+reinsert (safe after regenerate).
  void _autosave() {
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

    _lastSavedMsgCount = nonStreaming.length;

    ConversationStore.appendMessages(
      id: id,
      // startSeq == 0 → pass ALL messages for full save
      messages: startSeq == 0 ? nonStreaming : newMsgs,
      startSeq: startSeq,
      title: title,
      preview: preview,
      modelId: _currentModelId,
      createdAt: _activeConversationCreatedAt!,
    ).then((_) async {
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
    });
  }

  Future<void> stopGeneration() async {
    if (!_isGenerating) return;
    await _generationSub?.cancel();
    _generationSub = null;
    // Stop C++ before completing the completer to eliminate the race with
    // the next sendMessage call starting a new generation.
    await _llmService.stopGeneration();
    _generationCompleter?.complete();
    _generationCompleter = null;
  }

  String _buildPrompt() {
    final buf = StringBuffer();
    final msgs = _messages
        .where((m) => !(m.isStreaming && m.content.isEmpty))
        .toList();
    final window =
        msgs.length > 20 ? msgs.sublist(msgs.length - 20) : msgs;
    for (final msg in window) {
      if (msg.role == MessageRole.user) {
        buf.write('<|im_start|>user\n${msg.content}<|im_end|>\n');
      } else if (msg.content.isNotEmpty) {
        buf.write(
            '<|im_start|>assistant\n${msg.content}<|im_end|>\n');
      }
    }
    buf.write('<|im_start|>assistant\n');
    return buf.toString();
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
