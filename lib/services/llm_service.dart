import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_llama/flutter_llama.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../state/settings_state.dart';

const _iosMaxContext = 8192;

// Fraction of total RAM to reserve for OS + app overhead.
const _reserveFracLow = 0.42;
const _reserveFracMid = 0.33;
const _reserveFracHigh = 0.28;
const _reserveMin = 1024 * 1024 * 1024;
const _reserveMax = 3 * 1024 * 1024 * 1024;

// Per-tier context ceilings.
const _ctxCeilingLow = 512;
const _ctxCeilingMid = 2048;

enum _Tier { low, mid, high }

_Tier _tier(int totalRamBytes) {
  final gb = totalRamBytes / (1024 * 1024 * 1024);
  if (gb < 5) return _Tier.low;
  if (gb < 7) return _Tier.mid;
  return _Tier.high;
}

int _reserve(_Tier t, int totalRam) {
  final frac = switch (t) {
    _Tier.low => _reserveFracLow,
    _Tier.mid => _reserveFracMid,
    _Tier.high => _reserveFracHigh,
  };
  return (totalRam * frac).round().clamp(_reserveMin, _reserveMax);
}

int _ctxCeiling(_Tier t) => switch (t) {
      _Tier.low => _ctxCeilingLow,
      _Tier.mid => _ctxCeilingMid,
      _Tier.high => _iosMaxContext,
    };

class InferenceBenchmark {
  final bool healthy;
  final int tokens;
  final int timeToFirstTokenMs;
  final int totalMs;
  final double tokensPerSec;
  final int headroomBeforeBytes;
  final int headroomAfterBytes;
  final double contextFillAfter;
  final String? error;

  const InferenceBenchmark({
    required this.healthy,
    required this.tokens,
    required this.timeToFirstTokenMs,
    required this.totalMs,
    required this.tokensPerSec,
    required this.headroomBeforeBytes,
    required this.headroomAfterBytes,
    required this.contextFillAfter,
    this.error,
  });

  Map<String, Object?> toJson() => {
        'healthy': healthy,
        'tokens': tokens,
        'timeToFirstTokenMs': timeToFirstTokenMs,
        'totalMs': totalMs,
        'tokensPerSec': tokensPerSec,
        'headroomBeforeBytes': headroomBeforeBytes,
        'headroomAfterBytes': headroomAfterBytes,
        'contextFillAfter': contextFillAfter,
        'error': error,
      };
}

class LlmService {
  final _llama = FlutterLlama.instance;
  bool _loaded = false;
  String? _loadedPath;
  int _maxTokens = 512;
  int _contextSize = 2048;
  bool _clearKvAfterGeneration = false;

  // Exposed after a successful load — reflects what was ACTUALLY used,
  // not what settings requested. Models_state uses these to write back
  // to SettingsState so the settings screen always shows real values.
  int _actualGpuLayers = 0;
  String _actualComputeBackend = 'cpu';
  int _actualContextSize = 512;
  String _actualKeyCacheType = 'F16';

  bool get isLoaded => _loaded;
  String? get loadedPath => _loadedPath;
  int get contextSize => _contextSize;
  int get safeMaxTokens => _maxTokens;
  bool get shouldClearKvAfterGeneration => _clearKvAfterGeneration;
  int get actualGpuLayers => _actualGpuLayers;
  String get actualComputeBackend => _actualComputeBackend;
  int get actualContextSize => _actualContextSize;
  String get actualKeyCacheType => _actualKeyCacheType;

