import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../app/bud_catalog.dart';
import '../models/bud_persona.dart';

class BudRepository {
  static const _installedFile = 'installed_buds.json';
  static const _activeKey    = 'active_bud_id';

  static const _selectColumns =
      'id,name,icon_key,tagline,description,system_prompt,'
      'category,accent_color_value,temperature,max_response_tokens';

  // ── Directory ────────────────────────────────────────────────────────────────

  static Future<Directory> get _dir async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'Bud'));
    await dir.create(recursive: true);
    return dir;
  }

  static Future<File> _file(String name) async {
    final dir = await _dir;
    return File(p.join(dir.path, name));
  }

  // ── Device ID ────────────────────────────────────────────────────────────────

  static Future<String> getOrCreateDeviceId() async {
    final f = await _file('device_id.txt');
    if (await f.exists()) {
      final v = (await f.readAsString()).trim();
      if (v.isNotEmpty) return v;
    }
    // Generate a simple unique ID based on timestamp + random
    final id = 'dev_${DateTime.now().millisecondsSinceEpoch}';
    await f.writeAsString(id);
    return id;
  }

  // ── Catalog (always from Supabase, never cached to disk) ─────────────────────

  /// Fetches the catalog from Supabase with retry. Returns null on failure.
  /// Nothing is written to disk — the catalog lives in memory only.
  static Future<List<BudPersona>?> fetchCatalog() async {
    const delaysMs = [0, 800, 2400];
    for (int i = 0; i < delaysMs.length; i++) {
      if (delaysMs[i] > 0) {
        await Future.delayed(Duration(milliseconds: delaysMs[i]));
      }
      try {
        final rows = await Supabase.instance.client
            .from('buds')
            .select(_selectColumns)
            .order('category')
            .order('name')
            .timeout(const Duration(seconds: 8)) as List<dynamic>;
        final localIndex = {
          for (final b in [...budCatalog, theBud]) b.id: b,
        };
        return rows
            .cast<Map<String, dynamic>>()
            .map((row) {
              final bud = BudPersona.fromJson(row);
              final local = localIndex[bud.id];
              // Local system_prompt is authoritative — DB stores metadata only.
              return local != null ? bud.copyWith(systemPrompt: local.systemPrompt) : bud;
            })
            .toList();
      } catch (_) {
        if (i == delaysMs.length - 1) { return null; }
      }
    }
    return null;
  }

  // ── Publish a user-created bud to the marketplace ────────────────────────────

  static Future<void> publishBud(BudPersona bud) async {
    try {
      await Supabase.instance.client.from('buds').upsert({
        'id': bud.id,
        'name': bud.name,
        'icon_key': bud.iconKey,
        'tagline': bud.tagline,
        'description': bud.description,
        'system_prompt': bud.systemPrompt,
        'category': bud.category,
        'accent_color_value': bud.accentColorValue,
        'temperature': bud.temperature,
        'max_response_tokens': bud.maxResponseTokens,
        'is_published': true,
      }).timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  // ── Report a bud to the shared database ─────────────────────────────────────

  static Future<void> reportBud(String budId, String reason) async {
    try {
      final deviceId = await getOrCreateDeviceId();
      await Supabase.instance.client.from('bud_reports').insert({
        'bud_id': budId,
        'reason': reason,
        'reporter_device_id': deviceId,
      }).timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  // ── Installed buds (explicit user choice — saved to disk) ────────────────────

  static Future<Map<String, BudPersona>> loadInstalledBuds() async {
    try {
      final f = await _file(_installedFile);
      if (!await f.exists()) return {};
      final map = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return map.map(
        (id, raw) =>
            MapEntry(id, BudPersona.fromJson(raw as Map<String, dynamic>)),
      );
    } catch (_) {
      return {};
    }
  }

  static Future<void> installBud(BudPersona bud) async {
    final installed = await loadInstalledBuds();
    installed[bud.id] = bud;
    await _writeInstalled(installed);
  }

  static Future<void> uninstallBud(String id) async {
    final installed = await loadInstalledBuds();
    installed.remove(id);
    await _writeInstalled(installed);
  }

  static Future<void> _writeInstalled(Map<String, BudPersona> buds) async {
    final f = await _file(_installedFile);
    await f.writeAsString(
      jsonEncode(buds.map((id, b) => MapEntry(id, b.toLocalJson()))),
    );
  }

  // ── Active bud preference ────────────────────────────────────────────────────

  static Future<String?> getActiveBudId() async {
    try {
      final f = await _file('$_activeKey.txt');
      if (!await f.exists()) return null;
      final v = (await f.readAsString()).trim();
      return v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setActiveBudId(String? id) async {
    final f = await _file('$_activeKey.txt');
    await f.writeAsString(id ?? '');
  }

  // ── Migration: old id-only buds.json -> installed_buds.json ─────────────────
  // The old format only stored IDs, not full BudPersona data, so we can't
  // restore it without the catalog. We drop those IDs — users re-add buds.
  static Future<void> migrateIfNeeded(List<BudPersona> installed) async {
    final newFile = await _file(_installedFile);
    if (await newFile.exists()) return;

    try {
      final oldFile = await _file('buds.json');
      if (!await oldFile.exists()) return;
      final json =
          jsonDecode(await oldFile.readAsString()) as Map<String, dynamic>;
      final activeId = json['activeBudId'] as String?;
      if (activeId != null) await setActiveBudId(activeId);
      // Can't restore full BudPersona from id-only format without catalog.
      // Write an empty installed file so migration doesn't run again.
      await _writeInstalled({});
    } catch (_) {}
  }
}
