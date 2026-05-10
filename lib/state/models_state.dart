import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app/constants.dart';
import '../models/local_model.dart';
import '../services/bud_storage.dart';
import '../services/audio_classifier_service.dart';
import '../services/core_ml_service.dart';
import '../services/crash_recovery_manager.dart';
import '../services/device_service.dart';
import '../services/llm_service.dart';
import '../services/model_config_service.dart';
import '../services/model_downloader.dart';
import '../services/hf_api_service.dart';
import '../services/inference_scheduler.dart';
import '../services/inference_profile_service.dart';
import '../services/inference_runtime_service.dart';
import '../services/inference_telemetry_service.dart';
import '../services/model_safety_manager.dart';
import 'chat_state.dart';
import 'settings_state.dart';

class ModelsState extends ChangeNotifier {
  // Seed model downloaded automatically on first install so new users have
  // something to chat with immediately. bartowski's 1B is small (~800 MB),
  // fast on all devices, and a reliable default for every bud persona.
  static const _seedKey = 'first_run_seed';
  static const _seedModelId = 'bartowski/Llama-3.2-1B-Instruct-GGUF';
  static const _seedFilename = 'Llama-3.2-1B-Instruct-Q4_K_M.gguf';
  static const _seedName = 'Llama-3.2-1B-Instruct';
  static const _seedSize = 800000000; // rough estimate; stream gets real size

  final LlmService _llmService;
  final CoreMLService _coreMLService = CoreMLService();
  final AudioClassifierService _audioClassifierService =
      AudioClassifierService();
  final SettingsState _settings;
  final ModelDownloader _downloader = ModelDownloader();
  final HfApiService _api = HfApiService();
  final DeviceService _deviceService = DeviceService();
  final InferenceRuntimeService _runtimeService = InferenceRuntimeService();
  final InferenceProfileService _profileService = InferenceProfileService();
  final InferenceTelemetryService _telemetryService =
      InferenceTelemetryService();
  final ModelSafetyManager _modelSafetyManager = const ModelSafetyManager();
  final CrashRecoveryManager _crashRecovery = CrashRecoveryManager.instance;

  ChatState? _chatState;

  List<LocalModel> _localModels = [];
  String? _loadedPath;
  DownloadProgress? _activeDownload;
  String? _activeDownloadFilename;
  String? _activeDownloadModelId;
  bool _isLoading = false;
  String? _error;

  // Per-model compatibility cache: hfRepoId → DeviceCompat
  final Map<String, DeviceCompat> _compatCache = {};

  ModelsState(this._llmService, this._settings);

  void setChatState(ChatState chatState) => _chatState = chatState;

  List<LocalModel> get localModels => List.unmodifiable(_localModels);
  String? get loadedPath => _loadedPath;
  DownloadProgress? get activeDownload => _activeDownload;
  String? get activeDownloadFilename => _activeDownloadFilename;
  String? get activeDownloadModelId => _activeDownloadModelId;
  bool get isLoading => _isLoading;
  String? get error => _error;

  DeviceCompat compatFor(String hfRepoId) =>
      _compatCache[hfRepoId] ?? DeviceCompat.compatible();

  Future<void> init() async {
    final history = await _crashRecovery.loadSafetyHistory();
    if (history.previousCrashDuringGpu ||
        history.previousCrashDuringModelLoad ||
        history.previousCrashDuringGeneration ||
        history.gpuFailureCount >= 2 ||
        history.runtimeFailureCount >= 2) {
      _settings.applyCpuSafeMode(notify: false);
    }
    _localModels = await _readPersistedModels();
    notifyListeners();
    _triggerFirstRunDownload(); // fire-and-forget background seed
  }

  // Downloads the seed model exactly once on first install.
  // Flag lifecycle: null → 'downloading' → 'done' (or null on failure so next
  // launch retries). A crash while 'downloading' is detected on next launch
  // and reset to null so the download restarts cleanly.
  Future<void> _triggerFirstRunDownload() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final status = prefs.getString(_seedKey);

      if (status == 'done') return;
      // Crashed mid-download last time — let it retry this launch.
      if (status == 'downloading') await prefs.remove(_seedKey);

      // Already have a model (downloaded manually, imported, or seed completed).
      if (_localModels.isNotEmpty) {
        await prefs.setString(_seedKey, 'done');
        return;
      }