  Future<bool> loadModel(String modelPath, SettingsState settings) async {
    if (_loaded) {
      await _llama.unloadModel();
      _loaded = false;
      _loadedPath = null;
    }

    int nGpuLayers = switch (settings.computeBackend) {
      'cpu' => 0,
      'metal' => Platform.isIOS ? settings.gpuLayers.toInt() : 0,
      'auto' => Platform.isIOS ? settings.gpuLayers.toInt() : 0,
      _ => 0,
    };

    int contextSize = Platform.isIOS
        ? settings.contextSize.clamp(128, _iosMaxContext)
        : settings.contextSize;

    String keyCacheType = settings.keyCacheType;
    String valueCacheType = settings.valueCacheType;
    bool useMlock = settings.useMemoryLock;
    int maxBatch = contextSize;

    // Thread auto-tune: if cpuThreads is left at the default 4 we replace
    // it with cores−2 clamped to [2, 6]. Leaves cores for the UI thread and
    // OS while still saturating the inference backend on M-series chips.
    int nThreads = settings.cpuThreads.toInt();

    if (Platform.isIOS) {
      try {
        final caps = await _llama.getDeviceCapabilities();
        final totalRam = caps.totalRamBytes;
        if (settings.cpuThreads.toInt() == 4 && caps.cpuCount > 0) {
          nThreads = (caps.cpuCount - 2).clamp(2, 6);
        }

        if (totalRam > 0) {
          final tier = _tier(totalRam);
          final reserve = _reserve(tier, totalRam);
          maxBatch = switch (tier) {
            _Tier.low => 128,
            _Tier.mid => 256,
            _Tier.high => contextSize,
          };
          final modelBytes = File(modelPath).lengthSync();
          final available = totalRam - reserve;

          // Tier-based context ceiling — always respected regardless of config.
          contextSize = contextSize.clamp(128, _ctxCeiling(tier));

          // Upgrade KV quantization for tight tiers (only when user left F16).
          if (keyCacheType == 'F16') {
            keyCacheType = valueCacheType = switch (tier) {
              _Tier.low => 'Q4_0',
              _Tier.mid => 'Q8_0',
              _Tier.high => 'F16',
            };
          }

          // Low tier: never pin model pages — lets OS reclaim under pressure.
          if (tier == _Tier.low) useMlock = false;

          if (modelBytes > available) {
            // Model alone won't fit — force CPU + minimal context.
            nGpuLayers = 0;
            contextSize = 128;
            keyCacheType = valueCacheType = 'Q4_0';
          } else {
            final remaining = available - modelBytes;

            // Refine context using cached KV bytes/token (set after first load).
            // Falls back to model-size-aware estimate, not a fixed 512KB.
            final prefs = await SharedPreferences.getInstance();
            final kvBytesPerToken = prefs.getInt('kv_bytes_per_token') ??
                _estimateKvBytesPerToken(modelBytes);
            final maxSafeCtx = (remaining / kvBytesPerToken)
                .floor()
                .clamp(128, _ctxCeiling(tier));
            contextSize = contextSize.clamp(128, maxSafeCtx);

            // On low tier, keep at most half the requested GPU layers.
            // This preserves the fallback progression — a config with 50 GPU
            // layers becomes 25, and a config with 0 (CPU fallback) stays 0.
            if (tier == _Tier.low && nGpuLayers > 0) {
              nGpuLayers = (nGpuLayers / 2).round().clamp(1, nGpuLayers);
            }
          }
        }
      } catch (_) {
        // Capability check failed — apply a conservative static cap.
        final modelBytes = File(modelPath).lengthSync();
        if (modelBytes > 1.5 * 1024 * 1024 * 1024) {
          contextSize = contextSize.clamp(128, 512);
          nGpuLayers = (nGpuLayers / 2).round();
        }
      }
    }

    final useGpu = Platform.isIOS &&
        (settings.computeBackend == 'metal' ||
            settings.computeBackend == 'auto') &&
        nGpuLayers > 0;
    // Flash attention halves KV memory — always on when GPU is active.
    final flashAttn = Platform.isIOS
        ? useGpu
        : (settings.flashAttention == 'on' ||
            (settings.flashAttention == 'auto' && Platform.isIOS));

    final config = LlamaConfig(
      modelPath: modelPath,
      nThreads: nThreads,
      nGpuLayers: nGpuLayers,
      contextSize: contextSize,
      batchSize: settings.batchSize.toInt().clamp(1, maxBatch),
      physicalBatchSize: settings.physicalBatchSize.toInt().clamp(1, maxBatch),
      useGpu: useGpu,
      verbose: false,
      flashAttention: flashAttn,
      keyCacheType: _cacheTypeToInt(keyCacheType),
      valueCacheType: _cacheTypeToInt(valueCacheType),
      useMemoryLock: useMlock,
      useMemoryMapping: settings.memoryMapping,
    );

    // Single attempt — models_state drives the retry loop with progressively
    // conservative fallback configs from ModelConfigService.fallbacks().
    final success = await _llama.loadModel(config);

    if (success) {
      _loaded = true;
      _loadedPath = modelPath;
      _contextSize = contextSize;
      _actualGpuLayers = nGpuLayers;
      _actualComputeBackend = useGpu ? 'metal' : 'cpu';
      _actualContextSize = contextSize;
      _actualKeyCacheType = keyCacheType;
      await _postLoadCache(keyCacheType, valueCacheType);
      // Cap response tokens against the context that was actually allocated;
      // native context fallback may shrink this below the requested value.
      _maxTokens = _safeResponseTokens(
          _actualContextSize, settings.imageMaxTokens.round());
      _clearKvAfterGeneration =
          _actualContextSize <= 512 || _tieredKvClearRequired();
      debugPrint(
        '[llm] loaded path=${modelPath.split('/').last} '
        'ctx=$_contextSize threads=$nThreads gpu_layers=$nGpuLayers '
        'backend=$_actualComputeBackend flash_attn=$flashAttn '
        'kv=$keyCacheType/$valueCacheType max_tokens=$_maxTokens',
      );
    }
    return success;
  }

