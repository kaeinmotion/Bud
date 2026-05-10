import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/attachment.dart';
import '../models/bud_persona.dart';
import '../services/audio_classifier_service.dart';
import '../services/context_compactor.dart';
import '../services/conversation_store.dart';
import '../services/core_ml_service.dart';
import '../services/crash_recovery_manager.dart';
import '../services/document_context_manager.dart';
import '../services/intent_prefetcher.dart';
import '../services/context_budget_manager.dart';
import '../services/inference_profile_service.dart';
import '../services/inference_scheduler.dart';
import '../services/inference_telemetry_service.dart';
import '../services/llm_service.dart';
import '../services/mobile_tools_service.dart';
import '../services/output_budget_manager.dart';
import '../services/remote_llm_service.dart';
import '../services/runtime_guard.dart';
import '../services/skill_service.dart';
import '../models/inference_safety.dart';
import '../models/bud_skill.dart';
import '../state/settings_state.dart';

export '../services/conversation_store.dart' show ConversationSummary;

class _ToolRound {
  final String assistantText;
  final String toolResult;
  const _ToolRound({required this.assistantText, required this.toolResult});
}

class _PromptBuildResult {
  final String prompt;
  final int tokenCount;
  final bool compacted;

  const _PromptBuildResult({
    required this.prompt,
    required this.tokenCount,
    required this.compacted,
  });
}

class _StreamRunStats {
  final int timeToFirstTokenMs;
  final int totalMs;
  final int chunks;

  const _StreamRunStats({
    required this.timeToFirstTokenMs,
    required this.totalMs,
    required this.chunks,
  });

  _StreamRunStats merge(_StreamRunStats other) => _StreamRunStats(
        timeToFirstTokenMs: timeToFirstTokenMs > 0
            ? timeToFirstTokenMs
            : other.timeToFirstTokenMs,
        totalMs: totalMs + other.totalMs,
        chunks: chunks + other.chunks,
      );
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
  final DocumentContextManager _documentContextManager =
      const DocumentContextManager();
  final ContextBudgetManager _contextBudgetManager =
      const ContextBudgetManager();
  final OutputBudgetManager _outputBudgetManager = const OutputBudgetManager();
  final CrashRecoveryManager _crashRecovery = CrashRecoveryManager.instance;
  final RuntimeGuard _runtimeGuard = const RuntimeGuard();
  final InferenceProfileService _profileService = InferenceProfileService();
  final InferenceTelemetryService _telemetryService =
      InferenceTelemetryService();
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
  String? _currentRuntimeProfileKey;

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
  final LinkedHashMap<String, int> _tokenCountCache =
      LinkedHashMap<String, int>();
  String? _lastPromptReuseKey;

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

  List<ChatMessage> get messages =>
      _messagesView ??= List.unmodifiable(_messages);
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

  void setCurrentModelId(String? modelId, {String? runtimeProfileKey}) {
    _currentModelId = modelId;
    _currentRuntimeProfileKey = runtimeProfileKey;
  }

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