      // Don't compete with a user-initiated download.
      if (_activeDownload != null) return;

      // Storage pre-flight — skip silently if device is full.
      final compat = await _deviceService.check(_seedSize);
      if (!compat.hasStorage) return;

      await prefs.setString(_seedKey, 'downloading');
      final countBefore = _localModels.length;

      await downloadModel(
        modelId: _seedModelId,
        filename: _seedFilename,
        size: _seedSize,
        downloadUrl: _api.downloadUrl(_seedModelId, _seedFilename),
        modelName: _seedName,
      );

      if (_localModels.length > countBefore) {
        await prefs.setString(_seedKey, 'done');
      } else {
        // Download failed — remove flag so next launch retries.
        await prefs.remove(_seedKey);
      }
    } catch (_) {
      // Any unexpected error (prefs unavailable, etc.) — silently skip.
    }
  }

  Future<void> refresh() async {
    _compatCache.clear();
    await init();
  }

  /// Pre-populate the compat cache for a model. Called from the UI once per card.
  Future<void> checkCompatibility(String hfRepoId, int approxSizeBytes) async {
    if (_compatCache.containsKey(hfRepoId)) return;
    final result = await _deviceService.check(approxSizeBytes);
    _compatCache[hfRepoId] = result;
    notifyListeners();
  }

  Future<void> downloadBestVariant(String modelId,
      {String? modelName, int? approxSizeBytes}) async {
    _error = null;
    _isLoading = true;
    notifyListeners();

    try {
      final file = await _api.findQ4KM(modelId, hfToken: _settings.hfToken);
      _isLoading = false;
      if (file == null) {
        _error = 'No GGUF variant found. Try a different model.';
        notifyListeners();
        return;
      }

      // Pre-flight storage + RAM check using actual file size from HF API.
      final compat = await _deviceService.check(file.size);
      if (compat.tooLargeForRam) {
        _error = 'Model too large for device RAM. Use a smaller quantization.';
        notifyListeners();
        return;
      }
      if (!compat.hasStorage) {
        _error = 'Not enough storage. Free up space and try again.';
        notifyListeners();
        return;
      }

      await downloadModel(
        modelId: modelId,
        filename: file.filename,
        size: file.size,
        downloadUrl: _api.downloadUrl(modelId, file.filename),
        modelName: modelName,
      );
    } catch (e) {
      _isLoading = false;
      _error = 'Connection failed. Check your internet and try again.';
      notifyListeners();
    }
  }

  Future<void> downloadModel({
    required String modelId,
    required String filename,
    required int size,
    required String downloadUrl,
    String? modelName,
  }) async {
    _activeDownloadFilename = filename;
    _activeDownloadModelId = modelId;
    _activeDownload = DownloadProgress(received: 0, total: size);
    _error = null;
    notifyListeners();

    try {
      await for (final progress in _downloader.download(
        url: downloadUrl,
        filename: filename,
        subfolder: modelName,
      )) {
        _activeDownload = progress;
        notifyListeners();
      }

      final String savedPath;
      if (modelName != null) {
        savedPath = await BudStorage.modelFilePath(modelName, filename);
      } else {
        final docs = await getApplicationDocumentsDirectory();
        savedPath = '${docs.path}/Bud/Other/$filename';
      }

      final model = LocalModel(
        modelId: modelId,
        filename: filename,
        localPath: savedPath,
        size: size,
        downloadedAt: DateTime.now(),
      );

      _localModels.add(model);
      await _persistModels();
    } catch (e) {
      if (e.toString().contains('cancelled')) return;
      _error = 'Download failed. Tap to retry.';
    } finally {
      _activeDownload = null;
      _activeDownloadFilename = null;
      _activeDownloadModelId = null;
      notifyListeners();
    }
  }

  Future<bool> loadModel(LocalModel model) async {
    if (_isLoading) return false;

    // .mlpackage bundles (CoreML LLMs and audio classifiers) are directories.
    final exists = (model.isCoreML || model.isAudioClassifier)
        ? Directory(model.localPath).existsSync() ||
            File(model.localPath).existsSync()
        : File(model.localPath).existsSync();
    if (!exists) {
      _error = 'Model file missing. Re-import to use it.';
      notifyListeners();
      return false;
    }

    if (!InferenceScheduler.instance.tryStart('model_load')) {
      _error = 'Another AI task is still running. Try again in a moment.';
      notifyListeners();
      return false;
    }

    try {
      await _chatState?.stopGeneration();
    } catch (e) {
      InferenceScheduler.instance.finish('model_load');
      _error = 'Could not stop the active generation: ${e.toString()}';
      notifyListeners();
      return false;
    }

    _error = null;
    _isLoading = true;
    notifyListeners();

    bool success = false;

    try {
      await _crashRecovery.markModelLoadStarted(
        modelId: model.modelId,
        backend: model.backend.name,
        contextSize: _settings.contextSize,
        batchSize: _settings.batchSize.round(),
        gpuLayers: _settings.gpuLayers.round(),
      );
      if (model.isAudioClassifier) {
        final err = await _audioClassifierService.loadModel(model.localPath);
        if (err == null) {
          success = true;
          _loadedPath = model.localPath;
          _chatState?.setCurrentModelId(model.modelId);
          _chatState?.setAudioClassifierService(_audioClassifierService);
        } else {
          _error = err;
        }
      } else if (model.isCoreML) {
        final err = await _coreMLService.loadModel(model.localPath);
        if (err != null && err.contains('tokenizer')) {
          _error = err;
          success = true;
        } else if (err != null) {
          _error = err;
        } else {
          success = true;
        }
        if (success) {
          _loadedPath = model.localPath;
          _chatState?.setCurrentModelId(model.modelId);
          _chatState?.setCoreMLService(_coreMLService);
        }
      } else {
        final ramCompat = await _deviceService.check(model.size);
        if (ramCompat.tooLargeForRam) {
          _error =
              'Model too large for device RAM. Use a smaller quantization.';
          return false;
        }

        final baseConfig =
            await ModelConfigService.loadOrCompute(model.filename, model.size);
        final health = await _runtimeService.health();
        final inspection = await _modelSafetyManager.inspect(
          model: model,
          config: baseConfig,
          health: health,
        );
        unawaited(_telemetryService.record({
          'event': 'model_safety_inspection',
          'modelId': model.modelId,
          'filename': model.filename,
          'accepted': inspection.accepted,
          'rejectionReason': inspection.rejectionReason,
          'warnings': inspection.warnings,
          'inspection': inspection.toJson(),
        }));
        if (!inspection.accepted) {
          _error = inspection.rejectionReason;
          return false;
        }
        final admission = await _runtimeService.admitModel(
          model: model,
          base: baseConfig,
          fallbacks: ModelConfigService.fallbacks(baseConfig),
        );
        unawaited(_telemetryService.record({
          'event': 'load_admission',
          'modelId': model.modelId,
          'filename': model.filename,
          'modelSize': model.size,
          'accepted': admission.accepted,
          'reason': admission.reason,
          'health': admission.health.toJson(),
          'notes': admission.notes,
          'candidateCount': admission.candidates.length,
        }));
        if (!admission.accepted) {
          _error = admission.reason ?? 'Model rejected by runtime admission.';
          return false;
        }
        final attempts = admission.candidates;
        final modified = await File(model.localPath).lastModified();

        for (final config in attempts) {
          _settings.applyModelConfig(config);
          try {
            success = await _llmService.loadModel(model.localPath, _settings);
          } catch (_) {
            success = false;
          }
          if (success) {
            final profileKey = _runtimeService.profileKeyFor(
              model: model,
              config: config,
              backend: _llmService.actualComputeBackend,
              actualContext: _llmService.actualContextSize,
              actualGpuLayers: _llmService.actualGpuLayers,
              modified: modified,
            );
            final benchmark = await _llmService.benchmarkLoadedModel();
            unawaited(_profileService.recordBenchmark(
              modelKey: profileKey,
              contextSize: _llmService.actualContextSize,
              backend: _llmService.actualComputeBackend,
              gpuLayers: _llmService.actualGpuLayers,
              healthy: benchmark.healthy,
              timeToFirstTokenMs: benchmark.timeToFirstTokenMs,
              totalMs: benchmark.totalMs,
              tokensPerSec: benchmark.tokensPerSec,
              headroomAfterBytes: benchmark.headroomAfterBytes,
            ));
            unawaited(_telemetryService.record({
              'event': 'load_attempt',
              'modelId': model.modelId,
              'filename': model.filename,
              'profileKey': profileKey,
              'success': true,
              'config': config.toJson(),
              'actualBackend': _llmService.actualComputeBackend,
              'actualContext': _llmService.actualContextSize,
              'actualGpuLayers': _llmService.actualGpuLayers,
              'benchmark': benchmark.toJson(),
            }));
            if (!benchmark.healthy ||
                (benchmark.headroomAfterBytes > 0 &&
                    benchmark.headroomAfterBytes < 128 * 1024 * 1024)) {
              await _llmService.unloadModel();
              success = false;
              continue;
            }
            // Write the values llm_service actually used back into settings
            // so the Settings screen shows real numbers.
            _settings.contextSize = _llmService.actualContextSize;
            _settings.gpuLayers = _llmService.actualGpuLayers.toDouble();
            _settings.computeBackend = _llmService.actualComputeBackend;
            _settings.keyCacheType = _llmService.actualKeyCacheType;
            _settings.valueCacheType = _llmService.actualKeyCacheType;
            await ModelConfigService.save(
                model.filename,
                config.copyWith(
                  contextSize: _llmService.actualContextSize,
                  gpuLayers: _llmService.actualGpuLayers,
                  computeBackend: _llmService.actualComputeBackend,
                  keyCacheType: _llmService.actualKeyCacheType,
                  valueCacheType: _llmService.actualKeyCacheType,
                  configuredAt: DateTime.now(),
                ));
            await _settings.save();
            _loadedPath = model.localPath;
            _chatState?.setCurrentModelId(
              model.modelId,
              runtimeProfileKey: profileKey,
            );
            _chatState?.setCoreMLService(null);
            break;
          } else {
            unawaited(_telemetryService.record({
              'event': 'load_attempt',
              'modelId': model.modelId,
              'filename': model.filename,
              'success': false,
              'config': config.toJson(),
            }));
          }
        }

        if (!success) {
          // Stale or corrupt model config caused all attempts to fail.
          // Delete it so the next load recomputes fresh from hardware caps.
          await ModelConfigService.delete(model.filename);
          _error =
              'Could not load model. Cached config was reset. Tap Load to try again. '
              'If it still fails, try a smaller quantization or a smaller model.';
        }
      }
    } catch (e) {
      _error = 'Load failed: ${e.toString().split('\n').first}';
      success = false;
    } finally {
      await _crashRecovery.markCompleted();
      InferenceScheduler.instance.finish('model_load');
      _isLoading = false;
      notifyListeners();
    }

    return success;
  }

  /// Called by LifecycleObserver when app resumes after autoOffload unloaded the model.
  Future<void> reloadLastModel() async {
    if (_loadedPath == null || _localModels.isEmpty) return;
    final path = _loadedPath!;
    final local = _localModels.firstWhere(
      (m) => m.localPath == path,
      orElse: () => _localModels.first,
    );
    await loadModel(local);
  }

  Future<void> deleteModel(LocalModel model) async {
    if (model.isCoreML) {
      final dir = Directory(model.localPath);
      if (await dir.exists()) await dir.delete(recursive: true);
    } else {
      final file = File(model.localPath);
      if (await file.exists()) await file.delete();
      await ModelConfigService.delete(model.filename);
    }

    if (_loadedPath == model.localPath) {
      if (model.isAudioClassifier) {
        await _audioClassifierService.unloadModel();
        _chatState?.setAudioClassifierService(null);
      } else if (model.isCoreML) {
        await _coreMLService.unloadModel();
        _chatState?.setCoreMLService(null);
      } else {
        await _llmService.unloadModel();
      }
      _loadedPath = null;
      _chatState?.setCurrentModelId(null);
    }

    _localModels.removeWhere((m) => m.localPath == model.localPath);
    await _persistModels();
    notifyListeners();
  }

  Future<void> addLocalModel(LocalModel model) async {
    if (_localModels.any((m) => m.localPath == model.localPath)) return;
    _localModels.add(model);
    await _persistModels();
    notifyListeners();
  }

  void cancelDownload() {
    _downloader.cancel();
    _activeDownload = null;
    _activeDownloadFilename = null;
    _activeDownloadModelId = null;
    notifyListeners();
  }

  bool isDownloaded(String modelId) =>
      _localModels.any((m) => m.modelId == modelId);

  bool isActive(String modelId) {
    final model = _localModels.where((m) => m.modelId == modelId);
    if (model.isEmpty) return false;
    return model.any((m) => m.localPath == _loadedPath);
  }

  LocalModel? getLocal(String modelId) {
    try {
      return _localModels.firstWhere((m) => m.modelId == modelId);
    } catch (_) {
      return null;
    }
  }

  Future<File> _metaFile() async {
    final bud = await BudStorage.budDir;
    final newFile = File('${bud.path}/metadata.json');
    if (!await newFile.exists()) {
      final docs = await getApplicationDocumentsDirectory();
      final oldFile = File('${docs.path}/models/metadata.json');
      if (await oldFile.exists()) {
        await oldFile.copy(newFile.path);
      }
    }
    return newFile;
  }

  Future<List<LocalModel>> _readPersistedModels() async {
    try {
      final file = await _metaFile();
      List<LocalModel> models = [];
      if (await file.exists()) {
        models = LocalModel.listFromJson(await file.readAsString());
      }

      final result = <LocalModel>[];
      var changed = false;
      for (final m in models) {
        if (await File(m.localPath).exists()) {
          result.add(m);
        } else {
          final newPath = await BudStorage.findModel(m.filename);
          if (newPath != null) {
            result.add(m.copyWith(localPath: newPath));
            changed = true;
          }
        }
      }

      final recovered = await _recoverOrphanedModels(result);
      if (recovered.isNotEmpty) {
        result.addAll(recovered);
        changed = true;
      }

      if (changed) await _persistModels();
      return result;
    } catch (_) {
      return [];
    }
  }

  // Scans Bud folder for .gguf files not in metadata and re-registers them.
  // Deduplicates by filename — if the same filename appears in multiple directories,
  // keeps the largest copy (most likely to be a complete download).
  // Skips files under 10 MB to avoid corrupt partial downloads from being registered.
  static const _minModelBytes = 10 * 1024 * 1024; // 10 MB

  Future<List<LocalModel>> _recoverOrphanedModels(
      List<LocalModel> known) async {
    try {
      final base = await BudStorage.budDir;
      final knownPaths = known.map((m) => m.localPath).toSet();
      // Skip any filename already covered by a known (persisted) model.
      final knownFilenames = known.map((m) => m.filename).toSet();
      // filename → best candidate so far
      final best = <String, LocalModel>{};

      for (final entity in base.listSync(recursive: true).whereType<File>()) {
        if (!entity.path.endsWith('.gguf')) continue;
        if (knownPaths.contains(entity.path)) continue;
        final filename = entity.uri.pathSegments.last;
        if (knownFilenames.contains(filename)) continue;

        final filenameLower = filename.toLowerCase();
        final fileStat = await entity.stat();

        // Skip suspiciously small files — likely interrupted/corrupt downloads.
        if (fileStat.size < _minModelBytes) continue;

        // Try to match against a curated model by repo name keywords.
        CuratedModel? match;
        for (final cm in curatedModels) {
          final repoName = cm.hfRepoId.split('/').last.toLowerCase();
          final keywords = repoName
              .replaceAll('-gguf', '')
              .split('-')
              .where((k) => k.length > 1)
              .toList();
          final matchCount =
              keywords.where((k) => filenameLower.contains(k)).length;
          if (matchCount >= (keywords.length * 0.6).ceil()) {
            match = cm;
            break;
          }
        }

        final modelId = match?.hfRepoId ?? filename.replaceAll('.gguf', '');
        final candidate = LocalModel(
          modelId: modelId,
          filename: filename,
          localPath: entity.path,
          size: fileStat.size,
          downloadedAt: fileStat.modified,
        );

        // Keep the largest copy when duplicates exist (larger = more complete).
        final existing = best[filename];
        if (existing == null || candidate.size > existing.size) {
          best[filename] = candidate;
        }
      }

      return best.values.toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _persistModels() async {
    final file = await _metaFile();
    await file.writeAsString(LocalModel.listToJson(_localModels));
  }
}