  static int _safeResponseTokens(int contextSize, int requested) {
    final safeCap = switch (contextSize) {
      <= 128 => 32,
      <= 256 => 64,
      <= 512 => 128,
      <= 1024 => 256,
      <= 2048 => 512,
      _ => (contextSize * 0.30).round().clamp(512, 1024),
    };
    return requested.clamp(16, safeCap).toInt();
  }

  bool _tieredKvClearRequired() {
    if (!Platform.isIOS && !Platform.isAndroid) return false;
    return _actualComputeBackend == 'cpu' || _actualGpuLayers == 0;
  }

  int clampMaxTokens(int? requested) {
    if (requested == null || requested <= 0) return _maxTokens;
    return requested.clamp(16, _maxTokens).toInt();
  }

  /// Verifies the loaded model can actually generate. Runs a 3-token completion
  /// against a trivial prompt; if it never yields a token we treat the load as
  /// unhealthy and the caller can prompt re-download. Cheap (< 1s on Metal).
  Future<bool> healthCheck() async {
    if (!_loaded) return false;
    try {
      final stream = _llama.generateStream(const GenerationParams(
        prompt: 'Hi',
        maxTokens: 3,
        temperature: 0.7,
        topP: 0.95,
        topK: 40,
        repeatPenalty: 1.0,
      ));
      var got = false;
      await for (final tok in stream) {
        if (tok.isNotEmpty) {
          got = true;
          break;
        }
      }
      try {
        await _llama.stopGeneration();
      } catch (_) {}
      return got;
    } catch (e) {
      debugPrint('[llm] healthCheck failed: $e');
      return false;
    }
  }

  Future<InferenceBenchmark> benchmarkLoadedModel({
    String prompt = 'Hi',
    int maxTokens = 8,
  }) async {
    if (!_loaded) {
      return const InferenceBenchmark(
        healthy: false,
        tokens: 0,
        timeToFirstTokenMs: 0,
        totalMs: 0,
        tokensPerSec: 0,
        headroomBeforeBytes: 0,
        headroomAfterBytes: 0,
        contextFillAfter: 0,
        error: 'Model is not loaded.',
      );
    }

    final before = await getAvailableMemory();
    final started = DateTime.now();
    DateTime? firstTokenAt;
    var tokens = 0;
    String? error;

    try {
      final stream = _llama.generateStream(GenerationParams(
        prompt: prompt,
        maxTokens: maxTokens.clamp(1, _maxTokens).toInt(),
        temperature: 0.2,
        topP: 0.9,
        topK: 20,
        repeatPenalty: 1.0,
        minP: 0.05,
      ));
      await for (final token in stream.timeout(const Duration(seconds: 20))) {
        if (token.isEmpty) continue;
        firstTokenAt ??= DateTime.now();
        tokens++;
        if (tokens >= maxTokens) break;
      }
    } catch (e) {
      error = e.toString();
    } finally {
      try {
        await _llama.stopGeneration();
      } catch (_) {}
    }

    final ended = DateTime.now();
    final after = await getAvailableMemory();
    final fill = await getContextFill();
    final tps = await getTokensPerSec();
    return InferenceBenchmark(
      healthy: tokens > 0 && error == null,
      tokens: tokens,
      timeToFirstTokenMs: firstTokenAt == null
          ? 0
          : firstTokenAt.difference(started).inMilliseconds,
      totalMs: ended.difference(started).inMilliseconds,
      tokensPerSec: tps,
      headroomBeforeBytes: before,
      headroomAfterBytes: after,
      contextFillAfter: fill,
      error: error,
    );
  }

