import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../app/constants.dart';

class BudStorage {
  static Future<Directory> get budDir async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/Bud');
    await dir.create(recursive: true);
    return dir;
  }

  static String _safe(String name) =>
      name.replaceAll(RegExp(r'[^\w\-]'), '_').replaceAll(RegExp(r'_+'), '_');

  static Future<Directory> modelDir(String modelName) async {
    final base = await budDir;
    final dir = Directory('${base.path}/${_safe(modelName)}');
    await dir.create(recursive: true);
    return dir;
  }

  static Future<String> modelFilePath(String modelName, String filename) async {
    final dir = await modelDir(modelName);
    return '${dir.path}/$filename';
  }

  static Future<String?> findModel(String filename) async {
    final base = await budDir;
    for (final entity in base.listSync(recursive: true).whereType<File>()) {
      if (entity.path.endsWith(filename)) return entity.path;
    }
    return null;
  }

  static Future<void> _writeAllowlist() async {
    final base = await budDir;
    final file = File('${base.path}/model_allowlist.json');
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

  static Future<void> _migrateOldModels() async {
    final docs = await getApplicationDocumentsDirectory();
    final oldDir = Directory('${docs.path}/models');
    if (!await oldDir.exists()) return;

    final ggufFiles = oldDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.gguf'));

    for (final file in ggufFiles) {
      final filename = file.uri.pathSegments.last;
      final baseName = filename
          .replaceAll('.gguf', '')
          .replaceAll(RegExp(r'[-_]Q\d.*$'), '');
      final dest = await modelDir(baseName);
      final newPath = '${dest.path}/$filename';
      if (!File(newPath).existsSync()) {
        await file.rename(newPath);
      }
    }
  }

  static Future<void> init() async {
    await budDir;
    await _writeAllowlist();
    await _migrateOldModels();
    for (final m in curatedModels) {
      await modelDir(m.name);
    }
  }
}
