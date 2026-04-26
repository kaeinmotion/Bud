import 'dart:io';
import 'package:flutter_llama/flutter_llama.dart';
import '../state/settings_state.dart';

const _iosMaxContext = 8192;

class LlmService {
  final _llama = FlutterLlama.instance;
  bool _loaded = false;
  String? _loadedPath;
  int _maxTokens = 512;

  bool get isLoaded => _loaded;
  String? get loadedPath => _loadedPath;

  Future<bool> loadModel(String modelPath, SettingsState settings) async {
    if (_loaded) {
      await _llama.unloadModel();
      _loaded = false;
      _loadedPath = null;
    }

    final nGpuLayers = switch (settings.computeBackend) {
      'cpu' => 0,
      'metal' => settings.gpuLayers.toInt(),
      _ => 0, // auto → CPU-only on iOS; Metal must be explicitly selected
    };

    final contextSize = Platform.isIOS
        ? settings.contextSize.clamp(128, _iosMaxContext)
        : settings.contextSize;

    final useGpu = settings.computeBackend == 'metal' && nGpuLayers > 0;

    final config = LlamaConfig(
      modelPath: modelPath,
      nThreads: settings.cpuThreads.toInt(),
      nGpuLayers: nGpuLayers,
      contextSize: contextSize,
      batchSize: settings.batchSize.toInt().clamp(1, contextSize),
      physicalBatchSize: settings.physicalBatchSize.toInt().clamp(1, contextSize),
      useGpu: useGpu,
      verbose: false,
      flashAttention: settings.flashAttention == 'on' ||
          (settings.flashAttention == 'auto' && Platform.isIOS),
      keyCacheType: _cacheTypeToInt(settings.keyCacheType),
      valueCacheType: _cacheTypeToInt(settings.valueCacheType),
      useMemoryLock: settings.useMemoryLock,
      useMemoryMapping: settings.memoryMapping,
    );

    final success = await _llama.loadModel(config);
    if (success) {
      _loaded = true;
      _loadedPath = modelPath;
      _maxTokens = settings.imageMaxTokens.round();
    }
    return success;
  }

  Future<void> stopGeneration() async {
    try {
      await _llama.stopGeneration();
    } catch (_) {}
  }

  Stream<String> chat(String prompt) {
    if (!_loaded) throw StateError('No model loaded');

    final params = GenerationParams(
      prompt: prompt,
      temperature: 0.8,
      topP: 0.95,
      topK: 40,
      maxTokens: _maxTokens,
      repeatPenalty: 1.1,
    );

    return _llama.generateStream(params);
  }

  static int _cacheTypeToInt(String type) {
    switch (type) {
      case 'F32':    return 0;
      case 'F16':    return 1;
      case 'Q4_0':   return 2;
      case 'Q4_1':   return 3;
      case 'Q5_0':   return 6;
      case 'Q5_1':   return 7;
      case 'Q8_0':   return 8;
      case 'IQ4_NL': return 28;
      default:       return 1;
    }
  }

  // Runs one silent token to pre-warm the Metal pipeline and KV cache allocations.
  // Call after loadModel() so the first real user message pays no cold-start penalty.
  // Drains the stream naturally (no break) so EventChannel lifecycle stays clean.
  Future<void> warmUp() async {
    if (!_loaded) return;
    try {
      final stream = _llama.generateStream(const GenerationParams(
        prompt: ' ',
        maxTokens: 1,
        temperature: 1.0,
        topP: 0.95,
        topK: 40,
        repeatPenalty: 1.0,
      ));
      // ignore: unused_local_variable
      await for (final _ in stream) {}
    } catch (_) {}
  }

  Future<void> unloadModel() async {
    await _llama.unloadModel();
    _loaded = false;
    _loadedPath = null;
  }
}
