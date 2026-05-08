import 'package:flutter/foundation.dart';
import '../app/bud_catalog.dart';
import '../models/bud_persona.dart';
import '../services/bud_repository.dart';

class BudsState extends ChangeNotifier {
  List<BudPersona> _catalog = [];
  Map<String, BudPersona> _installed = {};
  String? _activeBudId;
  bool _isLoadingCatalog = false;

  bool get isLoadingCatalog => _isLoadingCatalog;
  List<BudPersona> get installed => _installed.values.toList();

  BudPersona? get activeBud =>
      _activeBudId == null ? null : _installed[_activeBudId];

  /// The Bud is always available in the catalog regardless of network state.
  List<BudPersona> get catalog => [
        theBud,
        ..._catalog.where((b) => b.id != theBud.id),
      ];

  /// True when the catalog is populated from installed buds (offline fallback)
  /// rather than from a live Supabase fetch.
  bool get isOfflineCatalog =>
      _catalog.isEmpty || _catalog.every((b) => _installed.containsKey(b.id));

  bool isInstalled(String id) => _installed.containsKey(id);
  bool isActive(String id) => _activeBudId == id;

  // ── Startup ──────────────────────────────────────────────────────────────────

  Future<void> load() async {
    // Installed buds and active selection from disk — instant, always available.
    _installed = await BudRepository.loadInstalledBuds();
    _activeBudId = await BudRepository.getActiveBudId();

    // Catalog: try Supabase, fall back to in-memory hard-coded list.
    // Nothing is written to disk here — catalog is ephemeral.
    _isLoadingCatalog = true;
    notifyListeners();

    final live = await BudRepository.fetchCatalog();
    if (live != null) {
      _catalog = live;
    } else {
      // Offline: installed buds + full local fallback catalog so the app is
      // never empty on first launch without network.
      final installed = _installed.values.toList();
      final fallbackIds = installed.map((b) => b.id).toSet();
      _catalog = [
        ...installed,
        ...budCatalog.where((b) => !fallbackIds.contains(b.id)),
      ];
    }

    await BudRepository.migrateIfNeeded(_installed.values.toList());
    _installed = await BudRepository.loadInstalledBuds();

    _isLoadingCatalog = false;
    notifyListeners();
  }

  // ── Install / uninstall (explicit user action — writes to disk) ──────────────

  Future<void> install(String id) async {
    if (_installed.containsKey(id)) return;
    final bud = _catalog.where((b) => b.id == id).firstOrNull;
    if (bud == null) return;
    _installed[id] = bud;
    await BudRepository.installBud(bud);
    notifyListeners();
  }

  Future<void> uninstall(String id) async {
    _installed.remove(id);
    if (_activeBudId == id) {
      _activeBudId = null;
      await BudRepository.setActiveBudId(null);
    }
    await BudRepository.uninstallBud(id);
    notifyListeners();
  }

  // ── Create locally (no auto-publish) ────────────────────────────────────────

  Future<void> createBud(BudPersona bud) async {
    _installed[bud.id] = bud;
    if (_catalog.isNotEmpty) _catalog = [..._catalog, bud];
    await BudRepository.installBud(bud);
    await setActive(bud.id);
    notifyListeners();
  }

  // ── Publish to community marketplace (explicit user action) ──────────────────

  Future<void> publishToMarket(BudPersona bud) async {
    await BudRepository.publishBud(bud);
  }

  // ── Active selection ─────────────────────────────────────────────────────────

  Future<void> setActive(String? id) async {
    _activeBudId = id;
    await BudRepository.setActiveBudId(id);
    notifyListeners();
  }

  Future<void> toggleActive(String id) async {
    await setActive(_activeBudId == id ? null : id);
  }

  // ── Edit ─────────────────────────────────────────────────────────────────────

  Future<void> updateBud(BudPersona bud) async {
    _installed[bud.id] = bud;
    _catalog = _catalog.map((b) => b.id == bud.id ? bud : b).toList();
    await BudRepository.installBud(bud);
    notifyListeners();
  }
}
