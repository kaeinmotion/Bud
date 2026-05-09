import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../app/constants.dart';
import '../models/model_config.dart';
import '../services/bud_storage.dart';
import '../services/device_service.dart';

class SettingsState extends ChangeNotifier {
  // Model Initialization — safe defaults; overridden by device auto-config on first install
  String computeBackend = Platform.isIOS ? 'metal' : 'auto';
  double gpuLayers = 33;
  int contextSize = 512;

  // Advanced
  double batchSize = 512;
  double physicalBatchSize = 512;
  double cpuThreads = 4;
  double imageMaxTokens = 512;
  String flashAttention = 'auto'; // 'auto' | 'on' | 'off'
  String keyCacheType = 'F16';
  String valueCacheType = 'F16';

  // Memory
  bool useMemoryLock = false;
  bool memoryMapping = true;

  // Model Loading
  bool autoOffload = false;
  bool autoNavigateToChat = true;

  // App
  String languageCode = 'en';
  bool isDarkTheme = true;
  bool displayMemoryUsage = false;

  // API
  String? hfToken;

  // Remote model
  String? remoteModelAddress;
  int remoteModelTimeoutSecs = 60;

  // Generation defaults (per-bud overrides these)
  double defaultTopP = 0.95;
  int defaultTopK = 40;
  double defaultRepeatPenalty = 1.1;
  double defaultMinP = 0.05;

  // Persona
  String globalSystemPrompt = '';

  // App behavior
  bool autoClearChat = false;
  bool hapticFeedback = true;
  double fontSize = 14.0;
  bool showTokensPerSec = false;

  Future<void> load() async {
    try {
      final file = await BudStorage.settingsFile;
      if (!await file.exists()) {
        // First install — auto-configure from device hardware, then check SharedPreferences migration.
        await _applyOptimalSettings();
        await _migrateFromSharedPreferences();
        notifyListeners();
        return;
      }
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      computeBackend     = j['computeBackend']     as String? ?? (Platform.isIOS ? 'metal' : 'auto');
      gpuLayers          = (j['gpuLayers']          as num?)?.toDouble() ?? 33;
      contextSize        = (j['contextSize']        as num?)?.toInt()    ?? 512;
      batchSize          = (j['batchSize']          as num?)?.toDouble() ?? 512;
      physicalBatchSize  = (j['physicalBatchSize']  as num?)?.toDouble() ?? 512;
      cpuThreads         = (j['cpuThreads']         as num?)?.toDouble() ?? 4;
      imageMaxTokens     = (j['imageMaxTokens']     as num?)?.toDouble() ?? 512;
      flashAttention     = j['flashAttention']     as String? ?? 'auto';
      keyCacheType       = j['keyCacheType']       as String? ?? 'F16';
      valueCacheType     = j['valueCacheType']     as String? ?? 'F16';
      useMemoryLock      = j['useMemoryLock']      as bool?   ?? false;
      memoryMapping      = j['memoryMapping']      as bool?   ?? true;
      autoOffload        = j['autoOffload']        as bool?   ?? false;
      autoNavigateToChat = j['autoNavigateToChat'] as bool?   ?? true;
      languageCode       = j['languageCode']       as String? ?? 'en';
      isDarkTheme        = j['isDarkTheme']        as bool?   ?? true;
      displayMemoryUsage = j['displayMemoryUsage'] as bool?   ?? false;
      hfToken            = j['hfToken']            as String?;
      remoteModelAddress          = j['remoteModelAddress']          as String?;
      remoteModelTimeoutSecs      = (j['remoteModelTimeoutSecs']      as num?)?.toInt()    ?? 60;
      defaultTopP                 = (j['defaultTopP']                 as num?)?.toDouble() ?? 0.95;
      defaultTopK                 = (j['defaultTopK']                 as num?)?.toInt()    ?? 40;
      defaultRepeatPenalty        = (j['defaultRepeatPenalty']        as num?)?.toDouble() ?? 1.1;
      defaultMinP                 = (j['defaultMinP']                 as num?)?.toDouble() ?? 0.05;
      globalSystemPrompt          = j['globalSystemPrompt']           as String? ?? '';
      autoClearChat               = j['autoClearChat']                as bool?   ?? false;
      hapticFeedback              = j['hapticFeedback']               as bool?   ?? true;
      fontSize                    = (j['fontSize']                    as num?)?.toDouble() ?? 14.0;
      showTokensPerSec            = j['showTokensPerSec']             as bool?   ?? false;
    } catch (_) {}
    notifyListeners();
  }

  /// Applies hardware-optimal settings for this specific device.
  /// Called on first install so every device gets appropriate defaults
  /// without the user having to configure anything.
  Future<void> _applyOptimalSettings() async {
    try {
      final optimal = await DeviceService().getOptimalSettings();
      computeBackend = optimal.computeBackend;
      gpuLayers      = optimal.gpuLayers.toDouble();
      contextSize    = optimal.contextSize;
      cpuThreads     = optimal.cpuThreads.toDouble();
    } catch (_) {
      // Keep safe field defaults if device query fails.
    }
  }

  /// Resets settings to device-optimal values. User-callable from Settings screen.
  Future<void> resetToOptimal() async {
    await _applyOptimalSettings();
    notifyListeners();
    await _save();
  }

  /// Wipes ALL app data: models, chat history, settings, SharedPreferences.
  /// The caller is responsible for unloading any active model before calling this.
  Future<void> resetAll() async {
    // 1. Delete the entire Bud data directory (models + installed buds + settings).
    try {
      final dir = await BudStorage.budDir;
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}

    // 2. Delete the SQLite conversation database (stored outside BudStorage).
    try {
      final dbDir = await getDatabasesPath();
      for (final suffix in ['', '-wal', '-shm']) {
        final f = File(p.join(dbDir, 'bud_conversations.db$suffix'));
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}

    // 3. Clear all SharedPreferences.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
    } catch (_) {}

    // 4. Re-initialize defaults and re-create directory structure.
    await _applyOptimalSettings();
    await _save();
    notifyListeners();
  }

