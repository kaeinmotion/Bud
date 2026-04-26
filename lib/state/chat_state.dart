import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/bud_storage.dart';
import '../services/llm_service.dart';
import '../services/remote_llm_service.dart';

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

class ChatConversation {
  final String id;
  final String title;
  final DateTime createdAt;
  final List<ChatMessage> messages;

  const ChatConversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.messages,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory ChatConversation.fromJson(Map<String, dynamic> j) =>
      ChatConversation(
        id: j['id'] as String,
        title: j['title'] as String,
        createdAt: DateTime.parse(j['createdAt'] as String),
        messages: (j['messages'] as List)
            .map((m) =>
                ChatMessage.fromJson(Map<String, dynamic>.from(m as Map)))
            .toList(),
      );
}

class ChatState extends ChangeNotifier {
  final LlmService _llmService;
  final RemoteLlmService _remoteLlmService = RemoteLlmService();

  final List<ChatMessage> _messages = [];
  List<ChatConversation> _history = [];
  bool _isGenerating = false;
  String? _error;
  StreamSubscription<String>? _generationSub;
  Completer<void>? _generationCompleter;

  // Fine-grained notifier for the active streaming bubble — bypasses Consumer<ChatState>
  // so the full message list doesn't rebuild on every token.
  final streamingContent = ValueNotifier<String>('');

  // Set by ChatScreen from SettingsState when a remote address is configured.
  String? remoteAddress;

  ChatState(this._llmService) {
    _loadHistory();
    _restoreActiveSession();
  }

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<ChatConversation> get history => List.unmodifiable(_history);
  bool get isGenerating => _isGenerating;
  String? get error => _error;

  bool get isUsingRemote =>
      !_llmService.isLoaded && remoteAddress != null && remoteAddress!.isNotEmpty;

  Future<void> sendMessage(String text) async {
    final userText = text.trim();
    if (userText.isEmpty || _isGenerating) return;

    // Add user message first so _buildPrompt includes it in history
    _messages.add(ChatMessage(role: MessageRole.user, content: userText));

    // Build full multi-turn prompt before adding the streaming placeholder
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
      // Cancellation is not an error worth showing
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
      _messages[_messages.length - 1] =
          _messages.last.copyWith(content: buffer.toString(), isStreaming: false);
    }
    notifyListeners();
    _persistActiveSession();
  }

  Future<void> stopGeneration() async {
    if (!_isGenerating) return;
    await _generationSub?.cancel();
    _generationSub = null;
    // Unblock sendMessage which is awaiting _generationCompleter.future
    _generationCompleter?.complete();
    _generationCompleter = null;
    await _llmService.stopGeneration();
  }

  // Builds a ChatML-formatted prompt from the current message history.
  // Supports Llama 3 instruct, Qwen, Mistral-instruct, and other ChatML models.
  String _buildPrompt() {
    final buf = StringBuffer();
    // Window to last 20 messages (10 turns) — keeps prompt within context limits
    final msgs = _messages
        .where((m) => !(m.isStreaming && m.content.isEmpty))
        .toList();
    final window = msgs.length > 20 ? msgs.sublist(msgs.length - 20) : msgs;
    for (final msg in window) {
      if (msg.role == MessageRole.user) {
        buf.write('<|im_start|>user\n${msg.content}<|im_end|>\n');
      } else if (msg.content.isNotEmpty) {
        buf.write('<|im_start|>assistant\n${msg.content}<|im_end|>\n');
      }
    }
    buf.write('<|im_start|>assistant\n');
    return buf.toString();
  }

  void dismissError() {
    _error = null;
    notifyListeners();
  }

  void clear() {
    if (_messages.isNotEmpty) _saveCurrentConversation();
    _messages.clear();
    _error = null;
    notifyListeners();
    _clearActiveSession();
  }

  void loadConversation(ChatConversation conv) {
    if (_messages.isNotEmpty) _saveCurrentConversation();
    _messages.clear();
    _messages.addAll(conv.messages);
    _error = null;
    notifyListeners();
    _persistActiveSession();
  }

  Future<void> deleteConversation(String id) async {
    _history.removeWhere((c) => c.id == id);
    notifyListeners();
    await _persistHistory();
  }

  void _saveCurrentConversation() {
    final userMessages = _messages.where((m) => m.role == MessageRole.user);
    if (userMessages.isEmpty) return;

    final title = userMessages.first.content.length > 60
        ? '${userMessages.first.content.substring(0, 60)}…'
        : userMessages.first.content;

    final conv = ChatConversation(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: title,
      createdAt: DateTime.now(),
      messages: List.unmodifiable(
          _messages.where((m) => !m.isStreaming).toList()),
    );

    _history.insert(0, conv);
    if (_history.length > 100) _history = _history.sublist(0, 100);
    _persistHistory();
  }

  Future<void> _loadHistory() async {
    try {
      final file = await BudStorage.chatHistoryFile;
      if (!await file.exists()) {
        await _migrateChatHistoryFromSharedPreferences();
        return;
      }
      final list = jsonDecode(await file.readAsString()) as List;
      _history = list
          .map((e) => ChatConversation.fromJson(
              Map<String, dynamic>.from(e as Map)))
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _migrateChatHistoryFromSharedPreferences() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('chat_history');
      if (raw == null) return;
      final list = jsonDecode(raw) as List;
      _history = list
          .map((e) => ChatConversation.fromJson(
              Map<String, dynamic>.from(e as Map)))
          .toList();
      await _persistHistory();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persistHistory() async {
    try {
      final file = await BudStorage.chatHistoryFile;
      await file.writeAsString(
        jsonEncode(_history.map((c) => c.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> _restoreActiveSession() async {
    try {
      final file = await BudStorage.activeSessionFile;
      if (!await file.exists()) return;
      final list = jsonDecode(await file.readAsString()) as List;
      _messages.addAll(list.map((e) =>
          ChatMessage.fromJson(Map<String, dynamic>.from(e as Map))));
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persistActiveSession() async {
    try {
      final file = await BudStorage.activeSessionFile;
      await file.writeAsString(
        jsonEncode(_messages
            .where((m) => !m.isStreaming)
            .map((m) => m.toJson())
            .toList()),
      );
    } catch (_) {}
  }

  Future<void> _clearActiveSession() async {
    try {
      final file = await BudStorage.activeSessionFile;
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
