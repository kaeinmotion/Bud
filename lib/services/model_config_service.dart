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

  /// Returns saved config for a model, or null if none exists.
  static Future<ModelConfig?> load(String modelFilename) async {
    try {
      final file = await _file(modelFilename);
      if (!await file.exists()) return null;
      return ModelConfig.tryFromJson(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  /// Persists a working config to disk.
  static Future<void> save(String modelFilename, ModelConfig config) async {
    try {
      final file = await _file(modelFilename);
      await file.writeAsString(config.toJsonString());
    } catch (_) {}
  }

  /// Deletes the config for a model (e.g. when the model file is deleted).
  static Future<void> delete(String modelFilename) async {
    try {
      final file = await _file(modelFilename);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Returns saved config if available, otherwise computes from device hardware
  /// and model file size. Does NOT try to load the model — that's the caller's job.
  static Future<ModelConfig> loadOrCompute(String filename, int modelSizeBytes) async {
    final saved = await load(filename);
    if (saved != null) return saved;
    return compute(filename, modelSizeBytes);
  }

  /// Derives optimal settings from device RAM and model file size.
  /// Uses KV-cache memory estimation to pick the largest safe context.
  static Future<ModelConfig> compute(String filename, int modelSizeBytes) async {
    int ramBytes = 0;
    int cpuCount = 4;
    try {
      final caps = await FlutterLlama.instance.getDeviceCapabilities();
      ramBytes = caps.totalRamBytes;
      cpuCount = caps.cpuCount;
    } catch (_) {}

    final threads = cpuCount.clamp(2, 6);

    // Available bytes after OS overhead and model weights (with 5% llama.cpp overhead).
    const osOverhead = 600 * 1024 * 1024;
    final modelNeeds = (modelSizeBytes * 1.05).toInt();
    final available = ramBytes - modelNeeds - osOverhead;

    // KV-cache bytes per context token — estimated from model size tier.
    final kvPerToken = _kvBytesPerToken(modelSizeBytes);

    // Pick largest context size that fits in 60% of available memory.
    int contextSize = 128;
    for (final ctx in const [4096, 2048, 1024, 512, 256, 128]) {
      if (available > 0 && kvPerToken * ctx <= available * 0.6) {
        contextSize = ctx;
        break;
      }
    }

    // Metal on iOS uses unified memory — always prefer it when available.
    final backend = Platform.isIOS ? 'metal' : 'auto';
    // 99 = offload all layers; llama.cpp caps internally to actual model layer count.
    final gpuLayers = backend == 'metal' ? 99 : 0;

    return ModelConfig(
      computeBackend:    backend,
      gpuLayers:         gpuLayers,
      contextSize:       contextSize,
      cpuThreads:        threads,
      batchSize:         512,
      physicalBatchSize: 512,
      flashAttention:    Platform.isIOS ? 'on' : 'auto',
      keyCacheType:      'F16',
      valueCacheType:    'F16',
      useMemoryLock:     false,
      memoryMapping:     true,
      deviceRamBytes:    ramBytes,
      configuredAt:      DateTime.now(),
    );
  }

  /// Returns progressively more conservative fallback configs to retry on failure.
  /// Order: halve context → minimal CPU-only.
  static List<ModelConfig> fallbacks(ModelConfig base) => [
    base.copyWith(
      contextSize: (base.contextSize ~/ 2).clamp(128, 4096),
      configuredAt: DateTime.now(),
    ),
    base.copyWith(
      contextSize: 128,
      gpuLayers: 0,
      computeBackend: 'cpu',
      configuredAt: DateTime.now(),
    ),
  ];

  // KV-cache bytes per token estimate by model size.
  //   Formula: 2 (k+v) × n_layers × n_kv_heads × head_dim × sizeof(f16)
  //   GQA models (7B+) have fewer kv_heads than query heads.
  static int _kvBytesPerToken(int modelSizeBytes) {
    final gb = modelSizeBytes / (1024.0 * 1024 * 1024);
    if (gb < 1.0)  return 25  * 1024; // <1GB  tiny (0.5B)
    if (gb < 2.0)  return 58  * 1024; // 1–2GB 3B GQA
    if (gb < 5.0)  return 130 * 1024; // 2–5GB 7B GQA
    if (gb < 10.0) return 200 * 1024; // 5–10GB 13B
    return 380 * 1024;                 // 10GB+  70B
  }
}
