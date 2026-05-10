import 'dart:convert';
import 'dart:io';

import 'bud_storage.dart';

class InferenceTelemetryService {
  static const _maxBytes = 512 * 1024;

  Future<void> record(Map<String, Object?> event) async {
    try {
      final dir = Directory('${(await BudStorage.budDir).path}/logs');
      await dir.create(recursive: true);
      final file = File('${dir.path}/inference_telemetry.jsonl');
      if (await file.exists() && await file.length() > _maxBytes) {
        await _rotate(file);
      }
      final enriched = <String, Object?>{
        'ts': DateTime.now().toIso8601String(),
        ...event,
      };
      await file.writeAsString('${jsonEncode(enriched)}\n',
          mode: FileMode.append, flush: false);
    } catch (_) {
      // Telemetry must never affect inference.
    }
  }

  Future<void> _rotate(File file) async {
    try {
      final lines = await file.readAsLines();
      final keep =
          lines.length <= 250 ? lines : lines.sublist(lines.length - 250);
      await file.writeAsString('${keep.join('\n')}\n');
    } catch (_) {
      try {
        await file.writeAsString('');
      } catch (_) {}
    }
  }
}
