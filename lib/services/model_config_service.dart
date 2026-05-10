import 'dart:io';
import 'package:flutter_llama/flutter_llama.dart';
import '../models/model_config.dart';
import 'bud_storage.dart';

class ModelConfigService {
  static Future<Directory> _configDir() async {
    final bud = await BudStorage.budDir;
    final dir = Directory('${bud.path}/model_configs');
    await dir.create(recursive: true);
    return dir;
  }

  static String _stem(String filename) =>
      filename.replaceAll('.gguf', '').replaceAll(RegExp(r'[^\w]'), '_');

  static Future<File> _file(String filename) async {
    final dir = await _configDir();
    return File('${dir.path}/${_stem(filename)}.json');
  }

  static Future<ModelConfig?> load(String modelFilename) async {
    try {
      final file = await _file(modelFilename);
      if (!await file.exists()) return null;
      final source = await file.readAsString();
      final json = ModelConfig.tryDecode(source);
      if (json == null) return null;
      if (json['schemaVersion'] != ModelConfig.currentSchemaVersion) {
        return null;
      }
      return ModelConfig.tryFromMap(json);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String modelFilename, ModelConfig config) async {
    try {
      final file = await _file(modelFilename);
      await file.writeAsString(config.toJsonString());
    } catch (_) {}
  }

  static Future<void> delete(String modelFilename) async {
    try {
      final file = await _file(modelFilename);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  static Future<ModelConfig> loadOrCompute(
      String filename, int modelSizeBytes) async {
    final saved = await load(filename);
    if (saved != null) return saved;
    return compute(filename, modelSizeBytes);
  }

  /// Derives safe settings from device RAM and model file size.
  /// Calculates a proportional GPU layer count to avoid Metal OOM crashes,
  /// and switches to Q8_0 KV cache when memory headroom is tight.
  static Future<ModelConfig> compute(
      String filename, int modelSizeBytes) async {
    int ramBytes = 0;
    int cpuCount = 4;
    try {
      final caps = await FlutterLlama.instance.getDeviceCapabilities();
      ramBytes = caps.totalRamBytes;
      cpuCount = caps.cpuCount;
    } catch (_) {}

    final threads = cpuCount.clamp(2, 6);

    // Headroom after OS and model weights (5% llama.cpp overhead).
    // 1.2 GB matches real-world iOS system usage on 4 GB devices.
    const osOverhead = 1200 * 1024 * 1024;
    final modelNeeds = (modelSizeBytes * 1.05).toInt();
    final available = ramBytes - modelNeeds - osOverhead;

    // KV-cache bytes per context token.
    final kvPerToken = _kvBytesPerToken(modelSizeBytes);

    // Use Q8_0 KV cache when headroom < 1 GB — halves KV footprint at minimal quality loss.
    final kvTight = available < 1024 * 1024 * 1024;
    final cacheType = kvTight ? 'Q8_0' : 'F16';
    final effectiveKvPerToken = kvTight ? kvPerToken ~/ 2 : kvPerToken;

    // Largest context that fits in 55% of available memory.
    int contextSize = 128;
    for (final ctx in const [4096, 2048, 1024, 512, 256, 128]) {
      if (available > 0 && effectiveKvPerToken * ctx <= available * 0.55) {
        contextSize = ctx;
        break;
      }
    }

    // Safe GPU layers: how much of the model can fit in GPU headroom.
    // gpuHeadroom = RAM minus OS, KV cache, and a 10% safety buffer.
    final kvBytes = effectiveKvPerToken * contextSize;
    final gpuHeadroom = (ramBytes - osOverhead - kvBytes) * 0.9;
    // Android native build is currently CPU-only (Vulkan/OpenCL disabled in CMake).
    // Keep backend explicit so admission/recovery do not try unstable GPU paths.
    final backend = Platform.isIOS ? 'metal' : 'cpu';
    final gpuLayers = backend == 'metal'
        ? _safeGpuLayers(modelSizeBytes, gpuHeadroom.toInt())
        : 0;

    return ModelConfig(
      computeBackend: backend,
      gpuLayers: gpuLayers,
      contextSize: contextSize,
      cpuThreads: threads,
      batchSize: Platform.isIOS ? 512 : 256,
      physicalBatchSize: Platform.isIOS ? 512 : 128,
      flashAttention: Platform.isIOS ? 'on' : 'off',
      keyCacheType: cacheType,
      valueCacheType: cacheType,
      useMemoryLock: false,
      memoryMapping: true,
      deviceRamBytes: ramBytes,
      configuredAt: DateTime.now(),
    );
  }

  /// Progressively more conservative fallbacks tried on load failure.
  /// Steps: reduce context → halve GPU layers (Q8_0) → quarter GPU layers → CPU only.
  static List<ModelConfig> fallbacks(ModelConfig base) => [
        base.copyWith(
          contextSize: (base.contextSize ~/ 2).clamp(128, 4096),
          batchSize: 256,
          physicalBatchSize: 128,
          configuredAt: DateTime.now(),
        ),
        base.copyWith(
          contextSize: (base.contextSize ~/ 2).clamp(128, 4096),
          gpuLayers: (base.gpuLayers ~/ 2).clamp(0, 99),
          keyCacheType: 'Q8_0',
          valueCacheType: 'Q8_0',
          batchSize: 128,
          physicalBatchSize: 64,
          configuredAt: DateTime.now(),
        ),
        base.copyWith(
          contextSize: 128,
          gpuLayers: (base.gpuLayers ~/ 4).clamp(0, 99),
          keyCacheType: 'Q4_0',
          valueCacheType: 'Q4_0',
          batchSize: 64,
          physicalBatchSize: 32,
          configuredAt: DateTime.now(),
        ),
        base.copyWith(
          contextSize: 128,
          gpuLayers: 0,
          computeBackend: 'cpu',
          keyCacheType: 'Q4_0',
          valueCacheType: 'Q4_0',
          batchSize: 32,
          physicalBatchSize: 16,
          configuredAt: DateTime.now(),
        ),
      ];

  /// Calculates how many layers can safely fit in [gpuHeadroom] bytes.
  /// Estimates total layer count from model size (7B ≈ 32 layers, 13B ≈ 40, etc.).
  static int _safeGpuLayers(int modelSizeBytes, int gpuHeadroom) {
    if (gpuHeadroom <= 0) return 0;
    if (gpuHeadroom >= modelSizeBytes) return 99; // full offload fits
    final gb = modelSizeBytes / (1024.0 * 1024 * 1024);
    final totalLayers = gb < 2
        ? 22
        : gb < 5
            ? 32
            : gb < 10
                ? 40
                : 80;
    final fraction = gpuHeadroom / modelSizeBytes;
    return (fraction * totalLayers).round().clamp(0, 99);
  }

  // KV-cache bytes per token by model size tier (F16 baseline).
  static int _kvBytesPerToken(int modelSizeBytes) {
    final gb = modelSizeBytes / (1024.0 * 1024 * 1024);
    if (gb < 1.0) return 25 * 1024;
    if (gb < 2.0) return 58 * 1024;
    if (gb < 5.0) return 130 * 1024;
    if (gb < 10.0) return 200 * 1024;
    return 380 * 1024;
  }
}
