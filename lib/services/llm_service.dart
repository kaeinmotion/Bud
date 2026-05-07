import 'dart:io';
import 'package:flutter_llama/flutter_llama.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../state/settings_state.dart';

const _iosMaxContext = 8192;
// Minimum OS + app overhead to reserve (bytes). Metal GPU alloc spikes higher
// during load, so we use a conservative 2 GB reserve.
const _iosMemReserve = 2 * 1024 * 1024 * 1024;

class LlmService {
  final _llama = FlutterLlama.instance;
  bool _loaded = false;
  String? _loadedPath;
  int _maxTokens = 512;
  int _contextSize = 2048;

  bool get isLoaded => _loaded;
  String? get loadedPath => _loadedPath;
  int get contextSize => _contextSize;

  Future<bool> loadModel(String modelPath, SettingsState settings) async {
    if (_loaded) {
      await _llama.unloadModel();
      _loaded = false;
      _loadedPath = null;
    }

    int nGpuLayers = switch (settings.computeBackend) {
      'cpu' => 0,
      'metal' => settings.gpuLayers.toInt(),
      _ => 0,
    };

    int contextSize = Platform.isIOS
        ? settings.contextSize.clamp(128, _iosMaxContext)
        : settings.contextSize;

    // Auto-select KV cache type under memory pressure (iOS only, only when user
    // left the default F16). Q8_0 = 2x saving, Q4_0 = 4x saving vs F16.
    String keyCacheType = settings.keyCacheType;
    String valueCacheType = settings.valueCacheType;

    // On iOS, scale down context and GPU layers to prevent jetsam kill.
    // Metal copies all GPU layers to unified memory, so large models can push
    // total usage past the jetsam threshold.
    if (Platform.isIOS && nGpuLayers > 0) {
      try {
        final caps = await _llama.getDeviceCapabilities();
        final totalRam = caps.totalRamBytes;
        if (totalRam > 0) {
          final modelBytes = File(modelPath).lengthSync();
          final availableForModel = totalRam - _iosMemReserve;

          if (modelBytes > availableForModel) {
            // Model alone exceeds safe memory — fall back to CPU to avoid crash.
            nGpuLayers = 0;
          } else {
            final remaining = availableForModel - modelBytes;

            // Auto-quantize KV cache when memory is tight (user-default F16 only).
            if (keyCacheType == 'F16') {
              if (remaining < 512 * 1024 * 1024) {
                keyCacheType = 'Q4_0'; valueCacheType = 'Q4_0';
              } else if (remaining < 1024 * 1024 * 1024) {
                keyCacheType = 'Q8_0'; valueCacheType = 'Q8_0';
              }
            }

            // Use cached per-token KV bytes from the previous successful load of
            // this model (precise formula from llama_get_kv_bytes_per_token).
            // Falls back to 512 KB on first run — conservative but safe.
            final prefs = await SharedPreferences.getInstance();
            final kvBytesPerToken = prefs.getInt('kv_bytes_per_token') ?? 512 * 1024;
            final maxSafeCtx =
                (remaining / kvBytesPerToken).floor().clamp(128, _iosMaxContext);
            contextSize = contextSize.clamp(128, maxSafeCtx);
          }
        }
      } catch (_) {
        // If capability check fails, cap context conservatively.
        final modelBytes = File(modelPath).lengthSync();
        if (modelBytes > 1.5 * 1024 * 1024 * 1024) {
          contextSize = contextSize.clamp(128, 512);
        }
      }
    }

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
      flashAttention: useGpu &&
          (settings.flashAttention == 'on' ||
              (settings.flashAttention == 'auto' && Platform.isIOS)),
      keyCacheType: _cacheTypeToInt(keyCacheType),
      valueCacheType: _cacheTypeToInt(valueCacheType),
      useMemoryLock: settings.useMemoryLock,
      useMemoryMapping: settings.memoryMapping,
    );

    final success = await _llama.loadModel(config);
    if (success) {
      _loaded = true;
      _loadedPath = modelPath;
      _maxTokens = settings.imageMaxTokens.round();
      // Read the actual allocated context size from the bridge.
      try {
        final info = await _llama.getModelInfo();
        final cs = info?['contextSize'] as int?;
        if (cs != null && cs > 0) _contextSize = cs;
      } catch (_) {}
      // Cache precise KV bytes/token for use in next load's context sizing.
      try {
        final kv = await _llama.getKvBytesPerToken(
            _cacheTypeToInt(keyCacheType), _cacheTypeToInt(valueCacheType));
        if (kv > 0) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setInt('kv_bytes_per_token', kv);
        }
      } catch (_) {}
    }
    return success;
  }

  Future<void> stopGeneration() async {
    try {
      await _llama.stopGeneration();
    } catch (_) {}
  }

  /// Smoothed tokens/sec for the active or most-recent generation.
  Future<double> getTokensPerSec() async {
    try {
      return await _llama.getTokensPerSec();
    } catch (_) {
      return 0.0;
    }
  }

  Stream<String> chat(
    String prompt, {
    double? temperature,
    int? maxTokens,
    double topP = 0.95,
    int topK = 40,
    double repeatPenalty = 1.1,
    double minP = 0.05, // accepted but not forwarded until bridge supports it
  }) {
    if (!_loaded) throw StateError('No model loaded');

    final params = GenerationParams(
      prompt: prompt,
      temperature: temperature ?? 0.8,
      topP: topP,
      topK: topK,
      maxTokens: maxTokens ?? _maxTokens,
      repeatPenalty: repeatPenalty,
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
