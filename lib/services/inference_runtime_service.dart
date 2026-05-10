import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_llama/flutter_llama.dart';

import '../models/local_model.dart';
import '../models/model_config.dart';

class RuntimeHealth {
  final int totalRamBytes;
  final int availableMemoryBytes;
  final int cpuCount;
  final int thermalState;
  final bool lowPowerMode;
  final bool lowMemory;
  final bool androidGpuSupported;
  final String platform;

  const RuntimeHealth({
    required this.totalRamBytes,
    required this.availableMemoryBytes,
    required this.cpuCount,
    required this.thermalState,
    required this.lowPowerMode,
    required this.lowMemory,
    required this.androidGpuSupported,
    required this.platform,
  });

  bool get isThermallyLimited => thermalState >= 2;
  bool get isThermalCritical => thermalState >= 3;

  bool get isResourceConstrained {
    if (lowMemory || lowPowerMode || isThermallyLimited) return true;
    if (availableMemoryBytes > 0 && availableMemoryBytes < 320 * 1024 * 1024) {
      return true;
    }
    return false;
  }

  Map<String, Object?> toJson() => {
        'totalRamBytes': totalRamBytes,
        'availableMemoryBytes': availableMemoryBytes,
        'cpuCount': cpuCount,
        'thermalState': thermalState,
        'lowPowerMode': lowPowerMode,
        'lowMemory': lowMemory,
        'androidGpuSupported': androidGpuSupported,
        'platform': platform,
      };
}

class LoadAdmissionResult {
  final bool accepted;
  final String? reason;
  final RuntimeHealth health;
  final List<ModelConfig> candidates;
  final List<String> notes;

  const LoadAdmissionResult({
    required this.accepted,
    required this.reason,
    required this.health,
    required this.candidates,
    required this.notes,
  });
}

class InferenceRuntimeService {
  Future<RuntimeHealth> health() async {
    final caps = await FlutterLlama.instance.getDeviceCapabilities();
    Map<String, dynamic> runtime = const <String, dynamic>{};
    try {
      runtime = await FlutterLlama.instance.getRuntimeHealth();
    } catch (_) {}

    return RuntimeHealth(
      totalRamBytes: (runtime['totalRamBytes'] as int?) ?? caps.totalRamBytes,
      availableMemoryBytes: (runtime['availableMemoryBytes'] as int?) ?? 0,
      cpuCount: (runtime['cpuCount'] as int?) ?? caps.cpuCount,
      thermalState: (runtime['thermalState'] as int?) ?? 0,
      lowPowerMode: (runtime['lowPowerMode'] as bool?) ?? false,
      lowMemory: (runtime['lowMemory'] as bool?) ?? false,
      androidGpuSupported: (runtime['androidGpuSupported'] as bool?) ?? false,
      platform: (runtime['platform'] as String?) ??
          (Platform.isIOS
              ? 'ios'
              : Platform.isAndroid
                  ? 'android'
                  : 'desktop'),
    );
  }

  Future<LoadAdmissionResult> admitModel({
    required LocalModel model,
    required ModelConfig base,
    required List<ModelConfig> fallbacks,
  }) async {
    final h = await health();
    final notes = <String>[];

    if (h.totalRamBytes > 0 && model.size > h.totalRamBytes * 0.82) {
      return LoadAdmissionResult(
        accepted: false,
        reason:
            'Model is too large for this device RAM tier before inference memory is allocated.',
        health: h,
        candidates: const [],
        notes: notes,
      );
    }

    final raw = <ModelConfig>[base, ...fallbacks, _lastChanceCpu(base)];
    final candidates = <ModelConfig>[];
    final seen = <String>{};

    for (final candidate in raw) {
      final adapted = _adapt(candidate, h, model.size);
      final key = _configKey(adapted);
      if (!seen.add(key)) continue;
      if (_fits(adapted, h, model.size)) {
        candidates.add(adapted);
      } else {
        notes.add(
          'Rejected ${adapted.computeBackend}/ctx=${adapted.contextSize}/gpu=${adapted.gpuLayers}: estimated memory too high.',
        );
      }
    }

    if (candidates.isEmpty) {
      final emergency = _lastChanceCpu(base);
      candidates.add(emergency);
      notes.add('Only emergency CPU profile admitted.');
    }

    if (h.isResourceConstrained) {
      notes.add(
          'Runtime health is constrained; admitted configs were downgraded.');
    }
    if (Platform.isAndroid && !h.androidGpuSupported) {
      notes.add(
          'Android native build is CPU-only; GPU/Vulkan configs disabled.');
    }

    return LoadAdmissionResult(
      accepted: true,
      reason: null,
      health: h,
      candidates: candidates,
      notes: notes,
    );
  }

  String profileKeyFor({
    required LocalModel model,
    required ModelConfig config,
    required String backend,
    required int actualContext,
    required int actualGpuLayers,
    DateTime? modified,
  }) {
    final mod = modified?.millisecondsSinceEpoch ?? 0;
    return [
      Platform.operatingSystem,
      model.modelId,
      model.filename,
      model.size,
      mod,
      backend,
      actualContext,
      actualGpuLayers,
      config.keyCacheType,
      config.valueCacheType,
    ].join('|');
  }

  static ModelConfig _lastChanceCpu(ModelConfig base) => base.copyWith(
        computeBackend: 'cpu',
        gpuLayers: 0,
        contextSize: 128,
        batchSize: 32,
        physicalBatchSize: 16,
        keyCacheType: 'Q4_0',
        valueCacheType: 'Q4_0',
        flashAttention: 'off',
        useMemoryLock: false,
        memoryMapping: true,
        configuredAt: DateTime.now(),
      );