  // Estimates KV cache bytes per context token from model file size.
  // Used as fallback when no cached measurement exists.
  static int _estimateKvBytesPerToken(int modelBytes) {
    final gb = modelBytes / (1024.0 * 1024 * 1024);
    if (gb < 1.0) return 25 * 1024;
    if (gb < 2.0) return 58 * 1024;
    if (gb < 5.0) return 130 * 1024;
    if (gb < 10.0) return 200 * 1024;
    return 380 * 1024;
  }

  Future<void> _postLoadCache(
      String keyCacheType, String valueCacheType) async {
    try {
      final info = await _llama.getModelInfo();
      final cs = info?['contextSize'] as int?;
      if (cs != null && cs > 0) {
        _contextSize = cs;
        _actualContextSize = cs;
      }
    } catch (_) {}
    try {
      final kv = await _llama.getKvBytesPerToken(
          _cacheTypeToInt(keyCacheType), _cacheTypeToInt(valueCacheType));
      if (kv > 0) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('kv_bytes_per_token', kv);
      }
    } catch (_) {}
  }

  Future<void> stopGeneration() async {
    try {
      await _llama.stopGeneration();
    } catch (_) {}
  }

  Future<double> getTokensPerSec() async {
    try {
      return await _llama.getTokensPerSec();
    } catch (_) {
      return 0.0;
    }
  }

  Future<int> countTokens(String prompt) async {
    try {
      return await _llama.countTokens(prompt);
    } catch (_) {
      return 0;
    }
  }

  Future<double> getContextFill() async {
    try {
      return await _llama.getContextFill();
    } catch (_) {
      return 0.0;
    }
  }

  /// Bytes of headroom before the OS Jetsam kill threshold (conservative estimate).
  Future<int> getAvailableMemory() async {
    try {
      return await _llama.getAvailableMemory();
    } catch (_) {
      return 0;
    }
  }

  /// Clears the KV cache to reclaim ~50% of model RAM. Next inference re-encodes prompt.
  Future<void> clearKvCache() async {
    try {
      await _llama.clearKvCache();
    } catch (_) {}
  }

  Stream<String> chat(
    String prompt, {
    double? temperature,
    int? maxTokens,
    double topP = 0.95,
    int topK = 40,
    double repeatPenalty = 1.1,
    double minP = 0.05,
  }) {
    if (!_loaded) throw StateError('No model loaded');
    return _llama.generateStream(GenerationParams(
      prompt: prompt,
      temperature: temperature ?? 0.8,
      topP: topP,
      topK: topK,
      maxTokens: clampMaxTokens(maxTokens),
      repeatPenalty: repeatPenalty,
      minP: minP,
    ));
  }

  static int _cacheTypeToInt(String type) => switch (type) {
        'F32' => 0,
        'F16' => 1,
        'Q4_0' => 2,
        'Q4_1' => 3,
        'Q5_0' => 6,
        'Q5_1' => 7,
        'Q8_0' => 8,
        'IQ4_NL' => 28,
        _ => 1,
      };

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
      await for (final _ in stream) {}
    } catch (_) {}
  }

  Future<void> unloadModel() async {
    await _llama.unloadModel();
    _loaded = false;
    _loadedPath = null;
  }
}
