import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app/constants.dart';

class SettingsState extends ChangeNotifier {
  // Model Initialization
  String computeBackend = 'auto'; // 'auto' | 'metal' | 'cpu'
  double gpuLayers = 33;
  int contextSize = 2048;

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

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    computeBackend = p.getString('computeBackend') ?? 'auto';
    gpuLayers = p.getDouble('gpuLayers') ?? 33;
    contextSize = p.getInt('contextSize') ?? 2048;
    batchSize = p.getDouble('batchSize') ?? 512;
    physicalBatchSize = p.getDouble('physicalBatchSize') ?? 512;
    cpuThreads = p.getDouble('cpuThreads') ?? 4;
    imageMaxTokens = p.getDouble('imageMaxTokens') ?? 512;
    flashAttention = p.getString('flashAttention') ?? 'auto';
    keyCacheType = p.getString('keyCacheType') ?? 'F16';
    valueCacheType = p.getString('valueCacheType') ?? 'F16';
    useMemoryLock = p.getBool('useMemoryLock') ?? false;
    memoryMapping = p.getBool('memoryMapping') ?? true;
    autoOffload = p.getBool('autoOffload') ?? false;
    autoNavigateToChat = p.getBool('autoNavigateToChat') ?? true;
    languageCode = p.getString('languageCode') ?? 'en';
    isDarkTheme = p.getBool('isDarkTheme') ?? true;
    displayMemoryUsage = p.getBool('displayMemoryUsage') ?? false;
    hfToken = p.getString('hfToken');
    remoteModelAddress = p.getString('remoteModelAddress');
    notifyListeners();
  }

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
    if (remoteModelAddress != null) await p.setString('remoteModelAddress', remoteModelAddress!);
  }

  void set<T>(void Function(SettingsState s) updater) {
    updater(this);
    notifyListeners();
    _save();
  }

  Future<void> setHfToken(String token) async {
    hfToken = token.trim().isEmpty ? null : token.trim();
    final p = await SharedPreferences.getInstance();
    if (hfToken != null) {
      await p.setString('hfToken', hfToken!);
    } else {
      await p.remove('hfToken');
    }
    notifyListeners();
  }

  Future<void> clearCache() async {
    final p = await SharedPreferences.getInstance();
    await p.remove('shortcuts_cache');
    notifyListeners();
  }

  // Validates that the locale code is in the supported list.
  bool get isValidLocale =>
      kSupportedLocales.any((l) => l.$2 == languageCode);
}