  ModelConfig _adapt(ModelConfig source, RuntimeHealth h, int modelBytes) {
    var computeBackend = source.computeBackend;
    var gpuLayers = source.gpuLayers;
    var contextSize = source.contextSize;
    var batchSize = source.batchSize;
    var physicalBatchSize = source.physicalBatchSize;
    var keyType = source.keyCacheType;
    var valueType = source.valueCacheType;
    var flashAttention = source.flashAttention;
    var cpuThreads = source.cpuThreads;

    if (Platform.isAndroid && !h.androidGpuSupported) {
      computeBackend = 'cpu';
      gpuLayers = 0;
      flashAttention = 'off';
    }

    if (Platform.isIOS && computeBackend == 'auto') {
      computeBackend = gpuLayers > 0 ? 'metal' : 'cpu';
    }

    if (h.lowPowerMode || h.isThermallyLimited) {
      cpuThreads = math.max(1, math.min(cpuThreads, 3));
      batchSize = math.min(batchSize, 128);
      physicalBatchSize = math.min(physicalBatchSize, 64);
      if (h.isThermalCritical) {
        gpuLayers = 0;
        computeBackend = 'cpu';
      } else {
        gpuLayers = (gpuLayers * 0.5).round();
      }
    }

    final totalRam = h.totalRamBytes;
    if (totalRam > 0) {
      final gb = totalRam / (1024 * 1024 * 1024);
      final ceiling = gb < 4
          ? 512
          : gb < 6
              ? 1024
              : gb < 8
                  ? 2048
                  : 4096;
      contextSize = math.min(contextSize, ceiling);
    }

    final budget = _memoryBudget(h);
    final kvPerToken = _kvBytesPerToken(modelBytes, keyType);
    while (contextSize > 128 &&
        _estimatedBytes(
              config: source.copyWith(
                computeBackend: computeBackend,
                gpuLayers: gpuLayers,
                contextSize: contextSize,
                batchSize: batchSize,
                physicalBatchSize: physicalBatchSize,
                keyCacheType: keyType,
                valueCacheType: valueType,
              ),
              modelBytes: modelBytes,
              kvBytesPerToken: kvPerToken,
            ) >
            budget) {
      contextSize = math.max(128, contextSize ~/ 2);
      if (contextSize <= 512 && keyType == 'F16') {
        keyType = valueType = 'Q8_0';
      }
      if (contextSize <= 256) {
        keyType = valueType = 'Q4_0';
        batchSize = math.min(batchSize, 64);
        physicalBatchSize = math.min(physicalBatchSize, 32);
      }
    }

    return source.copyWith(
      computeBackend: computeBackend,
      gpuLayers: gpuLayers.clamp(0, 99).toInt(),
      contextSize: contextSize.clamp(128, 8192).toInt(),
      cpuThreads: cpuThreads.clamp(1, 8).toInt(),
      batchSize: batchSize.clamp(16, contextSize).toInt(),
      physicalBatchSize:
          physicalBatchSize.clamp(16, math.min(batchSize, contextSize)).toInt(),
      keyCacheType: keyType,
      valueCacheType: valueType,
      flashAttention: flashAttention,
      useMemoryLock: false,
      configuredAt: DateTime.now(),
    );
  }

  bool _fits(ModelConfig config, RuntimeHealth h, int modelBytes) {
    final estimated = _estimatedBytes(
      config: config,
      modelBytes: modelBytes,
      kvBytesPerToken: _kvBytesPerToken(modelBytes, config.keyCacheType),
    );
    return estimated <= _memoryBudget(h);
  }

  int _memoryBudget(RuntimeHealth h) {
    final total = h.totalRamBytes;
    final available = h.availableMemoryBytes;
    if (total <= 0 && available <= 0) return 900 * 1024 * 1024;

    final totalBudget = total <= 0
        ? 1 << 62
        : (total * (total < 5 * 1024 * 1024 * 1024 ? 0.54 : 0.62)).round();
    final liveBudget = available <= 0
        ? 1 << 62
        : math.max(128 * 1024 * 1024, available - 240 * 1024 * 1024);
    return math.min(totalBudget, liveBudget);
  }

  int _estimatedBytes({
    required ModelConfig config,
    required int modelBytes,
    required int kvBytesPerToken,
  }) {
    final mappedWeightFactor = config.memoryMapping ? 0.42 : 1.05;
    final gpuFactor = config.gpuLayers > 0 ? 0.24 : 0.0;
    final weights = (modelBytes * (mappedWeightFactor + gpuFactor)).round();
    final kv = kvBytesPerToken * config.contextSize;
    final scratch = config.physicalBatchSize * kvBytesPerToken ~/ 5;
    const overhead = 180 * 1024 * 1024;
    return weights + kv + scratch + overhead;
  }

  static int _kvBytesPerToken(int modelBytes, String cacheType) {
    final gb = modelBytes / (1024.0 * 1024 * 1024);
    final f16 = gb < 1.0
        ? 25 * 1024
        : gb < 2.0
            ? 58 * 1024
            : gb < 5.0
                ? 130 * 1024
                : gb < 10.0
                    ? 200 * 1024
                    : 380 * 1024;
    return switch (cacheType) {
      'Q4_0' || 'Q4_1' || 'IQ4_NL' => (f16 * 0.35).round(),
      'Q5_0' || 'Q5_1' => (f16 * 0.45).round(),
      'Q8_0' => (f16 * 0.55).round(),
      'F32' => f16 * 2,
      _ => f16,
    };
  }

  static String _configKey(ModelConfig c) => [
        c.computeBackend,
        c.gpuLayers,
        c.contextSize,
        c.cpuThreads,
        c.batchSize,
        c.physicalBatchSize,
        c.keyCacheType,
        c.valueCacheType,
        c.flashAttention,
      ].join(':');
}
