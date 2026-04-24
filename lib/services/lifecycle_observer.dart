import 'package:flutter/widgets.dart';
import 'llm_service.dart';
import '../state/settings_state.dart';

class LifecycleObserver with WidgetsBindingObserver {
  final LlmService _llmService;
  final SettingsState _settings;

  LifecycleObserver(this._llmService, this._settings) {
    WidgetsBinding.instance.addObserver(this);
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didHaveMemoryPressure() {
    if (_llmService.isLoaded) {
      _llmService.unloadModel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_settings.autoOffload) return;
    if (state == AppLifecycleState.paused && _llmService.isLoaded) {
      _llmService.unloadModel();
    }
  }
}
