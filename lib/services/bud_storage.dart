import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import '../app/constants.dart';

class BudStorage {
  // Use ApplicationSupport (private, not exposed in Files app).
  static Future<Directory> get budDir async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'Bud'));
    await dir.create(recursive: true);
    return dir;
  }

  static Future<File> get settingsFile async {
    final dir = await budDir;
    return File(p.join(dir.path, 'settings.json'));
  }

  static Future<File> get chatHistoryFile async {
    final dir = await budDir;
    return File(p.join(dir.path, 'chat_history.json'));
  }

  static Future<File> get activeSessionFile async {
    final dir = await budDir;
    return File(p.join(dir.path, 'active_session.json'));
  }

  // Sanitize model name so it cannot escape the base directory.
  static String _safe(String name) =>
      name.replaceAll(RegExp(r'[^\w\-]'), '_').replaceAll(RegExp(r'_+'), '_');

  // Resolve and validate a path stays inside [base].
  static bool _isPathSafe(String base, String target) {
    final resolved = p.normalize(target);
    return resolved.startsWith(p.normalize(base));
  }

  static Future<Directory> modelDir(String modelName) async {
    final base = await budDir;
    final safe = _safe(modelName);
    if (safe.isEmpty) throw ArgumentError('Invalid model name: $modelName');
    final dir = Directory(p.join(base.path, safe));
    if (!_isPathSafe(base.path, dir.path)) {
      throw ArgumentError('Path traversal detected for: $modelName');
    }
    await dir.create(recursive: true);
    return dir;
  }

  static Future<String> modelFilePath(String modelName, String filename) async {
    final dir = await modelDir(modelName);
    // Validate filename too
    final safeFilename = p.basename(filename);
    final fullPath = p.join(dir.path, safeFilename);
    if (!_isPathSafe(dir.path, fullPath)) {
      throw ArgumentError('Invalid filename: $filename');
    }
    return fullPath;
  }

  static Future<String?> findModel(String filename) async {
    final base = await budDir;
    final safeFilename = p.basename(filename);
    for (final entity in base.listSync(recursive: true).whereType<File>()) {
      if (entity.path.endsWith(safeFilename)) return entity.path;
    }
    return null;
  }

  static Future<void> _writeAllowlist() async {
    final base = await budDir;
    final file = File(p.join(base.path, 'model_allowlist.json'));
    if (await file.exists()) return;
    final models = curatedModels
        .map((m) => {
              'name': m.name,
              'hfRepoId': m.hfRepoId,
              'tagline': m.tagline,
              'approxSize': m.approxSize,
              'approxSizeBytes': m.approxSizeBytes,
              'format': 'GGUF',
              'quantization': 'Q4_K_M',
            })
        .toList();
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert({'models': models}),
    );
  }

  // Migrate models from the old Documents/models directory.
  static Future<void> _migrateOldModels() async {
    final docs = await getApplicationDocumentsDirectory();
    final oldDir = Directory(p.join(docs.path, 'models'));
    if (!await oldDir.exists()) return;

    final ggufFiles = oldDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.gguf'));

    for (final file in ggufFiles) {
      final filename = p.basename(file.path);
      final baseName = filename
          .replaceAll('.gguf', '')
          .replaceAll(RegExp(r'[-_]Q\d.*$'), '');
      final dest = await modelDir(baseName);
      final newPath = p.join(dest.path, filename);
      if (!File(newPath).existsSync()) {
        await file.rename(newPath);
      }
    }
  }

  // Migrate data from Documents/Bud to ApplicationSupport/Bud (one-time migration).
  static Future<void> _migrateFromDocuments() async {
    final docs = await getApplicationDocumentsDirectory();
    final oldBud = Directory(p.join(docs.path, 'Bud'));
    if (!await oldBud.exists()) return;

    final support = await getApplicationSupportDirectory();
    final newBud = Directory(p.join(support.path, 'Bud'));

    // Move files not already present in the new location
    for (final entity in oldBud.listSync(recursive: true)) {
      if (entity is File) {
        final rel = p.relative(entity.path, from: oldBud.path);
        final dest = File(p.join(newBud.path, rel));
        if (!await dest.exists()) {
          await dest.parent.create(recursive: true);
          await entity.copy(dest.path);
        }
      }
    }

    // Remove old directory after migration
    try { await oldBud.delete(recursive: true); } catch (_) {}
  }

  static Future<void> init() async {
    await _migrateFromDocuments();
    await budDir;
    await _writeAllowlist();
    await _migrateOldModels();
    for (final m in curatedModels) {
      await modelDir(m.name);
    }
  }
}
