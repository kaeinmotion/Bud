import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app/bud_catalog.dart';
import '../models/bud_persona.dart';
import '../services/bud_storage.dart';

class BudsState extends ChangeNotifier {
  List<String> _installedIds = [];
  String? _activeBudId;

  List<BudPersona> get installed =>
      budCatalog.where((b) => _installedIds.contains(b.id)).toList();

  BudPersona? get activeBud =>
      _activeBudId == null ? null : BudPersona.fromId(_activeBudId!, budCatalog);

  bool isInstalled(String id) => _installedIds.contains(id);
  bool isActive(String id) => _activeBudId == id;

  Future<void> load() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        _installedIds = List<String>.from(json['installed'] as List? ?? []);
        _activeBudId = json['activeBudId'] as String?;
      } else {
        // Migrate from SharedPreferences if present.
        final prefs = await SharedPreferences.getInstance();
        _installedIds = prefs.getStringList('bud_installed_ids') ?? [];
        _activeBudId = prefs.getString('bud_active_bud_id');
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> install(String id) async {
    if (_installedIds.contains(id)) return;
    _installedIds.add(id);
    await _save();
    notifyListeners();
  }

  Future<void> uninstall(String id) async {
    _installedIds.remove(id);
    if (_activeBudId == id) _activeBudId = null;
    await _save();
    notifyListeners();
  }

  Future<void> setActive(String? id) async {
    _activeBudId = id;
    await _save();
    notifyListeners();
  }

  Future<void> toggleActive(String id) async {
    _activeBudId = _activeBudId == id ? null : id;
    await _save();
    notifyListeners();
  }

  Future<File> _file() async {
    final dir = await BudStorage.budDir;
    return File('${dir.path}/buds.json');
  }

  Future<void> _save() async {
    try {
      final file = await _file();
      await file.writeAsString(jsonEncode({
        'installed': _installedIds,
        'activeBudId': _activeBudId,
      }));
    } catch (_) {}
  }
}
