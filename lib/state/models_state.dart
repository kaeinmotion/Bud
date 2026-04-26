import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../app/constants.dart';
import '../models/local_model.dart';
import '../services/bud_storage.dart';
import '../services/device_service.dart';
import '../services/llm_service.dart';
import '../services/model_config_service.dart';
import '../services/model_downloader.dart';
import '../services/hf_api_service.dart';
import 'chat_state.dart';
import 'settings_state.dart';

class ModelsState extends ChangeNotifier {
  final LlmService _llmService;
  final SettingsState _settings;
  final ModelDownloader _downloader = ModelDownloader();
  final HfApiService _api = HfApiService();
  final DeviceService _deviceService = DeviceService();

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
    _localModels = await _readPersistedModels();
    notifyListeners();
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
    if (!File(model.localPath).existsSync()) {
      _error = 'Model file missing. Re-download to use it.';
      notifyListeners();
      return false;
    }

    // Hard RAM block — prevent crash before it happens.
    final ramCompat = await _deviceService.check(model.size);
    if (ramCompat.tooLargeForRam) {
      _error = 'Model too large for device RAM. Use a smaller quantization.';
      notifyListeners();
      return false;
    }

    // Stop any in-progress generation before touching the model bridge.
    // Unloading while a stream is active crashes the EventChannel.
    await _chatState?.stopGeneration();

    _error = null;
    _isLoading = true;
    notifyListeners();

    // Load saved config or compute optimal config from device + model size.
    // Then auto-retry with progressively reduced settings until load succeeds.
    final baseConfig = await ModelConfigService.loadOrCompute(model.filename, model.size);
    final attempts = [baseConfig, ...ModelConfigService.fallbacks(baseConfig)];

    bool success = false;

    for (final config in attempts) {
      _settings.applyModelConfig(config);
      try {
        success = await _llmService.loadModel(model.localPath, _settings);
      } catch (_) {
        success = false;
      }
      if (success) {
        await ModelConfigService.save(model.filename, config);
        await _settings.save();
        break;
      }
    }

    if (success) {
      _loadedPath = model.localPath;
      _error = null;
      _chatState?.setCurrentModelId(model.modelId);
      await _llmService.warmUp();
    } else {
      _error = 'Load failed. Try a smaller model or lower GPU layers in Settings.';
    }

    _isLoading = false;
    notifyListeners();
    return success;
  }

  /// Called by LifecycleObserver when app resumes after autoOffload unloaded the model.
  Future<void> reloadLastModel() async {
    if (_loadedPath == null) return;
    final path = _loadedPath!;
    final local = _localModels.firstWhere(
      (m) => m.localPath == path,
      orElse: () => _localModels.first,
    );
    await loadModel(local);
  }

  Future<void> deleteModel(LocalModel model) async {
    final file = File(model.localPath);
    if (await file.exists()) await file.delete();
    await ModelConfigService.delete(model.filename);

    if (_loadedPath == model.localPath) {
      await _llmService.unloadModel();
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
  Future<List<LocalModel>> _recoverOrphanedModels(List<LocalModel> known) async {
    try {
      final base = await BudStorage.budDir;
      final knownPaths = known.map((m) => m.localPath).toSet();
      final recovered = <LocalModel>[];

      for (final entity in base.listSync(recursive: true).whereType<File>()) {
        if (!entity.path.endsWith('.gguf')) continue;
        if (knownPaths.contains(entity.path)) continue;

        final filename = entity.uri.pathSegments.last;
        final filenameLower = filename.toLowerCase();
        final fileStat = await entity.stat();

        // Try to match against a curated model by repo name keywords.
        CuratedModel? match;
        for (final cm in curatedModels) {
          final repoName = cm.hfRepoId.split('/').last.toLowerCase();
          final keywords = repoName
              .replaceAll('-gguf', '')
              .split('-')
              .where((k) => k.length > 1)
              .toList();
          final matchCount = keywords.where((k) => filenameLower.contains(k)).length;
          if (matchCount >= (keywords.length * 0.6).ceil()) {
            match = cm;
            break;
          }
        }

        final modelId = match?.hfRepoId ?? filename.replaceAll('.gguf', '');
        recovered.add(LocalModel(
          modelId: modelId,
          filename: filename,
          localPath: entity.path,
          size: fileStat.size,
          downloadedAt: fileStat.modified,
        ));
      }

      return recovered;
    } catch (_) {
      return [];
    }
  }

  Future<void> _persistModels() async {
    final file = await _metaFile();
    await file.writeAsString(LocalModel.listToJson(_localModels));
  }
}
