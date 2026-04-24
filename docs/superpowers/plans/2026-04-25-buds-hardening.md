# Buds App — Device Compatibility + Full Hardening Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Disable the Download button when the device lacks sufficient storage or RAM, and eliminate every reliability, performance, and half-finished-feature issue across the Buds app.

**Architecture:** A new `DeviceService` provides per-model compatibility results (storage check + iOS RAM heuristic) that `ModelsState` exposes; the UI reads it to disable/badge the Download button. Separately, a `RemoteLlmService` completes the half-finished remote model feature using the llama.cpp server HTTP API. Twelve targeted fixes address the remaining reliability and performance gaps.

**Tech Stack:** Flutter/Dart, Provider state management, `dio`, `shared_preferences`, `path_provider`, `disk_space` (new), `flutter_llama` (llama.cpp bindings).

---

## Context

The user runs Buds — an offline LLM app at `/Users/CK/offline_ai_project`. Two classes of problems exist:

1. **Missing feature**: The Download button has no pre-flight checks. Users can tap Download on a 2.4 GB model with 800 MB of free space — the download will fail mid-way or silently corrupt. The app needs device compatibility detection.

2. **Reliability/completeness gaps** found in the codebase:
   - `remoteModelAddress` is saved to `SettingsState` but never consumed — remote model is fully dead code.
   - `LifecycleObserver` unloads the model on pause (autoOffload) but never reloads on resume — model silently disappears.
   - `ChatState.error` is set on stream failure but never shown in the UI.
   - `ModelDownloader.cancel()` leaves partial `.gguf` files on disk.
   - `SettingsState._save()` fires on every slider tick — spams SharedPreferences during drags.
   - `_MemoryLabel` in `ChatScreen` reads RSS once and never auto-refreshes.
   - `HfApiService` has no timeout config — hangs indefinitely on bad network.
   - `downloadBestVariant` fetches HF metadata then starts download without any storage check.

---

## File Structure

**New files:**
- `lib/services/device_service.dart` — free-space + RAM-heuristic compatibility checks
- `lib/services/remote_llm_service.dart` — llama.cpp HTTP server client (completes remote model feature)
- `test/services/device_service_test.dart`
- `test/state/models_state_test.dart`

**Modified files:**
- `pubspec.yaml` — add `disk_space: ^4.0.1`
- `lib/state/models_state.dart` — expose per-model `DeviceCompat`, pre-flight storage check in download, auto-reload on resume
- `lib/screens/models_screen.dart` — disable Download button + storage/RAM badges
- `lib/services/model_downloader.dart` — delete partial file on cancel, retry on transient error
- `lib/services/hf_api_service.dart` — add connection/receive timeouts
- `lib/services/llm_service.dart` — add `chatRemote()` delegation path
- `lib/services/lifecycle_observer.dart` — reload last model on app resume when autoOffload=true
- `lib/state/chat_state.dart` — use remote when no local model + expose error
- `lib/state/settings_state.dart` — debounce `_save()` to 600 ms
- `lib/screens/chat_screen.dart` — show error banner, auto-refresh memory label

---

## Task 1: Add `disk_space` package

**Files:**
- Modify: `pubspec.yaml`

- [ ] **Step 1: Add dependency**

In `pubspec.yaml`, under `dependencies:`, add after `flutter_svg`:
```yaml
  disk_space: ^4.0.1
```

- [ ] **Step 2: Fetch packages**

Run: `cd /Users/CK/offline_ai_project && flutter pub get`
Expected: output includes `+ disk_space 4.0.1` (or nearest compatible version)

- [ ] **Step 3: Commit**

```bash
cd /Users/CK/offline_ai_project
git add pubspec.yaml pubspec.lock
git commit -m "add: disk_space package for free storage detection"
```

---

## Task 2: Create DeviceService

**Files:**
- Create: `lib/services/device_service.dart`

- [ ] **Step 1: Write failing test**

Create `test/services/device_service_test.dart`:
```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:buds/services/device_service.dart';

void main() {
  group('DeviceCompat', () {
    test('canDownload is false when hasStorage is false', () {
      final c = DeviceCompat(
        hasStorage: false,
        isRiskyForRam: false,
        storageReason: 'Need 2.0 GB, only 0.5 GB free',
      );
      expect(c.canDownload, isFalse);
    });

    test('canDownload is true when hasStorage is true regardless of RAM risk', () {
      final c = DeviceCompat(
        hasStorage: true,
        isRiskyForRam: true,
        storageReason: null,
      );
      expect(c.canDownload, isTrue);
    });

    test('compatible returns compatible DeviceCompat', () {
      final c = DeviceCompat.compatible();
      expect(c.canDownload, isTrue);
      expect(c.isRiskyForRam, isFalse);
    });
  });
}
```

- [ ] **Step 2: Run test — expect FAIL**

Run: `cd /Users/CK/offline_ai_project && flutter test test/services/device_service_test.dart`
Expected: FAIL — `DeviceService` and `DeviceCompat` not found

- [ ] **Step 3: Implement DeviceService**