  void addClassificationResult(List<ClassificationResult> results,
      {String? source}) {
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
          final docContext = _documentContextManager.buildContext(
            fileName: attachment.fileName,
            extractedText: raw,
            query: userText,
            maxChars: _attachmentContextChars(minChars: 600, maxChars: 24000),
          );
          contextText = docContext.contextText;
          unawaited(_telemetryService.record({
            'event': 'document_context_selected',
            'filename': attachment.fileName,
            'rawChars': docContext.rawChars,
            'includedChars': docContext.includedChars,
            'totalChunks': docContext.totalChunks,
            'selectedChunks': docContext.selectedChunks,
            'truncated': docContext.truncated,
          }));
        } else {
          contextText = _documentContextManager
              .buildContext(
                fileName: attachment.fileName,
                extractedText: raw,
                query: userText,
                maxChars: _attachmentContextChars(
                  minChars: 600,
                  maxChars: 24000,
                ),
              )
              .contextText;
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
            final ocrTruncated = _truncateContext(ocr,
                contextChars:
                    _attachmentContextChars(minChars: 400, maxChars: 12000));
            contextText =
                '[Image: ${attachment.fileName}]\n$ocrTruncated\n[End of image text]';
          } else {
            contextText =
                '[Image: ${attachment.fileName} — no readable text detected. Ask the user what they want to know about it.]';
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

    const schedulerTask = 'chat_generation';
    if (!InferenceScheduler.instance.tryStart(schedulerTask)) {
      if (_messages.isNotEmpty && _messages.last.isStreaming) {
        _messages.removeLast();
        _messagesView = null;
      }
      _isGenerating = false;
      _error = 'Another AI task is still running. Try again in a moment.';
      notifyListeners();
      return;
    }

    final buffer = StringBuffer();
    final modelKey = _currentRuntimeProfileKey ??
        _currentModelId ??
        _llmService.loadedPath ??
        'unknown';
    InferenceTuning tuning = InferenceTuning.baseline;
    var promptTokens = 0;
    var promptCompacted = false;
    var requestedMaxTokens =
        activeBud?.maxResponseTokens ?? _llmService.safeMaxTokens;
    var headroomBefore = 0;
    var headroomAfter = 0;
    var fillBefore = 0.0;
    var fillAfter = 0.0;
    var memoryPressure = false;
    var thermalPressure = false;
    var recoveredAfterFailure = false;
    String? prefetchedFacts;
    var streamStats = const _StreamRunStats(
      timeToFirstTokenMs: 0,
      totalMs: 0,
      chunks: 0,
    );

    try {
      await _crashRecovery.markInferenceStarted(
        modelId: modelKey,
        backend: isUsingRemote
            ? 'remote'
            : isUsingCoreML
                ? 'coreml'
                : _llmService.actualComputeBackend,
        contextSize: _llmService.contextSize,
        batchSize: _settings.batchSize.round(),
        gpuLayers: _llmService.actualGpuLayers,
      );
      if (!isUsingRemote && !isUsingCoreML && _llmService.isLoaded) {
        tuning = await _profileService.tuningFor(modelKey);
      }

      // Pre-fetch live device data before the LLM runs — The Bud only.
      if (!isUsingRemote && activeBud?.id == 'the_bud' && userText.isNotEmpty) {
        toolStatus.value = 'Checking your device...';
        notifyListeners();
        prefetchedFacts = await IntentPrefetcher.prefetch(userText);
        toolStatus.value = null;
        notifyListeners();
      }

      // Memory pre-flight — clear KV before prompt decode when headroom/fill is unsafe.
      if (!isUsingRemote && !isUsingCoreML && _llmService.isLoaded) {
        headroomBefore = await _llmService.getAvailableMemory();
        fillBefore = await _llmService.getContextFill();
        if (_shouldClearKvBeforeRun(tuning, headroomBefore, fillBefore)) {
          await _llmService.clearKvCache();
          headroomBefore = await _llmService.getAvailableMemory();
          fillBefore = await _llmService.getContextFill();
        }
      }

      final _PromptBuildResult firstPrompt = isUsingRemote
          ? _PromptBuildResult(
              prompt: remoteText,
              tokenCount: 0,
              compacted: false,
            )
          : await _buildPromptFitting(
              prefetchedFacts: prefetchedFacts,
              tuning: tuning,
            );
      promptTokens = firstPrompt.tokenCount;
      promptCompacted = firstPrompt.compacted;
      requestedMaxTokens =
          _adaptiveMaxTokens(tuning, headroomBefore, fillBefore);
      if (!isUsingRemote &&
          !isUsingCoreML &&
          _shouldClearKvForPrompt(firstPrompt.prompt, fillBefore)) {
        await _llmService.clearKvCache();
        fillBefore = 0.0;
      }
      streamStats = await _streamIntoBuffer(
        firstPrompt.prompt,
        buffer,
        imageBase64: imageBase64,
        maxTokensOverride: requestedMaxTokens,
      );

      // Tool-calling loop — works for all buds with skills, and The Bud for write ops.
      final hasSkills = _activeSkills.isNotEmpty;
      final isTheBud = _activeBud?.id == 'the_bud';
      if (!_stopRequested && !isUsingRemote && (isTheBud || hasSkills)) {
        final toolRounds = <_ToolRound>[];
        final maxToolRounds = _llmService.contextSize <= 512 ? 1 : 5;
        for (int i = 0; i < maxToolRounds; i++) {
          final rawResponse = _stripStopTokens(buffer.toString());
          final toolCall = MobileToolsService.parse(rawResponse);
          if (toolCall == null) break;

          toolStatus.value = _toolDisplayName(toolCall.name);
          streamingContent.value = '';
          notifyListeners();

          final skillResult = hasSkills
              ? await SkillService.execute(
                  _activeSkills, toolCall.name, toolCall.params)
              : null;
          final result =
              skillResult ?? await MobileToolsService.execute(toolCall);

          toolRounds
              .add(_ToolRound(assistantText: rawResponse, toolResult: result));

          if (_stopRequested) break;

          buffer.clear();
          toolStatus.value = null;
          final toolPrompt = await _buildPromptFitting(
            toolRounds: toolRounds,
            prefetchedFacts: prefetchedFacts,
            tuning: tuning,
          );
          promptTokens = toolPrompt.tokenCount;
          promptCompacted = promptCompacted || toolPrompt.compacted;
          final toolFill = await _llmService.getContextFill();
          if (_shouldClearKvForPrompt(toolPrompt.prompt, toolFill)) {
            await _llmService.clearKvCache();
            fillBefore = 0.0;
          } else {
            fillBefore = toolFill;
          }
          streamStats = streamStats.merge(await _streamIntoBuffer(
            toolPrompt.prompt,
            buffer,
            maxTokensOverride: requestedMaxTokens,
          ));
          if (_stopRequested) break;
        }
        toolStatus.value = null;
      }
    } catch (e) {
      final failureKind = _runtimeGuard.classify(e);
      if (failureKind == RuntimeFailureKind.gpu) {
        unawaited(_crashRecovery.recordGpuFailure());
      } else if (failureKind == RuntimeFailureKind.engine ||
          failureKind == RuntimeFailureKind.memory ||
          failureKind == RuntimeFailureKind.timeout ||
          failureKind == RuntimeFailureKind.thermal) {
        unawaited(_crashRecovery.recordRuntimeFailure());
      }
      final platformCode = e is PlatformException ? e.code : null;
      thermalPressure = platformCode == 'THERMAL_PRESSURE';
      memoryPressure = platformCode == 'MEMORY_PRESSURE' || thermalPressure;

      if (_shouldRetryLocalGeneration(e, buffer)) {
        try {
          debugPrint('[chat] retrying failed generation with emergency prompt');
          recoveredAfterFailure = true;
          memoryPressure = true;
          buffer.clear();
          await _llmService.clearKvCache();
          requestedMaxTokens = math.max(16, (requestedMaxTokens * 0.5).round());
          final retryPrompt = _buildPrompt(
            prefetchedFacts: prefetchedFacts,
            forceMinimal: true,
            emergencyMinimal: true,
          );
          promptTokens = await _countTokensCached(retryPrompt);
          promptCompacted = true;
          streamStats = await _streamIntoBuffer(
            retryPrompt,
            buffer,
            maxTokensOverride: requestedMaxTokens,
          );
          _error = null;
        } catch (retryError) {
          final msg = _generationErrorMessage(retryError);
          if (!msg.contains('cancel') && !msg.contains('Cancel')) {
            _error = msg;
          }
        }
      } else {
        final msg = _generationErrorMessage(e);
        if (!msg.contains('cancel') && !msg.contains('Cancel')) {
          _error = msg;
        }
      }
    } finally {
      await _crashRecovery.markCompleted();
      InferenceScheduler.instance.finish(schedulerTask);
      _generationSub = null;
      _generationCompleter = null;
      toolStatus.value = null;
    }

    streamingContent.value = '';
    _isGenerating = false;

    // Sample tok/s at end of generation — one method-channel call instead of per-token.
    if (!isUsingRemote && _llmService.isLoaded) {
      _llmService.getTokensPerSec().then((v) {
        if (v > 0) {
          _tokensPerSec = v;
          notifyListeners();
        }
      });
    }

    final finalText = _stripStopTokens(buffer.toString());
    final displayText = finalText
        .replaceAll(RegExp(r'<tool_call>.*?</tool_call>', dotAll: true), '')
        .trim();

    if (displayText.isEmpty && _error != null) {
      _messages.removeLast();
      _messagesView = null;
    } else if (displayText.isEmpty && _error == null) {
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
      _messages[_messages.length - 1] =
          _messages.last.copyWith(content: displayText, isStreaming: false);
      _messagesView = null;
    }

    if (!isUsingRemote && !isUsingCoreML && _llmService.isLoaded) {
      headroomAfter = await _llmService.getAvailableMemory();
      fillAfter = await _llmService.getContextFill();
      if (_shouldClearKvAfterRun(
          tuning, headroomAfter, fillAfter, memoryPressure)) {
        await _llmService.clearKvCache();
        fillAfter = 0.0;
      }

      final responseTokens =
          displayText.isEmpty ? 0 : await _countTokensCached(displayText);
      final tps = await _llmService.getTokensPerSec();
      unawaited(_profileService.record(InferenceRunRecord(
        modelKey: modelKey,
        contextSize: _llmService.contextSize,
        backend: _llmService.actualComputeBackend,
        gpuLayers: _llmService.actualGpuLayers,
        promptTokens: promptTokens,
        responseTokens: responseTokens,
        requestedMaxTokens: requestedMaxTokens,
        timeToFirstTokenMs: streamStats.timeToFirstTokenMs,
        totalMs: streamStats.totalMs,
        tokensPerSec: tps,
        headroomBeforeBytes: headroomBefore,
        headroomAfterBytes: headroomAfter,
        contextFillBefore: fillBefore,
        contextFillAfter: fillAfter,
        compactedPrompt: promptCompacted,
        memoryPressure: memoryPressure,
      )));
      unawaited(_telemetryService.record({
        'event': 'generation',
        'modelKey': modelKey,
        'contextSize': _llmService.contextSize,
        'backend': _llmService.actualComputeBackend,
        'gpuLayers': _llmService.actualGpuLayers,
        'promptTokens': promptTokens,
        'responseTokens': responseTokens,
        'requestedMaxTokens': requestedMaxTokens,
        'ttftMs': streamStats.timeToFirstTokenMs,
        'totalMs': streamStats.totalMs,
        'tokensPerSec': tps,
        'headroomBeforeBytes': headroomBefore,
        'headroomAfterBytes': headroomAfter,
        'contextFillBefore': fillBefore,
        'contextFillAfter': fillAfter,
        'compactedPrompt': promptCompacted,
        'memoryPressure': memoryPressure,
        'thermalPressure': thermalPressure,
        'recoveredAfterFailure': recoveredAfterFailure,
        'error': _error,
      }));
    }

    notifyListeners();
    _autosave();
  }

