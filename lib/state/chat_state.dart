import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  // Set by ChatScreen from SettingsState when a remote address is configured.
  String? remoteAddress;

  ChatState(this._llmService) {
    _loadHistory();
  }

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<ChatConversation> get history => List.unmodifiable(_history);
  bool get isGenerating => _isGenerating;
  String? get error => _error;

  bool get isUsingRemote =>
      !_llmService.isLoaded && remoteAddress != null && remoteAddress!.isNotEmpty;

  Future<void> sendMessage(String text) async {
    final prompt = text.trim();
    if (prompt.isEmpty || _isGenerating) return;

    _messages.add(ChatMessage(role: MessageRole.user, content: prompt));
    _messages.add(const ChatMessage(
        role: MessageRole.assistant, content: '', isStreaming: true));
    _isGenerating = true;
    _error = null;
    notifyListeners();

    final buffer = StringBuffer();

    try {
      final tokenStream = isUsingRemote
          ? _remoteLlmService.chat(prompt, remoteAddress!)
          : _llmService.chat(prompt);

      await for (final token in tokenStream) {
        buffer.write(token);
        _messages[_messages.length - 1] =
            _messages.last.copyWith(content: buffer.toString());
        notifyListeners();
      }
    } catch (e) {
      _error = e.toString().replaceFirst('Exception: ', '');
    }

    _messages[_messages.length - 1] =
        _messages.last.copyWith(isStreaming: false);
    _isGenerating = false;
    notifyListeners();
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
  }

  void loadConversation(ChatConversation conv) {
    if (_messages.isNotEmpty) _saveCurrentConversation();
    _messages.clear();
    _messages.addAll(conv.messages);
    _error = null;
    notifyListeners();
  }

  void deleteConversation(String id) {
    _history.removeWhere((c) => c.id == id);
    _persistHistory();
    notifyListeners();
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
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('chat_history');
      if (raw == null) return;
      final list = jsonDecode(raw) as List;
      _history = list
          .map((e) => ChatConversation.fromJson(
              Map<String, dynamic>.from(e as Map)))
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persistHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('chat_history',
          jsonEncode(_history.map((c) => c.toJson()).toList()));
    } catch (_) {}
  }
}
