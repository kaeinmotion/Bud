import 'dart:async';
import 'package:flutter/widgets.dart';
import 'llm_service.dart';
import '../state/chat_state.dart';
import '../state/models_state.dart';
import '../state/settings_state.dart';

class LifecycleObserver with WidgetsBindingObserver {
  final LlmService _llmService;
  final ModelsState _modelsState;
  final SettingsState _settings;
  ChatState? chatState;

  LifecycleObserver(this._llmService, this._modelsState, this._settings) {
    WidgetsBinding.instance.addObserver(this);
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didHaveMemoryPressure() {
    if (_llmService.isLoaded) {
      _llmService.unloadModel();
      chatState?.notifyError('Low memory: model unloaded. Reload in Models.');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // Flush pending chat messages and settings on background/close.
      unawaited(chatState?.flushPending().catchError((_) {}));
      unawaited(_settings.save().catchError((_) {}));

      if (_settings.autoOffload && _llmService.isLoaded) {
        _llmService.unloadModel();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_settings.autoOffload && !_llmService.isLoaded) {
        _modelsState.reloadLastModel();
      }
    }
  }
}