  // Streams LLM output into [buffer], updating [streamingContent] each token.
  // A 45-second no-token watchdog cancels generation if the model freezes.
  Future<_StreamRunStats> _streamIntoBuffer(
    String prompt,
    StringBuffer buffer, {
    String? imageBase64,
    int? maxTokensOverride,
  }) async {
    final Stream<String> tokenStream;
    if (isUsingRemote) {
      tokenStream = _remoteLlmService.chat(prompt, remoteAddress!,
          imageBase64: imageBase64);
    } else if (isUsingCoreML) {
      tokenStream = _coreMLService!.chat(prompt);
    } else {
      tokenStream = _llmService.chat(
        prompt,
        temperature: activeBud?.temperature,
        maxTokens: maxTokensOverride ?? activeBud?.maxResponseTokens,
        topP: _settings.defaultTopP,
        topK: _settings.defaultTopK,
        repeatPenalty: _settings.defaultRepeatPenalty,
        minP: _settings.defaultMinP,
      );
    }

    _lastStreamFlush = null;
    _generationCompleter = Completer<void>();
    Timer? watchdog;
    final started = DateTime.now();
    DateTime? firstTokenAt;
    var chunks = 0;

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
        chunks++;
        firstTokenAt ??= DateTime.now();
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
        streamingContent.value = buffer.toString();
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
    final ended = DateTime.now();
    return _StreamRunStats(
      timeToFirstTokenMs: firstTokenAt == null
          ? 0
          : firstTokenAt!.difference(started).inMilliseconds,
      totalMs: ended.difference(started).inMilliseconds,
      chunks: chunks,
    );
  }