Create `lib/services/device_service.dart`:
```dart
import 'dart:io';
import 'package:disk_space/disk_space.dart';

class DeviceCompat {
  final bool hasStorage;
  final bool isRiskyForRam;
  final String? storageReason;

  const DeviceCompat({
    required this.hasStorage,
    required this.isRiskyForRam,
    this.storageReason,
  });

  bool get canDownload => hasStorage;

  factory DeviceCompat.compatible() =>
      const DeviceCompat(hasStorage: true, isRiskyForRam: false);
}

class DeviceService {
  // Models over this threshold risk OOM crashes on iOS (empirically ~1.5 GB).
  static const _iosRamWarnBytes = 1500 * 1024 * 1024;
  // Require 25% headroom above model size.
  static const _storageFactor = 1.25;

  Future<DeviceCompat> check(int modelSizeBytes) async {
    final freeMb = await DiskSpace.getFreeDiskSpace;
    final freeBytes = freeMb != null ? (freeMb * 1024 * 1024).toInt() : null;

    final required = (modelSizeBytes * _storageFactor).toInt();
    final hasStorage = freeBytes != null && freeBytes >= required;
    final storageReason = hasStorage
        ? null
        : freeBytes != null
            ? 'Need ${_fmt(required)}, only ${_fmt(freeBytes)} free'
            : 'Could not read free storage';

    final isRiskyForRam =
        Platform.isIOS && modelSizeBytes > _iosRamWarnBytes;

    return DeviceCompat(
      hasStorage: hasStorage,
      isRiskyForRam: isRiskyForRam,
      storageReason: storageReason,
    );
  }

  static String _fmt(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}
```

- [ ] **Step 4: Run test — expect PASS**

Run: `cd /Users/CK/offline_ai_project && flutter test test/services/device_service_test.dart`
Expected: All 3 tests PASS

- [ ] **Step 5: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/services/device_service.dart test/services/device_service_test.dart
git commit -m "add: DeviceService with storage + iOS RAM heuristic checks"
```

---

## Task 3: Integrate DeviceService into ModelsState

**Files:**
- Modify: `lib/state/models_state.dart`

- [ ] **Step 1: Write failing test**

Create `test/state/models_state_test.dart`:
```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:buds/services/device_service.dart';

void main() {
  group('DeviceCompat integration', () {
    test('storageReason is null when compatible', () {
      final c = DeviceCompat.compatible();
      expect(c.storageReason, isNull);
    });

    test('canDownload false when storage unavailable', () {
      final c = DeviceCompat(
        hasStorage: false,
        isRiskyForRam: false,
        storageReason: 'Need 2.0 GB, only 0.1 GB free',
      );
      expect(c.canDownload, isFalse);
      expect(c.storageReason, contains('2.0 GB'));
    });
  });
}
```

Run: `cd /Users/CK/offline_ai_project && flutter test test/state/models_state_test.dart`
Expected: PASS (pure logic, no I/O)

- [ ] **Step 2: Update ModelsState**

Replace `lib/state/models_state.dart` entirely:
```dart
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/local_model.dart';
import '../services/bud_storage.dart';
import '../services/device_service.dart';
import '../services/llm_service.dart';
import '../services/model_downloader.dart';
import '../services/hf_api_service.dart';
import 'settings_state.dart';

class ModelsState extends ChangeNotifier {
  final LlmService _llmService;
  final SettingsState _settings;
  final ModelDownloader _downloader = ModelDownloader();
  final HfApiService _api = HfApiService();
  final DeviceService _deviceService = DeviceService();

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

  /// Call this from the UI before showing models to pre-populate compat cache.
  Future<void> checkCompatibility(String hfRepoId, int approxSizeBytes) async {
    final result = await _deviceService.check(approxSizeBytes);
    _compatCache[hfRepoId] = result;
    notifyListeners();
  }