  Future<void> _migrateFromSharedPreferences() async {
    try {
      final p = await SharedPreferences.getInstance();
      computeBackend     = p.getString('computeBackend')     ?? computeBackend;
      gpuLayers          = p.getDouble('gpuLayers')          ?? gpuLayers;
      contextSize        = p.getInt('contextSize')           ?? contextSize;
      batchSize          = p.getDouble('batchSize')          ?? 512;
      physicalBatchSize  = p.getDouble('physicalBatchSize')  ?? 512;
      cpuThreads         = p.getDouble('cpuThreads')         ?? 4;
      imageMaxTokens     = p.getDouble('imageMaxTokens')     ?? 512;
      flashAttention     = p.getString('flashAttention')     ?? 'auto';
      keyCacheType       = p.getString('keyCacheType')       ?? 'F16';
      valueCacheType     = p.getString('valueCacheType')     ?? 'F16';
      useMemoryLock      = p.getBool('useMemoryLock')        ?? false;
      memoryMapping      = p.getBool('memoryMapping')        ?? true;
      autoOffload        = p.getBool('autoOffload')          ?? false;
      autoNavigateToChat = p.getBool('autoNavigateToChat')   ?? true;
      languageCode       = p.getString('languageCode')       ?? 'en';
      isDarkTheme        = p.getBool('isDarkTheme')          ?? true;
      displayMemoryUsage = p.getBool('displayMemoryUsage')   ?? false;
      hfToken            = p.getString('hfToken');
      remoteModelAddress     = p.getString('remoteModelAddress');
      remoteModelTimeoutSecs = p.getInt('remoteModelTimeoutSecs')    ?? 60;
      defaultTopP            = p.getDouble('defaultTopP')            ?? 0.95;
      defaultTopK            = p.getInt('defaultTopK')               ?? 40;
      defaultRepeatPenalty   = p.getDouble('defaultRepeatPenalty')   ?? 1.1;
      defaultMinP            = p.getDouble('defaultMinP')            ?? 0.05;
      globalSystemPrompt     = p.getString('globalSystemPrompt')     ?? '';
      autoClearChat          = p.getBool('autoClearChat')            ?? false;
      hapticFeedback         = p.getBool('hapticFeedback')           ?? true;
      fontSize               = p.getDouble('fontSize')               ?? 14.0;
      showTokensPerSec       = p.getBool('showTokensPerSec')         ?? false;
      await _save();
    } catch (_) {}
  }

  Timer? _saveTimer;

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _save);
  }

  Future<void> _save() async {
    try {
      final file = await BudStorage.settingsFile;
      final j = <String, dynamic>{
        'computeBackend':     computeBackend,
        'gpuLayers':          gpuLayers,
        'contextSize':        contextSize,
        'batchSize':          batchSize,
        'physicalBatchSize':  physicalBatchSize,
        'cpuThreads':         cpuThreads,
        'imageMaxTokens':     imageMaxTokens,
        'flashAttention':     flashAttention,
        'keyCacheType':       keyCacheType,
        'valueCacheType':     valueCacheType,
        'useMemoryLock':      useMemoryLock,
        'memoryMapping':      memoryMapping,
        'autoOffload':        autoOffload,
        'autoNavigateToChat': autoNavigateToChat,
        'languageCode':       languageCode,
        'isDarkTheme':        isDarkTheme,
        'displayMemoryUsage': displayMemoryUsage,
        'hfToken':            hfToken,
        'remoteModelAddress':     remoteModelAddress,
        'remoteModelTimeoutSecs': remoteModelTimeoutSecs,
        'defaultTopP':            defaultTopP,
        'defaultTopK':            defaultTopK,
        'defaultRepeatPenalty':   defaultRepeatPenalty,
        'defaultMinP':            defaultMinP,
        'globalSystemPrompt':     globalSystemPrompt,
        'autoClearChat':          autoClearChat,
        'hapticFeedback':         hapticFeedback,
        'fontSize':               fontSize,
        'showTokensPerSec':       showTokensPerSec,
      };
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(j));
    } catch (_) {}
  }

  void set<T>(void Function(SettingsState s) updater) {
    updater(this);
    notifyListeners();
    _scheduleSave();
  }

  Future<void> setHfToken(String token) async {
    hfToken = token.trim().isEmpty ? null : token.trim();
    notifyListeners();
    await _save();
  }

  /// Applies a model-specific config to all inference fields.
  /// Does NOT schedule a save — caller decides when to persist.
  void applyModelConfig(ModelConfig config) {
    computeBackend    = config.computeBackend;
    gpuLayers         = config.gpuLayers.toDouble();
    contextSize       = config.contextSize;
    cpuThreads        = config.cpuThreads.toDouble();
    batchSize         = config.batchSize.toDouble();
    physicalBatchSize = config.physicalBatchSize.toDouble();
    flashAttention    = config.flashAttention;
    keyCacheType      = config.keyCacheType;
    valueCacheType    = config.valueCacheType;
    useMemoryLock     = config.useMemoryLock;
    memoryMapping     = config.memoryMapping;
    notifyListeners();
  }

  Future<void> save() => _save();

  Future<void> clearCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('kv_bytes_per_token');
    } catch (_) {}
    try {
      final dir = Directory('${(await BudStorage.budDir).path}/model_configs');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  bool get isValidLocale =>
      kSupportedLocales.any((l) => l.$2 == languageCode);
}