  bool _shouldRetryLocalGeneration(Object error, StringBuffer buffer) {
    if (_stopRequested || buffer.isNotEmpty) return false;
    if (isUsingRemote || isUsingCoreML || !_llmService.isLoaded) return false;
    if (error is PlatformException) {
      return error.code == 'MEMORY_PRESSURE' ||
          error.code == 'THERMAL_PRESSURE' ||
          error.code == 'GENERATION_FAILED' ||
          error.code == 'EXCEPTION';
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('stalled') ||
        msg.contains('memory') ||
        msg.contains('decode') ||
        msg.contains('generation failed');
  }

  String _generationErrorMessage(Object error) {
    if (error is PlatformException) {
      return switch (error.code) {
        'MEMORY_PRESSURE' =>
          'Generation stopped to avoid running out of memory. Try a smaller model, shorter prompt, or lower context size.',
        'THERMAL_PRESSURE' =>
          'Generation stopped because the device is too hot. Let it cool down, lower GPU layers, or use a smaller model.',
        'GENERATION_FAILED' =>
          error.message ?? 'Generation failed inside the native decoder.',
        _ => error.message ?? error.toString(),
      };
    }
    return error.toString().replaceFirst('Exception: ', '');
  }

  static String _toolDisplayName(String toolName) => switch (toolName) {
        'get_datetime' => 'Checking the time...',
        'get_battery' => 'Checking battery...',
        'get_storage_info' => 'Checking storage...',
        'get_clipboard' => 'Reading clipboard...',
        'set_clipboard' => 'Copying to clipboard...',
        'get_calendar_events' => 'Reading your calendar...',
        'create_calendar_event' => 'Adding to your calendar...',
        'get_reminders' => 'Reading your reminders...',
        'create_reminder' => 'Setting a reminder...',
        'search_contacts' => 'Searching your contacts...',
        'get_contact_details' => 'Looking up contact...',
        'web_search' => 'Searching the web...',
        'fetch_webpage' => 'Reading webpage...',
        'open_url' => 'Opening...',
        'get_weather' => 'Checking the weather...',
        _ => 'Thinking...',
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
    final nonStreaming = _messages.where((m) => !m.isStreaming).toList();
    if (nonStreaming.isEmpty) return;

    _activeConversationCreatedAt ??= DateTime.now();
    _activeConversationId ??= DateTime.now().millisecondsSinceEpoch.toString();

    final id = _activeConversationId!;
    final startSeq = _lastSavedMsgCount;
    final newMsgs = nonStreaming.sublist(startSeq);
    if (newMsgs.isEmpty && startSeq > 0) return;

    final firstUser =
        nonStreaming.where((m) => m.role == MessageRole.user).firstOrNull;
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

  int _attachmentContextChars({required int minChars, required int maxChars}) {
    final ctx = _llmService.contextSize;
    final multiplier = ctx <= 512 ? 1.5 : 3.0;
    return (ctx * multiplier).round().clamp(minChars, maxChars).toInt();
  }

  int _systemContextChars() {
    final ctx = _llmService.contextSize;
    if (ctx <= 256) return 500;
    if (ctx <= 512) return 900;
    return (ctx * 2).clamp(1400, 8000).toInt();
  }

  int _emergencySystemChars() {
    final ctx = _llmService.contextSize;
    if (ctx <= 256) return 160;
    if (ctx <= 512) return 260;
    return (ctx * 0.45).round().clamp(320, 900).toInt();
  }

  int _emergencyContextChars() {
    final ctx = _llmService.contextSize;
    if (ctx <= 256) return 220;
    if (ctx <= 512) return 420;
    return (ctx * 0.9).round().clamp(640, 1800).toInt();
  }

  int _emergencyUserChars() {
    final ctx = _llmService.contextSize;
    if (ctx <= 256) return 240;
    if (ctx <= 512) return 520;
    return (ctx * 0.9).round().clamp(700, 2200).toInt();
  }

  int _emergencyToolChars() {
    final ctx = _llmService.contextSize;
    if (ctx <= 256) return 180;
    if (ctx <= 512) return 360;
    return (ctx * 0.7).round().clamp(480, 1600).toInt();
  }

  Future<int> _countTokensCached(String text) async {
    if (text.isEmpty) return 0;
    final key = _tokenCacheKey(text);
    final cached = _tokenCountCache.remove(key);
    if (cached != null) {
      _tokenCountCache[key] = cached;
      return cached;
    }
    final count = await _llmService.countTokens(text);
    if (count > 0) {
      _tokenCountCache[key] = count;
      while (_tokenCountCache.length > 128) {
        _tokenCountCache.remove(_tokenCountCache.keys.first);
      }
    }
    return count;
  }

  String _tokenCacheKey(String text) => '${text.length}:${text.hashCode}';

  int _adaptiveMaxTokens(
    InferenceTuning tuning,
    int headroomBytes,
    double contextFill,
  ) {
    final base = _llmService.clampMaxTokens(activeBud?.maxResponseTokens);
    var scale = tuning.outputTokenScale;
    if (headroomBytes > 0 && headroomBytes < 260 * 1024 * 1024) {
      scale = math.min(scale, 0.60);
    }
    if (contextFill > 0.60) {
      scale = math.min(scale, 0.70);
    }
    final pressure = headroomBytes > 0 && headroomBytes < 260 * 1024 * 1024
        ? MemoryPressure.high
        : MemoryPressure.low;
    final budget = _outputBudgetManager.resolve(
      performanceMode: PerformanceModeName.parse(_settings.performanceMode),
      requestedTokens: (base * scale).round(),
      memoryPressure: pressure,
      absoluteHardCap: base,
    );
    return budget.maxOutputTokens;
  }

  bool _shouldClearKvBeforeRun(
    InferenceTuning tuning,
    int headroomBytes,
    double contextFill,
  ) {
    if (!_llmService.isLoaded) return false;
    if (headroomBytes > 0 && headroomBytes < tuning.clearBeforeHeadroomBytes) {
      return true;
    }
    if (contextFill > tuning.clearBeforeContextFill) return true;
    return _llmService.shouldClearKvAfterGeneration && !tuning.preferKvReuse;
  }

  bool _shouldClearKvAfterRun(
    InferenceTuning tuning,
    int headroomBytes,
    double contextFill,
    bool memoryPressure,
  ) {
    if (memoryPressure) return true;
    if (headroomBytes > 0 && headroomBytes < tuning.clearAfterHeadroomBytes) {
      return true;
    }
    if (contextFill > tuning.clearAfterContextFill) return true;
    return _llmService.shouldClearKvAfterGeneration && !tuning.preferKvReuse;
  }

  bool _shouldClearKvForPrompt(String prompt, double contextFill) {
    if (!_llmService.isLoaded || contextFill <= 0.10) {
      _lastPromptReuseKey = _promptReuseKey(prompt);
      return false;
    }
    final key = _promptReuseKey(prompt);
    final changed = _lastPromptReuseKey != null && _lastPromptReuseKey != key;
    _lastPromptReuseKey = key;
    return changed && contextFill > 0.20;
  }

  String _promptReuseKey(String prompt) {
    final prefixLen = math.min(prompt.length, 2048);
    final prefix = prompt.substring(0, prefixLen);
    return '${prefix.length}:${prefix.hashCode}';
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

  Future<_PromptBuildResult> _buildPromptFitting({
    List<_ToolRound> toolRounds = const [],
    String? prefetchedFacts,
    InferenceTuning tuning = InferenceTuning.baseline,
  }) async {
    final prompt = _buildPrompt(
      toolRounds: toolRounds,
      prefetchedFacts: prefetchedFacts,
    );
    final tokenCount = await _countTokensCached(prompt);
    final budgetDecision = _contextBudgetManager.calculate(
      ContextBudgetRequest(
        modelMaxContextTokens: _llmService.contextSize,
        appMaxContextTokens: _settings.contextSize,
        performanceMode: PerformanceModeName.parse(_settings.performanceMode),
        memoryPressure: MemoryPressure.low,
        requestedOutputTokens: _llmService.safeMaxTokens,
        systemTokens: tuning.extraPromptReserveTokens,
        toolMetadataTokens: toolRounds.isEmpty ? 0 : 64,
        safetyBufferTokens: 8,
        inputTokens: tokenCount,
      ),
    );
    final promptBudget = budgetDecision.availableInputTokens;
    if (tokenCount <= 0 || tokenCount <= promptBudget) {
      return _PromptBuildResult(
        prompt: prompt,
        tokenCount: tokenCount,
        compacted: false,
      );
    }

    final compact = _buildPrompt(
      toolRounds: toolRounds,
      prefetchedFacts: prefetchedFacts,
      forceMinimal: true,
    );
    final compactTokens = await _countTokensCached(compact);
    if (compactTokens > 0 && compactTokens <= promptBudget) {
      debugPrint(
        '[chat] prompt exceeded budget ($tokenCount/$promptBudget tokens); '
        'rebuilt compact prompt ($compactTokens tokens)',
      );
      return _PromptBuildResult(
        prompt: compact,
        tokenCount: compactTokens,
        compacted: true,
      );
    }

    final emergency = _buildPrompt(
      toolRounds: toolRounds,
      prefetchedFacts: prefetchedFacts,
      forceMinimal: true,
      emergencyMinimal: true,
    );
    final emergencyTokens = await _countTokensCached(emergency);
    final useEmergency = emergencyTokens > 0 &&
        (compactTokens <= 0 || emergencyTokens < compactTokens);
    debugPrint(
      '[chat] prompt exceeded budget ($tokenCount/$promptBudget tokens); '
      'compact=$compactTokens emergency=$emergencyTokens tokens',
    );
    return _PromptBuildResult(
      prompt: useEmergency ? emergency : compact,
      tokenCount: useEmergency ? emergencyTokens : compactTokens,
      compacted: true,
    );
  }

  String _buildPrompt({
    List<_ToolRound> toolRounds = const [],
    String? prefetchedFacts,
    bool forceMinimal = false,
    bool emergencyMinimal = false,
  }) {
    final buf = StringBuffer();
    final template = _detectChatTemplate();
    final msgs =
        _messages.where((m) => !(m.isStreaming && m.content.isEmpty)).toList();
    // Dynamic token budget: reserve enough room for the safe response cap,
    // use the rest for conversation history. Scales with the loaded context window.
    // ~3.5 chars per token is conservative for mixed English/code content.
    final maxReserve = (_llmService.contextSize * 0.55).round().clamp(64, 4096);
    final responseReserve =
        (_llmService.safeMaxTokens + 160).clamp(64, maxReserve);
    final minPromptTokens = _llmService.contextSize <= 512 ? 64 : 384;
    final availablePromptTokens = _llmService.contextSize - responseReserve;
    final tokenBudget = availablePromptTokens <= minPromptTokens
        ? minPromptTokens
        : availablePromptTokens.clamp(minPromptTokens, 24000);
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
    final keepLast = emergencyMinimal || _llmService.contextSize <= 512 ? 1 : 2;
    final minStart = msgs.length > keepLast ? msgs.length - keepLast : 0;
    final effectiveWindowStart =
        forceMinimal ? minStart : windowStart.clamp(0, minStart);
    final window = msgs.sublist(effectiveWindowStart);
    // Tiered compaction: extractive bullets always; LLM rolling summary
    // injected when dropped count crossed ContextCompactor.llmTierThreshold.
    final dropped = msgs.sublist(0, effectiveWindowStart);
    final condensed =
        forceMinimal || emergencyMinimal || _llmService.contextSize <= 512
            ? null
            : _compactDropped(dropped);
    if (!forceMinimal &&
        effectiveWindowStart > 0 &&
        _llmService.contextSize > 512) {
      _maybeUpdateRollingSummary(dropped);
    }

    final effectiveToolRounds = emergencyMinimal && toolRounds.length > 1
        ? <_ToolRound>[toolRounds.last]
        : toolRounds;

    String effectiveContent(ChatMessage msg) {
      if (!emergencyMinimal) {
        return msg.contextText != null
            ? '${msg.contextText}\n\n${msg.content}'
            : msg.content;
      }

      final parts = <String>[];
      final context = msg.contextText?.trim();
      if (context != null && context.isNotEmpty) {
        parts.add(_truncateContext(
          context,
          contextChars: _emergencyContextChars(),
        ));
      }
      if (msg.content.trim().isNotEmpty) {
        parts.add(_truncateContext(
          msg.content,
          contextChars: _emergencyUserChars(),
        ));
      }
      return parts.join('\n\n');
    }

    String toolAssistantText(_ToolRound round) => emergencyMinimal
        ? _truncateContext(round.assistantText, contextChars: 320)
        : round.assistantText;

    String toolResultText(_ToolRound round) => emergencyMinimal
        ? _truncateContext(round.toolResult,
            contextChars: _emergencyToolChars())
        : round.toolResult;

    String systemBody(String? base) {
      final parts = <String>[];
      final systemBudget =
          emergencyMinimal ? _emergencySystemChars() : _systemContextChars();
      if (base != null && base.isNotEmpty) {
        parts.add(_truncateContext(base, contextChars: systemBudget));
      }
      if (!emergencyMinimal && condensed != null) {
        parts.add('[Earlier conversation]:\n'
            '${_truncateContext(condensed, contextChars: systemBudget)}');
      }
      if (prefetchedFacts != null) {
        parts.add(emergencyMinimal
            ? _truncateContext(prefetchedFacts, contextChars: 480)
            : prefetchedFacts);
      }
      if (!emergencyMinimal) {
        _cachedSkillBlock ??=
            SkillService.buildSystemPromptBlock(_activeSkills);
        if (_cachedSkillBlock!.isNotEmpty) parts.add(_cachedSkillBlock!);
      }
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
        for (final round in effectiveToolRounds) {
          buf.write('<|start_header_id|>assistant<|end_header_id|>\n\n'
              '${toolAssistantText(round)}<|eot_id|>'
              '<|start_header_id|>user<|end_header_id|>\n\n'
              '[Tool result]: ${toolResultText(round)}<|eot_id|>');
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
          for (final round in effectiveToolRounds) {
            buf.write(' ${toolAssistantText(round)}</s>'
                '[INST] [Tool result]: ${toolResultText(round)} [/INST]');
          }
        }

      case 'gemma':
        final gemmaSystem = systemBody(_effectiveSystemPrompt());
        if (gemmaSystem.isNotEmpty) {
          buf.write('<start_of_turn>user\n$gemmaSystem<end_of_turn>\n'
              '<start_of_turn>model\nUnderstood.<end_of_turn>\n');
        }
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<start_of_turn>user\n'
                '${effectiveContent(msg)}<end_of_turn>\n');
          } else if (msg.content.isNotEmpty) {
            buf.write('<start_of_turn>model\n'
                '${msg.content}<end_of_turn>\n');
          }
        }
        for (final round in effectiveToolRounds) {
          buf.write('<start_of_turn>model\n'
              '${toolAssistantText(round)}<end_of_turn>\n'
              '<start_of_turn>user\n'
              '[Tool result]: ${toolResultText(round)}<end_of_turn>\n');
        }
        buf.write('<start_of_turn>model\n');

      default: // ChatML — Qwen, Phi-3, OpenHermes, many instruct models
        buf.write(
            '<|im_start|>system\n${systemBody(_effectiveSystemPrompt())}<|im_end|>\n');
        for (final msg in window) {
          if (msg.role == MessageRole.user) {
            buf.write('<|im_start|>user\n'
                '${effectiveContent(msg)}<|im_end|>\n');
          } else if (msg.content.isNotEmpty) {
            buf.write('<|im_start|>assistant\n'
                '${msg.content}<|im_end|>\n');
          }
        }
        for (final round in effectiveToolRounds) {
          buf.write('<|im_start|>assistant\n'
              '${toolAssistantText(round)}<|im_end|>\n'
              '<|im_start|>user\n'
              '[Tool result]: ${toolResultText(round)}<|im_end|>\n');
        }
        buf.write('<|im_start|>assistant\n');
    }

    return buf.toString();
  }

  String _detectChatTemplate() {
    if (_cachedTemplateForModelId == _currentModelId &&
        _cachedTemplate != null) {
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
      orElse: () => const ChatMessage(role: MessageRole.user, content: ''),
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
    SharedPreferences.getInstance().then((p) => p.remove('bud_active_conv_id'));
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