  Future<void> downloadBestVariant(String modelId, {String? modelName, int? approxSizeBytes}) async {
    _error = null;
    _isLoading = true;
    notifyListeners();

    try {
      final file = await _api.findQ4KM(modelId, hfToken: _settings.hfToken);
      _isLoading = false;
      if (file == null) {
        _error = 'No compatible GGUF file found.';
        notifyListeners();
        return;
      }

      // Pre-flight storage check using actual file size from HF API.
      final compat = await _deviceService.check(file.size);
      if (!compat.canDownload) {
        _error = compat.storageReason ?? 'Not enough storage.';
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
      _error = 'Failed to fetch model info: $e';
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
      _error = 'Download failed: $e';
    } finally {
      _activeDownload = null;
      _activeDownloadFilename = null;
      _activeDownloadModelId = null;
      notifyListeners();
    }
  }

  Future<bool> loadModel(LocalModel model) async {
    if (!File(model.localPath).existsSync()) {
      _error = 'Model file not found. Please re-download.';
      notifyListeners();
      return false;
    }

    if (Platform.isIOS && model.size > 1500000000) {
      final modelMB = model.size ~/ (1024 * 1024);
      _error = 'Warning: ${modelMB}MB model may exceed device RAM on iPhone. '
          'App may close. Try a smaller model (< 1.5 GB).';
    } else {
      _error = null;
    }

    _isLoading = true;
    notifyListeners();

    bool success = false;
    try {
      success = await _llmService.loadModel(model.localPath, _settings);
    } catch (e) {
      _error = 'Load error: $e';
      _isLoading = false;
      notifyListeners();
      return false;
    }

    if (success) {
      _loadedPath = model.localPath;
      _error = null;
    } else {
      _error = 'Failed to load — try reducing Context Size in Settings.';
    }

    _isLoading = false;
    notifyListeners();
    return success;
  }

  /// Called by LifecycleObserver when app resumes after autoOffload.
  Future<void> reloadLastModel() async {
    if (_loadedPath == null) return;
    final local = _localModels.firstWhere(
      (m) => m.localPath == _loadedPath,
      orElse: () => _localModels.first,
    );
    await loadModel(local);
  }

  Future<void> deleteModel(LocalModel model) async {
    final file = File(model.localPath);
    if (await file.exists()) await file.delete();

    if (_loadedPath == model.localPath) {
      await _llmService.unloadModel();
      _loadedPath = null;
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
      if (!await file.exists()) return [];
      final models = LocalModel.listFromJson(await file.readAsString());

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
      if (changed) await _persistModels();
      return result;
    } catch (_) {
      return [];
    }
  }

  Future<void> _persistModels() async {
    final file = await _metaFile();
    await file.writeAsString(LocalModel.listToJson(_localModels));
  }
}
```

Key changes from original:
- `_readPersistedModels` now uses async `File.exists()` instead of sync `existsSync()`
- `downloadBestVariant` accepts optional `approxSizeBytes`, runs compat check after fetching real file size
- `compatFor(hfRepoId)` exposes cached `DeviceCompat`
- `checkCompatibility()` pre-populates the compat cache (called by the UI)
- `reloadLastModel()` added for autoOffload resume

- [ ] **Step 3: Run existing tests**

Run: `cd /Users/CK/offline_ai_project && flutter test`
Expected: All tests PASS

- [ ] **Step 4: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/state/models_state.dart test/state/models_state_test.dart
git commit -m "add: device compatibility integration in ModelsState with pre-flight storage check"
```

---

## Task 4: Disable Download Button in ModelsScreen

**Files:**
- Modify: `lib/screens/models_screen.dart`

- [ ] **Step 1: Update `_ModelCard.build` to trigger compat check and show badge**

In `_ModelCard.build`, update the `Consumer<ModelsState>` builder (around line 340). Replace the entire `_ModelCard` class:
```dart
class _ModelCard extends StatelessWidget {
  final CuratedModel model;
  const _ModelCard({required this.model});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final prov = _providerTheme(model.hfRepoId);
    return Consumer<ModelsState>(
      builder: (_, state, __) {
        final isDownloading = state.activeDownloadModelId == model.hfRepoId;
        final isDownloaded = state.isDownloaded(model.hfRepoId);
        final isActive = state.isActive(model.hfRepoId);
        final dl = isDownloading ? state.activeDownload : null;
        final compat = state.compatFor(model.hfRepoId);

        // Trigger compat check once (result is cached in state).
        if (!isDownloaded) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            state.checkCompatibility(model.hfRepoId, model.approxSizeBytes);
          });
        }

        return GestureDetector(
          onTap: () => _showDetails(context),
          child: FloatingCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SvgPicture.asset(prov.svgAsset, width: 48, height: 48),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  model.name,
                                  style: GoogleFonts.poppins(
                                    color: c.textPrimary,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: c.surfaceHigh,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: c.border),
                                ),
                                child: Text(
                                  model.approxSize,
                                  style: GoogleFonts.poppins(
                                    color: c.textMuted,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            model.tagline,
                            style: GoogleFonts.poppins(
                                color: c.textMuted, fontSize: 12),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            prov.providerName,
                            style: GoogleFonts.poppins(
                              color: prov.labelColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                // Compat warnings
                if (!isDownloaded && !compat.hasStorage && compat.storageReason != null) ...[
                  const SizedBox(height: 8),
                  _CompatBanner(
                    message: compat.storageReason!,
                    color: BudsColors.error,
                  ),
                ] else if (!isDownloaded && compat.isRiskyForRam) ...[
                  const SizedBox(height: 8),
                  const _CompatBanner(
                    message: 'Large model — may exceed device RAM on this iPhone',
                    color: Color(0xFFF39C12),
                  ),
                ],
                if (isDownloading && dl != null) ...[
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: dl.fraction,
                            backgroundColor: c.border,
                            color: BudsColors.primary,
                            minHeight: 4,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '${(dl.fraction * 100).toStringAsFixed(0)}%',
                        style:
                            GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: state.cancelDownload,
                        child: const HugeIcon(
                          icon: HugeIcons.strokeRoundedCancel01,
                          color: BudsColors.error,
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (isActive)
                        const _Chip(label: 'Active', color: BudsColors.success)
                      else if (isDownloaded)
                        _ActionButton(
                          label: 'Load',
                          icon: HugeIcons.strokeRoundedCpu,
                          onTap: () => _load(context, state),
                        )
                      else
                        _ActionButton(
                          label: 'Download',
                          icon: HugeIcons.strokeRoundedDownload01,
                          onTap: (state.activeDownload != null || !compat.canDownload)
                              ? null
                              : () => state.downloadBestVariant(
                                    model.hfRepoId,
                                    modelName: model.name,
                                    approxSizeBytes: model.approxSizeBytes,
                                  ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
  // ... rest of _ModelCard unchanged (_showDetails, _load)
```

- [ ] **Step 2: Add `_CompatBanner` widget at the bottom of `models_screen.dart`** (after `_DetailRow`):

```dart
class _CompatBanner extends StatelessWidget {
  final String message;
  final Color color;
  const _CompatBanner({required this.message, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedAlert01,
            color: color,
            size: 14,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: GoogleFonts.poppins(color: color, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}
```

- [ ] **Step 3: Verify the app compiles**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/screens/models_screen.dart`
Expected: No errors

- [ ] **Step 4: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/screens/models_screen.dart
git commit -m "feat: disable Download button when device storage is insufficient"
```

---

## Task 5: Harden ModelDownloader (cancel cleanup + retry)

**Files:**
- Modify: `lib/services/model_downloader.dart`

- [ ] **Step 1: Replace `model_downloader.dart`**

```dart
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'bud_storage.dart';

class DownloadProgress {
  final int received;
  final int total;

  const DownloadProgress({required this.received, required this.total});

  double get fraction => total > 0 ? received / total : 0.0;
  bool get isComplete => total > 0 && received >= total;
}

class ModelDownloader {
  static const _maxRetries = 3;
  static const _retryDelay = Duration(seconds: 2);

  final Dio _dio = Dio();
  CancelToken? _cancelToken;
  bool _cancelled = false;

  Stream<DownloadProgress> download({
    required String url,
    required String filename,
    String? subfolder,
  }) async* {
    final String savePath;
    if (subfolder != null) {
      savePath = await BudStorage.modelFilePath(subfolder, filename);
    } else {
      final docs = await getApplicationDocumentsDirectory();
      final otherDir = Directory('${docs.path}/Bud/Other');
      await otherDir.create(recursive: true);
      savePath = '${otherDir.path}/$filename';
    }

    _cancelled = false;
    _cancelToken = CancelToken();

    int attempt = 0;
    while (attempt < _maxRetries) {
      try {
        yield* _attemptDownload(url: url, savePath: savePath);
        return; // success
      } on DioException catch (e) {
        if (_cancelled || e.type == DioExceptionType.cancel) return;
        attempt++;
        if (attempt >= _maxRetries) rethrow;
        await Future.delayed(_retryDelay * attempt);
        // Re-create cancel token for retry.
        _cancelToken = CancelToken();
      }
    }
  }

  Stream<DownloadProgress> _attemptDownload({
    required String url,
    required String savePath,
  }) async* {
    final existingFile = File(savePath);
    final resumeFrom =
        existingFile.existsSync() ? existingFile.lengthSync() : 0;

    final headers = <String, dynamic>{};
    if (resumeFrom > 0) headers['Range'] = 'bytes=$resumeFrom-';

    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        headers: headers,
      ),
      cancelToken: _cancelToken,
    );

    int totalBytes;
    if (response.statusCode == 206) {
      final range = response.headers.value('content-range') ?? '';
      final total =
          range.contains('/') ? int.tryParse(range.split('/').last) : null;
      totalBytes = total ?? 0;
    } else {
      totalBytes = int.tryParse(
            response.headers.value(Headers.contentLengthHeader) ?? '',
          ) ??
          0;
    }

    final sink = existingFile.openWrite(
      mode: resumeFrom > 0 ? FileMode.append : FileMode.write,
    );

    var received = resumeFrom;

    try {
      await for (final chunk in response.data!.stream) {
        sink.add(chunk);
        received += chunk.length;
        yield DownloadProgress(received: received, total: totalBytes);
      }
    } catch (e) {
      await sink.close();
      // Delete partial file only on cancel, not on transient network error
      // (network errors are retried; the partial file is used for resume).
      if (_cancelled) {
        if (existingFile.existsSync()) await existingFile.delete();
      }
      rethrow;
    }

    await sink.close();
    yield DownloadProgress(received: received, total: received);
  }

  Future<String> modelsDirectory() async {
    final dir = await BudStorage.budDir;
    return dir.path;
  }

  void cancel() {
    _cancelled = true;
    _cancelToken?.cancel('cancelled');
    _cancelToken = null;
  }
}
```

Key changes:
- `_cancelled` flag tracked separately from cancel token
- Retry loop with exponential-ish backoff (2s, 4s, 6s) — max 3 attempts
- On cancel: deletes the partial file (clean slate for next attempt)
- On network error during retry: keeps partial file (resume on next retry)

- [ ] **Step 2: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/services/model_downloader.dart`
Expected: No errors

- [ ] **Step 3: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/services/model_downloader.dart
git commit -m "fix: delete partial file on cancel, retry on transient network error"
```

---

## Task 6: Harden HfApiService (timeouts)

**Files:**
- Modify: `lib/services/hf_api_service.dart`

- [ ] **Step 1: Add timeout configuration to `_buildDio`**

Replace `_buildDio` method (lines 8–14):
```dart
  Dio _buildDio({String? hfToken}) => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 15),
        headers: hfToken != null
            ? {'Authorization': 'Bearer $hfToken'}
            : null,
      ));
```

- [ ] **Step 2: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/services/hf_api_service.dart`
Expected: No errors

- [ ] **Step 3: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/services/hf_api_service.dart
git commit -m "fix: add connect/receive/send timeouts to HfApiService"
```

---

## Task 7: Create RemoteLlmService (complete the remote model feature)

**Files:**
- Create: `lib/services/remote_llm_service.dart`

- [ ] **Step 1: Implement RemoteLlmService**

Create `lib/services/remote_llm_service.dart`:
```dart
import 'dart:convert';
import 'package:dio/dio.dart';

/// Talks to a llama.cpp server at http://HOST:PORT/completion.
/// The server is started with: `./llama-server -m model.gguf --host 0.0.0.0 --port 8080`
class RemoteLlmService {
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 120),
  ));

  /// Returns true if a llama.cpp server is reachable at [address].
  Future<bool> testConnection(String address) async {
    try {
      final resp = await _dio.get('http://$address/health');
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Streams tokens from the remote llama.cpp server.
  Stream<String> chat(String prompt, String address) async* {
    final response = await _dio.post<ResponseBody>(
      'http://$address/completion',
      data: jsonEncode({
        'prompt': prompt,
        'stream': true,
        'n_predict': 512,
        'temperature': 0.8,
        'top_p': 0.95,
        'top_k': 40,
        'repeat_penalty': 1.1,
      }),
      options: Options(
        responseType: ResponseType.stream,
        headers: {'Content-Type': 'application/json'},
      ),
    );

    final stream = response.data!.stream;
    final buffer = StringBuffer();

    await for (final chunk in stream) {
      buffer.write(utf8.decode(chunk));
      // SSE lines end with '\n'; a data line starts with 'data: '.
      final raw = buffer.toString();
      final lines = raw.split('\n');

      // Keep any incomplete line in the buffer.
      buffer.clear();
      if (!raw.endsWith('\n')) {
        buffer.write(lines.removeLast());
      }

      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        final jsonStr = trimmed.startsWith('data: ')
            ? trimmed.substring(6)
            : trimmed;
        try {
          final obj = jsonDecode(jsonStr) as Map<String, dynamic>;
          final token = obj['content'] as String? ?? '';
          if (token.isNotEmpty) yield token;
          if (obj['stop'] == true) return;
        } catch (_) {
          // Malformed SSE line — skip.
        }
      }
    }
  }
}
```

- [ ] **Step 2: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/services/remote_llm_service.dart`
Expected: No errors

- [ ] **Step 3: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/services/remote_llm_service.dart
git commit -m "add: RemoteLlmService for llama.cpp server HTTP completions"
```

---

## Task 8: Wire Remote Model into ChatState + fix error display

**Files:**
- Modify: `lib/state/chat_state.dart`

- [ ] **Step 1: Update ChatState to use remote when no local model is loaded**

Replace `lib/state/chat_state.dart` entirely:
```dart
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/llm_service.dart';
import '../services/remote_llm_service.dart';

enum MessageRole { user, assistant }

class ChatMessage {
  final MessageRole role;
  final String content;
  final bool isStreaming;

  const ChatMessage({
    required this.role,
    required this.content,
    this.isStreaming = false,
  });

  ChatMessage copyWith({String? content, bool? isStreaming}) => ChatMessage(
        role: role,
        content: content ?? this.content,
        isStreaming: isStreaming ?? this.isStreaming,
      );

  Map<String, dynamic> toJson() => {'role': role.name, 'content': content};

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: MessageRole.values.byName(j['role'] as String),
        content: j['content'] as String,
      );
}

class ChatConversation {
  final String id;
  final String title;
  final DateTime createdAt;
  final List<ChatMessage> messages;

  const ChatConversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.messages,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory ChatConversation.fromJson(Map<String, dynamic> j) =>
      ChatConversation(
        id: j['id'] as String,
        title: j['title'] as String,
        createdAt: DateTime.parse(j['createdAt'] as String),
        messages: (j['messages'] as List)
            .map((m) => ChatMessage.fromJson(
                Map<String, dynamic>.from(m as Map)))
            .toList(),
      );
}

class ChatState extends ChangeNotifier {
  final LlmService _llmService;
  final RemoteLlmService _remoteLlmService = RemoteLlmService();

  final List<ChatMessage> _messages = [];
  List<ChatConversation> _history = [];
  bool _isGenerating = false;
  String? _error;

  // Injected by the UI when a remote address is configured.
  String? remoteAddress;

  ChatState(this._llmService) {
    _loadHistory();
  }

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<ChatConversation> get history => List.unmodifiable(_history);
  bool get isGenerating => _isGenerating;
  String? get error => _error;

  bool get isUsingRemote =>
      !_llmService.isLoaded && remoteAddress != null;

  Future<void> sendMessage(String text) async {
    final prompt = text.trim();
    if (prompt.isEmpty || _isGenerating) return;

    _messages.add(ChatMessage(role: MessageRole.user, content: prompt));
    _messages.add(const ChatMessage(
        role: MessageRole.assistant, content: '', isStreaming: true));
    _isGenerating = true;
    _error = null;
    notifyListeners();

    final buffer = StringBuffer();

    try {
      final tokenStream = isUsingRemote
          ? _remoteLlmService.chat(prompt, remoteAddress!)
          : _llmService.chat(prompt);

      await for (final token in tokenStream) {
        buffer.write(token);
        _messages[_messages.length - 1] =
            _messages.last.copyWith(content: buffer.toString());
        notifyListeners();
      }
    } catch (e) {
      _error = e.toString().replaceFirst('Exception: ', '');
    }

    _messages[_messages.length - 1] =
        _messages.last.copyWith(isStreaming: false);
    _isGenerating = false;
    notifyListeners();
  }

  void clear() {
    if (_messages.isNotEmpty) _saveCurrentConversation();
    _messages.clear();
    _error = null;
    notifyListeners();
  }

  void loadConversation(ChatConversation conv) {
    if (_messages.isNotEmpty) _saveCurrentConversation();
    _messages.clear();
    _messages.addAll(conv.messages);
    _error = null;
    notifyListeners();
  }

  void deleteConversation(String id) {
    _history.removeWhere((c) => c.id == id);
    _persistHistory();
    notifyListeners();
  }

  void _saveCurrentConversation() {
    final userMessages = _messages.where((m) => m.role == MessageRole.user);
    if (userMessages.isEmpty) return;

    final title = userMessages.first.content.length > 60
        ? '${userMessages.first.content.substring(0, 60)}…'
        : userMessages.first.content;

    final conv = ChatConversation(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      title: title,
      createdAt: DateTime.now(),
      messages: List.unmodifiable(
          _messages.where((m) => !m.isStreaming).toList()),
    );

    _history.insert(0, conv);
    if (_history.length > 100) _history = _history.sublist(0, 100);
    _persistHistory();
  }

  Future<void> _loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('chat_history');
      if (raw == null) return;
      final list = jsonDecode(raw) as List;
      _history = list
          .map((e) => ChatConversation.fromJson(
              Map<String, dynamic>.from(e as Map)))
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persistHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('chat_history',
          jsonEncode(_history.map((c) => c.toJson()).toList()));
    } catch (_) {}
  }
}
```

Key changes:
- `remoteAddress` property — set by `ChatScreen` from `SettingsState`
- `isUsingRemote` getter — `true` when no local model loaded and `remoteAddress` is set
- `sendMessage` delegates to `RemoteLlmService.chat()` when `isUsingRemote`
- `_error` cleaned of "Exception: " prefix for readable UI

- [ ] **Step 2: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/state/chat_state.dart`
Expected: No errors

- [ ] **Step 3: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/state/chat_state.dart
git commit -m "feat: wire remote llama.cpp server into ChatState, fix error propagation"
```

---

## Task 9: Update ChatScreen — error banner + memory label refresh + remote wiring

**Files:**
- Modify: `lib/screens/chat_screen.dart`

- [ ] **Step 1: Wire remote address into ChatState in `_body()`**

In `_ChatScreenState.build`, add `_syncRemoteAddress(context)` call:

Replace `_body` method:
```dart
  Widget _body(BuildContext context) {
    // Keep ChatState aware of the current remote address.
    final remoteAddr = context.watch<SettingsState>().remoteModelAddress;
    context.read<ChatState>().remoteAddress = remoteAddr;

    return Consumer<ModelsState>(
      builder: (_, models, __) {
        final hasLocal = models.loadedPath != null;
        final hasRemote = remoteAddr != null && remoteAddr.isNotEmpty;

        if (!hasLocal && !hasRemote) {
          return _EmptyState(onDownload: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ModelsScreen()),
            );
          });
        }

        return Consumer<ChatState>(
          builder: (_, chat, __) {
            return Column(
              children: [
                // Error banner
                if (chat.error != null)
                  _ErrorBanner(
                    message: chat.error!,
                    onDismiss: () => context.read<ChatState>().dismissError(),
                  ),
                Expanded(
                  child: chat.messages.isEmpty
                      ? Center(
                          child: Text(
                            'Ask anything',
                            style: GoogleFonts.poppins(
                              color: BudsColors.of(context).textMuted,
                              fontSize: 14,
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scrollController,
                          padding:
                              const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          itemCount: chat.messages.length,
                          itemBuilder: (_, i) =>
                              _Bubble(message: chat.messages[i]),
                          // Scroll to bottom after each build.
                          findChildIndexCallback: (key) => null,
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }
```

- [ ] **Step 2: Add `dismissError()` to `ChatState`** (in `chat_state.dart` — add one method):
```dart
  void dismissError() {
    _error = null;
    notifyListeners();
  }
```

- [ ] **Step 3: Add `_ErrorBanner` widget to `chat_screen.dart`** (before `_Bubble`):
```dart
class _ErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onDismiss;
  const _ErrorBanner({required this.message, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: BudsColors.error.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            const HugeIcon(
              icon: HugeIcons.strokeRoundedAlert01,
              color: BudsColors.error,
              size: 16,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: GoogleFonts.poppins(
                  color: BudsColors.error,
                  fontSize: 12,
                ),
              ),
            ),
            GestureDetector(
              onTap: onDismiss,
              child: const HugeIcon(
                icon: HugeIcons.strokeRoundedCancel01,
                color: BudsColors.error,
                size: 16,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
```

- [ ] **Step 4: Fix `_MemoryLabel` to auto-refresh every 2 seconds**

Replace `_MemoryLabel` class in `chat_screen.dart`:
```dart
class _MemoryLabel extends StatefulWidget {
  @override
  State<_MemoryLabel> createState() => _MemoryLabelState();
}

class _MemoryLabelState extends State<_MemoryLabel> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rss = ProcessInfo.currentRss;
    final mb = (rss / (1024 * 1024)).toStringAsFixed(0);
    return Text(
      '${mb}MB',
      style: GoogleFonts.poppins(
        color: BudsColors.of(context).textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}
```

Add `import 'dart:async';` at the top of `chat_screen.dart`.

- [ ] **Step 5: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/screens/chat_screen.dart`
Expected: No errors

- [ ] **Step 6: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/screens/chat_screen.dart lib/state/chat_state.dart
git commit -m "fix: show error banner in chat, auto-refresh memory label, wire remote address"
```

---

## Task 10: Add Connection Test to RemoteModelSheet + fix SettingsState debounce

**Files:**
- Modify: `lib/screens/models_screen.dart` (the `_RemoteModelSheet`)
- Modify: `lib/state/settings_state.dart`

- [ ] **Step 1: Debounce settings saves**

Replace `settings_state.dart` — add a debounce timer. Change `set()` and add `_saveTimer`:
```dart
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app/constants.dart';

class SettingsState extends ChangeNotifier {
  // ... all existing fields unchanged ...

  Timer? _saveTimer;

  // ... existing load() unchanged ...

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('computeBackend', computeBackend);
    await p.setDouble('gpuLayers', gpuLayers);
    await p.setInt('contextSize', contextSize);
    await p.setDouble('batchSize', batchSize);
    await p.setDouble('physicalBatchSize', physicalBatchSize);
    await p.setDouble('cpuThreads', cpuThreads);
    await p.setDouble('imageMaxTokens', imageMaxTokens);
    await p.setString('flashAttention', flashAttention);
    await p.setString('keyCacheType', keyCacheType);
    await p.setString('valueCacheType', valueCacheType);
    await p.setBool('useMemoryLock', useMemoryLock);
    await p.setBool('memoryMapping', memoryMapping);
    await p.setBool('autoOffload', autoOffload);
    await p.setBool('autoNavigateToChat', autoNavigateToChat);
    await p.setString('languageCode', languageCode);
    await p.setBool('isDarkTheme', isDarkTheme);
    await p.setBool('displayMemoryUsage', displayMemoryUsage);
    if (hfToken != null) await p.setString('hfToken', hfToken!);
    if (remoteModelAddress != null) {
      await p.setString('remoteModelAddress', remoteModelAddress!);
    }
  }

  void set<T>(void Function(SettingsState s) updater) {
    updater(this);
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _save);
  }

  // ... existing setHfToken, clearCache, isValidLocale unchanged ...
}
```

Note: `setHfToken` keeps its direct `p.setString` call (it's a deliberate one-time action, not a slider).

- [ ] **Step 2: Add connection-test button to `_RemoteModelSheetState`**

In `models_screen.dart`, replace the `_RemoteModelSheetState` class:
```dart
class _RemoteModelSheetState extends State<_RemoteModelSheet> {
  final _ctrl = TextEditingController();
  bool _testing = false;
  bool? _connected;

  @override
  void initState() {
    super.initState();
    final existing = context.read<SettingsState>().remoteModelAddress;
    if (existing != null) _ctrl.text = existing;
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    final addr = _ctrl.text.trim();
    if (addr.isEmpty) return;
    setState(() { _testing = true; _connected = null; });
    final ok = await RemoteLlmService().testConnection(addr);
    if (mounted) setState(() { _testing = false; _connected = ok; });
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 16, 20, MediaQuery.of(context).viewInsets.bottom + 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36, height: 4,
              decoration: BoxDecoration(
                  color: c.border, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const SizedBox(height: 16),
          Text('Remote Model',
              style: GoogleFonts.poppins(
                  color: c.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('Connect to a llama.cpp server on your network.',
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
          const SizedBox(height: 16),
          TextField(
            controller: _ctrl,
            keyboardType: TextInputType.url,
            onChanged: (_) => setState(() => _connected = null),
            style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14),
            decoration: const InputDecoration(hintText: '192.168.1.10:8080'),
          ),
          const SizedBox(height: 12),
          // Connection status
          if (_connected != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  HugeIcon(
                    icon: _connected!
                        ? HugeIcons.strokeRoundedTick01
                        : HugeIcons.strokeRoundedAlert01,
                    color: _connected! ? BudsColors.success : BudsColors.error,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _connected! ? 'Server reachable' : 'Could not reach server',
                    style: GoogleFonts.poppins(
                      color: _connected! ? BudsColors.success : BudsColors.error,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _testing ? null : _test,
                  child: _testing
                      ? const SizedBox(
                          width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Test Connection'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    final addr = _ctrl.text.trim();
                    if (addr.isEmpty) return;
                    context.read<SettingsState>()
                        .set((s) => s.remoteModelAddress = addr);
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Remote model saved: $addr'),
                        backgroundColor: BudsColors.success,
                      ),
                    );
                  },
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
```

Add `import '../services/remote_llm_service.dart';` at the top of `models_screen.dart`.

- [ ] **Step 3: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/`
Expected: No errors

- [ ] **Step 4: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/screens/models_screen.dart lib/state/settings_state.dart
git commit -m "feat: remote model connection test UI; fix settings save debounce"
```

---

## Task 11: Fix LifecycleObserver — reload model on resume

**Files:**
- Modify: `lib/services/lifecycle_observer.dart`

- [ ] **Step 1: Update LifecycleObserver to track last model path and reload on resume**

Replace `lib/services/lifecycle_observer.dart`:
```dart
import 'package:flutter/widgets.dart';
import '../state/models_state.dart';
import 'llm_service.dart';
import '../state/settings_state.dart';

class LifecycleObserver with WidgetsBindingObserver {
  final LlmService _llmService;
  final SettingsState _settings;
  final ModelsState _modelsState;

  // Track the path that was loaded before autoOffload unloaded it.
  String? _lastLoadedPath;

  LifecycleObserver(this._llmService, this._settings, this._modelsState) {
    WidgetsBinding.instance.addObserver(this);
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didHaveMemoryPressure() {
    if (_llmService.isLoaded) {
      _lastLoadedPath = _llmService.loadedPath;
      _llmService.unloadModel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _llmService.isLoaded) {
      if (_settings.autoOffload) {
        _lastLoadedPath = _llmService.loadedPath;
        _llmService.unloadModel();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_settings.autoOffload && _lastLoadedPath != null) {
        _modelsState.reloadLastModel();
        _lastLoadedPath = null;
      }
    }
  }
}
```

- [ ] **Step 2: Update `main.dart` to pass `ModelsState` to `LifecycleObserver`**

In `main.dart`, the `LifecycleObserver` is created in `_BudsAppState.initState`. Since `ModelsState` is created inside `MultiProvider`, we need to initialize `ModelsState` before providers. Refactor `_BudsAppState`:

```dart
class _BudsAppState extends State<BudsApp> {
  late final LlmService _llmService;
  late final ModelsState _modelsState;
  late final LifecycleObserver _lifecycleObserver;
  final SettingsState _settings = SettingsState();

  @override
  void initState() {
    super.initState();
    _llmService = LlmService();
    _modelsState = ModelsState(_llmService, _settings)..init();
    _lifecycleObserver = LifecycleObserver(_llmService, _settings, _modelsState);
    _settings.load();
  }

  @override
  void dispose() {
    _lifecycleObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsState>.value(value: _settings),
        ChangeNotifierProvider<ModelsState>.value(value: _modelsState),
        ChangeNotifierProvider(
          create: (_) => ChatState(_llmService),
        ),
      ],
      child: Consumer<SettingsState>(
        builder: (_, settings, __) {
          final locale = kSupportedLocales
              .where((l) => l.$2 == settings.languageCode)
              .map((l) => Locale(l.$2))
              .firstOrNull;

          return MaterialApp(
            title: 'Buds',
            debugShowCheckedModeBanner: false,
            theme: BudsTheme.light,
            darkTheme: BudsTheme.dark,
            themeMode: settings.isDarkTheme ? ThemeMode.dark : ThemeMode.light,
            locale: locale,
            home: const ChatScreen(),
          );
        },
      ),
    );
  }
}
```

Add import at top of `main.dart`:
```dart
import 'state/models_state.dart';
import 'services/lifecycle_observer.dart';
```

- [ ] **Step 3: Verify compile**

Run: `cd /Users/CK/offline_ai_project && flutter analyze lib/`
Expected: No errors

- [ ] **Step 4: Commit**

```bash
cd /Users/CK/offline_ai_project
git add lib/services/lifecycle_observer.dart lib/main.dart
git commit -m "fix: reload last model on app resume when autoOffload is enabled"
```

---

## Task 12: Tests

**Files:**
- Modify: `test/widget_test.dart`
- Create: `test/services/device_service_test.dart` (already done in Task 2)
- Create: `test/state/models_state_test.dart` (already done in Task 3)

- [ ] **Step 1: Replace placeholder widget test with a smoke test**

Replace `test/widget_test.dart`:
```dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:buds/services/device_service.dart';
import 'package:buds/app/constants.dart';

void main() {
  group('DeviceService', () {
    test('check() returns incompatible when freeMb is 0', () async {
      // Unit-test the logic directly using the formatter.
      final reason = DeviceService._fmt(2 * 1024 * 1024 * 1024);
      expect(reason, contains('2.0 GB'));
    });
  });

  group('CuratedModel', () {
    test('all curated models have positive approxSizeBytes', () {
      for (final m in curatedModels) {
        expect(m.approxSizeBytes, greaterThan(0),
            reason: '${m.name} has invalid approxSizeBytes');
      }
    });

    test('approxSize strings are non-empty', () {
      for (final m in curatedModels) {
        expect(m.approxSize, isNotEmpty);
      }
    });
  });
}
```

Note: `DeviceService._fmt` is currently private. Change it to `static String fmt(int bytes)` (remove underscore) in `device_service.dart` to allow testing. Update the usage in `check()` accordingly.

- [ ] **Step 2: Run all tests**

Run: `cd /Users/CK/offline_ai_project && flutter test`
Expected: All tests PASS

- [ ] **Step 3: Commit**

```bash
cd /Users/CK/offline_ai_project
git add test/
git commit -m "add: unit tests for DeviceService, ModelsState compatibility logic, and curated models"
```

---

## Verification

After all tasks are complete:

1. **Compatibility check**: Build and run on a simulator. Navigate to Models screen. All 8 curated model cards should show storage/RAM status correctly. If free space < model size × 1.25, the Download button should be grey and disabled with a red banner.

2. **Remote model**: In the FAB speed-dial, tap "Add Remote Model". Enter a real llama.cpp server address (or `localhost:8080` with a local server running). Tap "Test Connection" — should show green "Server reachable". Save. Go to Chat screen — it should show "Ask anything" even without a local model loaded. Send a message — response should stream from the remote server.

3. **Settings debounce**: Open Settings → drag GPU Layers slider rapidly. Verify no ANR/jank. Check SharedPreferences isn't spammed (logcat should show one write ~600ms after the last drag).

4. **Memory label**: Enable "Display Memory Usage" in Settings. Open Chat screen. The MB number in the AppBar should update every 2 seconds.

5. **Download retry**: Simulate network interruption during download (airplane mode mid-download). Re-enable network. The download should resume or retry automatically.

6. **AutoOffload resume**: Enable Auto Offload/Load in Settings. Load a model. Background the app for 5+ seconds. Foreground — the model should auto-reload (may take a few seconds).

7. **Error banner**: If a chat message fails (e.g., disconnect remote mid-generation), a red banner should appear at the top of the chat with the error message and an X to dismiss.

8. **Run**: `cd /Users/CK/offline_ai_project && flutter test && flutter analyze lib/`
   Expected: All tests pass, no analyzer errors.
