import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../app/colors.dart';
import '../app/constants.dart';
import '../models/hf_model.dart';
import '../models/local_model.dart';
import '../services/device_service.dart';
import '../services/hf_api_service.dart';
import '../services/remote_llm_service.dart';
import '../state/models_state.dart';
import '../state/settings_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/bud_toast.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import 'chat_screen.dart';

enum _ModelFilter { huggingFace, downloaded }

enum _CategoryFilter { all, chat, code }

// Extract the real HuggingFace author from a repo ID like "author/model-name".
String _hfAuthor(String hfRepoId) {
  final parts = hfRepoId.split('/');
  return parts.length > 1 ? parts.first : 'HuggingFace';
}

_CategoryFilter _categoryOf(CuratedModel m) {
  final name = m.name.toLowerCase();
  final tag = m.tagline.toLowerCase();
  if (tag.contains('code') || tag.contains('vision') || name.contains('phi') || name.contains('vlm')) {
    return _CategoryFilter.code;
  }
  return _CategoryFilter.chat;
}

String _sizeLabel(int bytes) {
  if (bytes <= 1073741824) return 'Compact · ≤1 GB';
  if (bytes <= 2147483648) return 'Medium · 1–2 GB';
  return 'Large · 2+ GB';
}

class _CuratedCardState {
  final bool isDownloaded;
  final bool isActive;
  final bool isDownloading;
  final double? downloadFraction;
  final String? downloadPct;
  final DeviceCompat compat;
  final String? storageReason;
  final bool tooLargeForRam;

  const _CuratedCardState({
    required this.isDownloaded,
    required this.isActive,
    required this.isDownloading,
    required this.downloadFraction,
    required this.downloadPct,
    required this.compat,
    required this.storageReason,
    required this.tooLargeForRam,
  });

  @override
  bool operator ==(Object other) =>
      other is _CuratedCardState &&
      isDownloaded == other.isDownloaded &&
      isActive == other.isActive &&
      isDownloading == other.isDownloading &&
      downloadFraction == other.downloadFraction &&
      downloadPct == other.downloadPct &&
      compat.canDownload == other.compat.canDownload &&
      compat.isRiskyForRam == other.compat.isRiskyForRam &&
      compat.tooLargeForRam == other.compat.tooLargeForRam &&
      compat.hasStorage == other.compat.hasStorage &&
      storageReason == other.storageReason &&
      tooLargeForRam == other.tooLargeForRam;

  @override
  int get hashCode => Object.hash(
      isDownloaded, isActive, isDownloading, downloadFraction, downloadPct, tooLargeForRam);
}

class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key});

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  _ModelFilter _filter = _ModelFilter.huggingFace;
  _CategoryFilter _category = _CategoryFilter.all;
  bool _groupByType = false;
  bool _fabOpen = false;

  @override
  Widget build(BuildContext context) {
    return GradientScaffold(
      appBar: _buildAppBar(),
      drawer: const AppDrawer(active: DrawerItem.models),
      body: Stack(
        children: [
          // Main content
          _filter == _ModelFilter.downloaded
              ? _DownloadedList(groupByType: _groupByType)
              : _CuratedList(groupByType: _groupByType, category: _category),

          // Blur overlay — always in tree so FAB key is stable; hidden when closed
          IgnorePointer(
            ignoring: !_fabOpen,
            child: AnimatedOpacity(
              opacity: _fabOpen ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 200),
              child: GestureDetector(
                onTap: () => setState(() => _fabOpen = false),
                behavior: HitTestBehavior.opaque,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.45),
                  ),
                ),
              ),
            ),
          ),

          // FAB — stable key preserves AnimationController state
          Positioned(
            right: 16,
            bottom: 28,
            child: _FAB(
              key: const ValueKey('models_fab'),
              isOpen: _fabOpen,
              onToggle: () {
                HapticFeedback.lightImpact();
                setState(() => _fabOpen = !_fabOpen);
              },
              onClose: () => setState(() => _fabOpen = false),
            ),
          ),
        ],
      ),
    );
  }

  AppBar _buildAppBar() => AppBar(
        leading: Builder(
          builder: (ctx) => IconButton(
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedMenu01,
              color: BudsColors.of(ctx).textPrimary,
              size: 24,
            ),
            onPressed: () => Scaffold.of(ctx).openDrawer(),
          ),
        ),
        title: Text('Models',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
        actions: [
          Builder(
            builder: (ctx) => IconButton(
              icon: HugeIcon(
                icon: HugeIcons.strokeRoundedFilterHorizontal,
                color: BudsColors.of(ctx).textPrimary,
                size: 24,
              ),
              onPressed: _showFilter,
            ),
          ),
          const SizedBox(width: 8),
        ],
      );

  void _showFilter() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useSafeArea: false,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.35,
        maxChildSize: 1.0,
        expand: false,
        builder: (ctx, scrollCtrl) => StatefulBuilder(
          builder: (ctx2, setLocal) {
            final c = BudsColors.of(ctx2);
            return Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.of(ctx2).padding.bottom + 24),
              child: SingleChildScrollView(
                controller: scrollCtrl,
                child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Container(
                      width: 32, height: 4,
                      decoration: BoxDecoration(
                          color: c.border,
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                ),
                // Source
                Text('Source',
                    style: GoogleFonts.poppins(
                        color: c.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.8)),
                const SizedBox(height: 10),
                Column(
                  children: [
                    _FilterChip(
                      label: 'Browse',
                      icon: HugeIcons.strokeRoundedSearch01,
                      selected: _filter == _ModelFilter.huggingFace,
                      onTap: () {
                        setLocal(() {});
                        setState(() => _filter = _ModelFilter.huggingFace);
                      },
                    ),
                    const SizedBox(height: 8),
                    _FilterChip(
                      label: 'Downloaded',
                      icon: HugeIcons.strokeRoundedHardDrive,
                      selected: _filter == _ModelFilter.downloaded,
                      onTap: () {
                        setLocal(() {});
                        setState(() => _filter = _ModelFilter.downloaded);
                      },
                    ),
                  ],
                ),
                if (_filter == _ModelFilter.huggingFace) ...[
                  const SizedBox(height: 18),
                  Text('Category',
                      style: GoogleFonts.poppins(
                          color: c.textMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.8)),
                  const SizedBox(height: 10),
                  Column(
                    children: [
                      _FilterChip(
                        label: 'All',
                        icon: HugeIcons.strokeRoundedGridView,
                        selected: _category == _CategoryFilter.all,
                        onTap: () {
                          setLocal(() {});
                          setState(() => _category = _CategoryFilter.all);
                        },
                      ),
                      const SizedBox(height: 8),
                      _FilterChip(
                        label: 'Chat',
                        icon: HugeIcons.strokeRoundedMessage01,
                        selected: _category == _CategoryFilter.chat,
                        onTap: () {
                          setLocal(() {});
                          setState(() => _category = _CategoryFilter.chat);
                        },
                      ),
                      const SizedBox(height: 8),
                      _FilterChip(
                        label: 'Code',
                        icon: HugeIcons.strokeRoundedCode,
                        selected: _category == _CategoryFilter.code,
                        onTap: () {
                          setLocal(() {});
                          setState(() => _category = _CategoryFilter.code);
                        },
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 18),
                Text('View',
                    style: GoogleFonts.poppins(
                        color: c.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.8)),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () {
                    setLocal(() {});
                    setState(() => _groupByType = !_groupByType);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: c.surfaceHigh,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.border),
                    ),
                    child: Row(
                      children: [
                        HugeIcon(
                          icon: HugeIcons.strokeRoundedGridView,
                          color: _groupByType ? BudsColors.primary : c.textMuted,
                          size: 17,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text('Group by size',
                              style: GoogleFonts.poppins(
                                  color: c.textPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500)),
                        ),
                        Switch.adaptive(
                          value: _groupByType,
                          onChanged: (v) {
                            setLocal(() {});
                            setState(() => _groupByType = v);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ── Filter chip ────────────────────────────────────────────────────────────────

class _FilterChip extends StatelessWidget {
  final String label;
  final List<List<dynamic>> icon;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
        decoration: BoxDecoration(
          color: selected ? BudsColors.primary : c.surfaceHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? BudsColors.primary : c.border,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            HugeIcon(
              icon: icon,
              color: selected ? Colors.white : c.textMuted,
              size: 18,
            ),
            const SizedBox(width: 7),
            Text(label,
                style: GoogleFonts.poppins(
                    color: selected ? Colors.white : c.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

// ── Curated list ───────────────────────────────────────────────────────────────

class _CuratedList extends StatelessWidget {
  final bool groupByType;
  final _CategoryFilter category;
  const _CuratedList({required this.groupByType, required this.category});

  @override
  Widget build(BuildContext context) {
    final topPadding = EdgeInsets.only(
        top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
        bottom: 100);

    final state = context.read<ModelsState>();

    final filtered = category == _CategoryFilter.all
        ? curatedModels
        : curatedModels.where((m) => _categoryOf(m) == category).toList();

    if (!groupByType) {
      return RefreshIndicator(
        onRefresh: state.refresh,
        child: ListView.builder(
          padding: topPadding,
          itemCount: filtered.length,
          itemBuilder: (_, i) => _ModelCard(model: filtered[i]),
        ),
      );
    }

    final groups = <String, List<CuratedModel>>{};
    for (final model in filtered) {
      final label = _sizeLabel(model.approxSizeBytes);
      groups.putIfAbsent(label, () => []).add(model);
    }

    final items = <Widget>[];
    for (final entry in groups.entries) {
      items.add(_SectionHeader(title: entry.key));
      for (final model in entry.value) {
        items.add(_ModelCard(model: model));
      }
    }

    return RefreshIndicator(
      onRefresh: state.refresh,
      child: ListView(padding: topPadding, children: items),
    );
  }
}

class _ModelCard extends StatefulWidget {
  final CuratedModel model;
  const _ModelCard({required this.model});

  @override
  State<_ModelCard> createState() => _ModelCardState();
}

class _ModelCardState extends State<_ModelCard> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = context.read<ModelsState>();
      if (!state.isDownloaded(widget.model.hfRepoId)) {
        state.checkCompatibility(
            widget.model.hfRepoId, widget.model.approxSizeBytes);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return RepaintBoundary(
      child: Selector<ModelsState, _CuratedCardState>(
        selector: (_, s) {
          final isDownloading = s.activeDownloadModelId == widget.model.hfRepoId;
          final dl = isDownloading ? s.activeDownload : null;
          final compat = s.compatFor(widget.model.hfRepoId);
          return _CuratedCardState(
            isDownloaded: s.isDownloaded(widget.model.hfRepoId),
            isActive: s.isActive(widget.model.hfRepoId),
            isDownloading: isDownloading,
            downloadFraction: dl?.fraction,
            downloadPct: dl != null
                ? '${(dl.fraction * 100).toStringAsFixed(0)}%'
                : null,
            compat: compat,
            storageReason: compat.storageReason,
            tooLargeForRam: compat.tooLargeForRam,
          );
        },
        builder: (context, data, __) {
          final author = _hfAuthor(widget.model.hfRepoId);
          return GestureDetector(
            onTap: () => _showDetails(context),
            child: FloatingCard(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      HugeIcon(
                        icon: widget.model.icon,
                        color: Color(widget.model.iconColor),
                        size: 38,
                      ),
                      const SizedBox(width: 12),
                      // Name + author
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    widget.model.name,
                                    style: GoogleFonts.poppins(
                                      color: c.textPrimary,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: c.surfaceHigh,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: Text(
                                    widget.model.approxSize,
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
                              author,
                              style: GoogleFonts.poppins(
                                color: c.textMuted,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  // Compatibility banners
                  if (data.tooLargeForRam) ...[
                    const SizedBox(height: 8),
                    const _CompatBanner(
                        message: 'Too large for this device',
                        color: BudsColors.error),
                  ] else if (!data.isDownloaded && !data.compat.hasStorage &&
                      data.storageReason != null) ...[
                    const SizedBox(height: 8),
                    _CompatBanner(
                        message: data.storageReason!, color: BudsColors.error),
                  ] else if (!data.isDownloaded && data.compat.isRiskyForRam) ...[
                    const SizedBox(height: 8),
                    const _CompatBanner(
                        message: 'May exceed device RAM',
                        color: Color(0xFFF39C12)),
                  ],
                  if (data.isDownloading && data.downloadFraction != null) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: data.downloadFraction,
                              backgroundColor: c.border,
                              color: BudsColors.primary,
                              minHeight: 4,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          data.downloadPct!,
                          style:
                              GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: context.read<ModelsState>().cancelDownload,
                          child: const HugeIcon(
                            icon: HugeIcons.strokeRoundedCancel01,
                            color: BudsColors.error,
                            size: 16,
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (data.isActive)
                          const _Chip(label: 'Active', color: BudsColors.success)
                        else if (data.isDownloaded)
                          _ActionButton(
                            label: 'Load',
                            icon: HugeIcons.strokeRoundedCpu,
                            onTap: data.tooLargeForRam ? null : () => _load(context),
                          )
                        else
                          _ActionButton(
                            label: 'Download',
                            icon: HugeIcons.strokeRoundedDownload01,
                            onTap: (context.read<ModelsState>().activeDownload !=
                                        null ||
                                    !data.compat.canDownload)
                                ? null
                                : () => context
                                    .read<ModelsState>()
                                    .downloadBestVariant(
                                      widget.model.hfRepoId,
                                      modelName: widget.model.name,
                                      approxSizeBytes:
                                          widget.model.approxSizeBytes,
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
      ),
    );
  }

  void _showDetails(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _CuratedDetailsSheet(model: widget.model),
    );
  }

  Future<void> _load(BuildContext context) async {
    final state = context.read<ModelsState>();
    final local = state.getLocal(widget.model.hfRepoId);
    if (local == null) return;
    final settings = context.read<SettingsState>();
    final success = await state.loadModel(local);
    if (!success && context.mounted) {
      BudToast.show(context, state.error ?? 'Failed to load', isError: true);
    } else if (success && context.mounted && settings.autoNavigateToChat) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const ChatScreen()),
      );
    }
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final Color color;
  const _Chip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: BudsColors.of(context).surfaceHigh,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color),
      ),
      child: Text(
        label,
        style: GoogleFonts.poppins(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final List<List<dynamic>> icon;
  final VoidCallback? onTap;

  const _ActionButton({
    required this.label,
    required this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: onTap != null ? BudsColors.primary : c.surfaceHigh,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: onTap != null ? BudsColors.primary : c.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            HugeIcon(
              icon: icon,
              color: onTap != null ? Colors.white : c.textMuted,
              size: 15,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: GoogleFonts.poppins(
                color: onTap != null ? Colors.white : c.textMuted,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final String value;
  const _DetailRow({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HugeIcon(icon: icon, color: c.textMuted, size: 16),
          const SizedBox(width: 10),
          SizedBox(
            width: 90,
            child: Text(label,
                style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w500)),
          ),
          Expanded(
            child: Text(value,
                style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

class _CompatBanner extends StatelessWidget {
  final String message;
  final Color color;
  const _CompatBanner({required this.message, required this.color});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border(
          left: BorderSide(color: color, width: 3),
          top: BorderSide(color: c.border, width: 0.5),
          right: BorderSide(color: c.border, width: 0.5),
          bottom: BorderSide(color: c.border, width: 0.5),
        ),
      ),
      child: Text(
        message,
        style: GoogleFonts.poppins(
          color: c.textPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

// ── Downloaded list ────────────────────────────────────────────────────────────

class _DownloadedList extends StatelessWidget {
  final bool groupByType;
  const _DownloadedList({required this.groupByType});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Consumer<ModelsState>(
      builder: (_, state, __) {
        if (state.localModels.isEmpty) {
          return Center(
            child: Text(
              'No downloaded models',
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 14),
            ),
          );
        }

        final topPadding = EdgeInsets.only(
            top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
            bottom: 100);

        if (!groupByType) {
          return RefreshIndicator(
            onRefresh: state.refresh,
            child: ListView.builder(
              padding: topPadding,
              itemCount: state.localModels.length,
              itemBuilder: (_, i) =>
                  _DownloadedModelCard(model: state.localModels[i]),
            ),
          );
        }

        final groups = <String, List<LocalModel>>{};
        for (final model in state.localModels) {
          String groupKey;
          if (model.modelId.startsWith('local/')) {
            groupKey = 'Local';
          } else {
            final curated = curatedModels.cast<CuratedModel?>().firstWhere(
              (m) => m?.hfRepoId == model.modelId,
              orElse: () => null,
            );
            groupKey = curated != null
                ? _sizeLabel(curated.approxSizeBytes)
                : 'Other';
          }
          groups.putIfAbsent(groupKey, () => []).add(model);
        }

        final items = <Widget>[];
        for (final entry in groups.entries) {
          items.add(_SectionHeader(title: entry.key));
          for (final model in entry.value) {
            items.add(_DownloadedModelCard(model: model));
          }
        }

        return RefreshIndicator(
          onRefresh: state.refresh,
          child: ListView(padding: topPadding, children: items),
        );
      },
    );
  }
}

class _DownloadedModelCard extends StatelessWidget {
  final LocalModel model;
  const _DownloadedModelCard({required this.model});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final curated = curatedModels.cast<CuratedModel?>().firstWhere(
          (m) => m?.hfRepoId == model.modelId,
          orElse: () => null,
        );

    return Selector<ModelsState, bool>(
      selector: (_, s) => s.loadedPath == model.localPath,
      builder: (context, isActive, __) {
        final authorName = model.modelId.startsWith('local/') ? null : _hfAuthor(model.modelId);
        return FloatingCard(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (curated != null)
                    HugeIcon(icon: curated.icon, color: Color(curated.iconColor), size: 38)
                  else
                    _HfAvatar(author: model.modelId.startsWith('local/') ? '' : model.modelId.split('/').first, size: 38),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                curated?.name ?? model.filename,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.poppins(
                                  color: c.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  height: 1.2,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: c.surfaceHigh,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: c.border),
                              ),
                              child: Text(
                                curated?.approxSize ?? model.sizeLabel,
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
                          authorName ?? 'Local model',
                          style: GoogleFonts.poppins(
                            color: c.textMuted,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (isActive)
                    const _Chip(label: 'Active', color: BudsColors.success)
                  else if (context.read<ModelsState>().isLoading)
                    const _Chip(label: 'Loading…', color: BudsColors.primary)
                  else
                    _ActionButton(
                      label: 'Load',
                      icon: HugeIcons.strokeRoundedCpu,
                      onTap: () async {
                        final ms = context.read<ModelsState>();
                        final nav =
                            context.read<SettingsState>().autoNavigateToChat;
                        final success = await ms.loadModel(model);
                        if (!context.mounted) return;
                        if (!success) {
                          BudToast.show(context, ms.error ?? 'Failed to load', isError: true);
                        } else if (nav) {
                          Navigator.pushReplacement(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const ChatScreen()),
                          );
                        }
                      },
                    ),
                  const SizedBox(width: 8),
                  _DeleteButton(onTap: () => _confirmDelete(context)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final c = BudsColors.of(context);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: c.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  'Delete model?',
                  style: GoogleFonts.poppins(
                    color: c.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '${model.filename} will be removed.',
                  style: GoogleFonts.poppins(
                    color: c.textMuted,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text('Cancel', style: GoogleFonts.poppins()),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: BudsColors.error,
                        ),
                        onPressed: () => Navigator.pop(context, true),
                        child: Text('Delete', style: GoogleFonts.poppins()),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok == true && context.mounted) {
      await context.read<ModelsState>().deleteModel(model);
    }
  }
}

// ── Section header ─────────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(
        title.toUpperCase(),
        style: GoogleFonts.poppins(
          color: BudsColors.of(context).textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

// ── Delete button ──────────────────────────────────────────────────────────────

class _DeleteButton extends StatelessWidget {
  final VoidCallback onTap;
  const _DeleteButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: BudsColors.error,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const HugeIcon(
              icon: HugeIcons.strokeRoundedDelete01,
              color: Colors.white,
              size: 15,
            ),
            const SizedBox(width: 6),
            Text(
              'Delete',
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── HF Avatar ─────────────────────────────────────────────────────────────────

/// Fetches and displays a HuggingFace org/user avatar by [author] name.
/// Falls back to a styled letter initial while loading or on error.
class _HfAvatar extends StatelessWidget {
  final String author;
  final double size;
  const _HfAvatar({required this.author, required this.size});

  static final _api = HfApiService();

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final radius = size * 0.26;
    return FutureBuilder<String?>(
      future: _api.getAvatarUrl(author),
      builder: (context, snap) {
        final url = snap.data;
        if (snap.connectionState == ConnectionState.done && url != null) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Image.network(
              url,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => _fallback(c),
            ),
          );
        }
        return _fallback(c);
      },
    );
  }

  Widget _fallback(BudsColors c) => SizedBox(
        width: size,
        height: size,
        child: Center(
          child: Text(
            author.isNotEmpty ? author[0].toUpperCase() : '?',
            style: GoogleFonts.poppins(
              color: c.textMuted,
              fontSize: size * 0.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
}


// ── Curated details sheet ──────────────────────────────────────────────────────

class _CuratedDetailsSheet extends StatefulWidget {
  final CuratedModel model;
  const _CuratedDetailsSheet({required this.model});

  @override
  State<_CuratedDetailsSheet> createState() => _CuratedDetailsSheetState();
}

class _CuratedDetailsSheetState extends State<_CuratedDetailsSheet> {
  String? _description;
  bool _loadingDescription = true;
  bool _descriptionExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetchDescription());
  }

  Future<void> _fetchDescription() async {
    if (!mounted) return;
    try {
      final token = context.read<SettingsState>().hfToken;
      final desc = await HfApiService()
          .getModelDescription(widget.model.hfRepoId, hfToken: token);
      if (mounted) {
        setState(() {
          _description = desc;
          _loadingDescription = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingDescription = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final author = _hfAuthor(widget.model.hfRepoId);

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
            24, 0, 24, MediaQuery.of(context).padding.bottom + 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 20),
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: c.border,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
          ),
          Row(
            children: [
              HugeIcon(
                icon: widget.model.icon,
                color: Color(widget.model.iconColor),
                size: 48,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.model.name,
                        style: GoogleFonts.poppins(
                            color: c.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w700)),
                    Text(author,
                        style: GoogleFonts.poppins(
                            color: c.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _DetailRow(
              icon: HugeIcons.strokeRoundedTag01,
              label: 'Category',
              value: widget.model.tagline),
          _DetailRow(
              icon: HugeIcons.strokeRoundedHardDrive,
              label: 'Size',
              value: widget.model.approxSize),
          const _DetailRow(
              icon: HugeIcons.strokeRoundedCode,
              label: 'Format',
              value: 'GGUF · Q4_K_M'),
          _DetailRow(
              icon: HugeIcons.strokeRoundedLink01,
              label: 'Repository',
              value: widget.model.hfRepoId),
          // Description accordion — always shown
          const SizedBox(height: 16),
          GestureDetector(
            onTap: _loadingDescription
                ? null
                : () => setState(
                    () => _descriptionExpanded = !_descriptionExpanded),
            child: Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border(
                  left: const BorderSide(color: BudsColors.primary, width: 3),
                  top: BorderSide(color: c.border, width: 0.5),
                  right: BorderSide(color: c.border, width: 0.5),
                  bottom: BorderSide(color: c.border, width: 0.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Description',
                        style: GoogleFonts.poppins(
                          color: BudsColors.primary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      if (_loadingDescription)
                        const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: BudsColors.primary),
                        )
                      else
                        HugeIcon(
                          icon: _descriptionExpanded
                              ? HugeIcons.strokeRoundedArrowUp01
                              : HugeIcons.strokeRoundedArrowDown01,
                          color: c.textMuted,
                          size: 14,
                        ),
                    ],
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeInOut,
                    child: _descriptionExpanded
                        ? Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              _description ??
                                  'No description available for this model.',
                              style: GoogleFonts.poppins(
                                color: _description != null
                                    ? c.textPrimary
                                    : c.textMuted,
                                fontSize: 11,
                                height: 1.6,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ),
        ],
        ),
      ),
    );
  }
}

// ── HF details sheet ───────────────────────────────────────────────────────────

class _HfDetailsSheet extends StatefulWidget {
  final HfModel model;
  const _HfDetailsSheet({required this.model});

  @override
  State<_HfDetailsSheet> createState() => _HfDetailsSheetState();
}

class _HfDetailsSheetState extends State<_HfDetailsSheet> {
  String? _sizeLabel;
  bool _loadingSize = true;
  String? _description;
  bool _loadingDescription = true;
  bool _descriptionExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchSize();
      _fetchDescription();
    });
  }

  Future<void> _fetchSize() async {
    if (!mounted) return;
    try {
      final token = context.read<SettingsState>().hfToken;
      final file =
          await HfApiService().findQ4KM(widget.model.id, hfToken: token);
      if (mounted) {
        setState(() {
          _sizeLabel = file?.sizeLabel;
          _loadingSize = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingSize = false);
    }
  }

  Future<void> _fetchDescription() async {
    if (!mounted) return;
    try {
      final token = context.read<SettingsState>().hfToken;
      final desc = await HfApiService()
          .getModelDescription(widget.model.id, hfToken: token);
      if (mounted) {
        setState(() {
          _description = desc;
          _loadingDescription = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingDescription = false);
    }
  }

  String _fmtCount(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final parts = widget.model.id.split('/');
    final repoName = parts.length > 1 ? parts.last : widget.model.id;
    final ownerName = parts.length > 1 ? parts.first : '';
    final visibleTags = widget.model.tags
        .where((t) => !t.contains(':'))
        .take(4)
        .toList();

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
            24, 0, 24, MediaQuery.of(context).padding.bottom + 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 20),
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: c.border,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
          ),
          Row(
            children: [
              _HfAvatar(author: ownerName, size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(repoName,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.poppins(
                            color: c.textPrimary,
                            fontSize: 17,
                            fontWeight: FontWeight.w700)),
                    if (ownerName.isNotEmpty)
                      Text(ownerName,
                          style: GoogleFonts.poppins(
                              color: c.textMuted,
                              fontSize: 12,
                              fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _DetailRow(
              icon: HugeIcons.strokeRoundedDownload01,
              label: 'Downloads',
              value: _fmtCount(widget.model.downloads)),
          _DetailRow(
              icon: HugeIcons.strokeRoundedFavourite,
              label: 'Likes',
              value: _fmtCount(widget.model.likes)),
          // Size — fetched asynchronously
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                HugeIcon(
                    icon: HugeIcons.strokeRoundedHardDrive,
                    color: c.textMuted,
                    size: 16),
                const SizedBox(width: 10),
                SizedBox(
                  width: 90,
                  child: Text('Size',
                      style: GoogleFonts.poppins(
                          color: c.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500)),
                ),
                if (_loadingSize)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                        strokeWidth: 1.5, color: c.textMuted),
                  )
                else
                  Expanded(
                    child: Text(
                      _sizeLabel ?? 'Unknown',
                      style: GoogleFonts.poppins(
                          color: c.textPrimary, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          const _DetailRow(
              icon: HugeIcons.strokeRoundedCode,
              label: 'Format',
              value: 'GGUF'),
          _DetailRow(
              icon: HugeIcons.strokeRoundedLink01,
              label: 'Repository',
              value: widget.model.id),
          if (visibleTags.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HugeIcon(
                      icon: HugeIcons.strokeRoundedTag01,
                      color: c.textMuted,
                      size: 16),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 90,
                    child: Text('Tags',
                        style: GoogleFonts.poppins(
                            color: c.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500)),
                  ),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: visibleTags
                          .map((t) => Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color:
                                      c.surfaceHigh,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(t,
                                    style: GoogleFonts.poppins(
                                        color: BudsColors.primary,
                                        fontSize: 10)),
                              ))
                          .toList(),
                    ),
                  ),
                ],
              ),
            ),
          // Description accordion — always shown
          ...[
            const SizedBox(height: 16),
            GestureDetector(
              onTap: _loadingDescription
                  ? null
                  : () => setState(
                      () => _descriptionExpanded = !_descriptionExpanded),
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border(
                    left: const BorderSide(color: BudsColors.primary, width: 3),
                    top: BorderSide(color: c.border, width: 0.5),
                    right: BorderSide(color: c.border, width: 0.5),
                    bottom: BorderSide(color: c.border, width: 0.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Description',
                          style: GoogleFonts.poppins(
                            color: BudsColors.primary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        if (_loadingDescription)
                          const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: BudsColors.primary),
                          )
                        else
                          HugeIcon(
                            icon: _descriptionExpanded
                                ? HugeIcons.strokeRoundedArrowUp01
                                : HugeIcons.strokeRoundedArrowDown01,
                            color: c.textMuted,
                            size: 14,
                          ),
                      ],
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeInOut,
                      child: _descriptionExpanded
                          ? Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                _description ?? 'No description available for this model.',
                                style: GoogleFonts.poppins(
                                  color: _description != null
                                      ? c.textPrimary
                                      : c.textMuted,
                                  fontSize: 11,
                                  height: 1.6,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),
          ],
          ],
        ),
      ),
    );
  }
}

// ── FAB speed-dial ─────────────────────────────────────────────────────────────

class _FAB extends StatefulWidget {
  final bool isOpen;
  final VoidCallback onToggle;
  final VoidCallback onClose;

  const _FAB({
    super.key,
    required this.isOpen,
    required this.onToggle,
    required this.onClose,
  });

  @override
  State<_FAB> createState() => _FABState();
}

class _FABState extends State<_FAB> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _fabScale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 220));
    _fabScale = Tween<double>(begin: 1.0, end: 0.92).animate(
        CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
    if (widget.isOpen) _ctrl.value = 1.0;
  }

  @override
  void didUpdateWidget(_FAB old) {
    super.didUpdateWidget(old);
    widget.isOpen ? _ctrl.forward() : _ctrl.reverse();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Speed-dial items
        ..._buildItems(context),

        const SizedBox(height: 14),

        // Main FAB button
        ScaleTransition(
          scale: _fabScale.drive(Tween(begin: 1.0, end: 0.92)),
          child: GestureDetector(
            onTap: widget.onToggle,
            child: Builder(builder: (context) {
              final c = BudsColors.of(context);
              return AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: widget.isOpen ? c.surfaceHigh : BudsColors.primary,
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
                border: widget.isOpen
                    ? Border.all(color: c.border, width: 1.5)
                    : null,
              ),
              child: Center(
                child: AnimatedRotation(
                  turns: widget.isOpen ? 0.125 : 0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  child: Icon(
                    Icons.add_rounded,
                    color: widget.isOpen ? BudsColors.of(context).textPrimary : Colors.white,
                    size: 28,
                  ),
                ),
              ),
            );
            }),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildItems(BuildContext context) {
    final items = [
      (
        label: 'Hugging Face',
        sublabel: 'Search & download',
        iconChild: const HugeIcon(icon: HugeIcons.strokeRoundedSearch01, color: BudsColors.primary, size: 38) as Widget,
        onTap: () { widget.onClose(); _showHfSearch(context); },
      ),
      (
        label: 'Local File',
        sublabel: 'Import .gguf or .zip',
        iconChild: const HugeIcon(icon: HugeIcons.strokeRoundedFolder01, color: BudsColors.primary, size: 38) as Widget,
        onTap: () { widget.onClose(); _pickLocal(context); },
      ),
      (
        label: 'Remote',
        sublabel: 'Connect via IP',
        iconChild: const HugeIcon(icon: HugeIcons.strokeRoundedServerStack01, color: BudsColors.primary, size: 38) as Widget,
        onTap: () { widget.onClose(); _showRemote(context); },
      ),
    ];

    return items.asMap().entries.map((entry) {
      final delay = entry.key * 0.12;
      final itemAnim = CurvedAnimation(
        parent: _ctrl,
        curve: Interval(delay, (delay + 0.5).clamp(0, 1), curve: Curves.easeOutBack),
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: ScaleTransition(
          scale: itemAnim,
          child: FadeTransition(
            opacity: itemAnim,
            child: _FabItem(
              label: entry.value.label,
              sublabel: entry.value.sublabel,
              iconChild: entry.value.iconChild,
              onTap: entry.value.onTap,
            ),
          ),
        ),
      );
    }).toList();
  }

  void _showHfSearch(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: BudsColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _HfSearchSheet(),
    );
  }

  Future<void> _pickLocal(BuildContext context) async {
    final result = await FilePicker.platform.pickFiles(type: FileType.any);
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    if (file.path == null) return;
    if (!context.mounted) return;

    final ext = file.name.split('.').last.toLowerCase();

    if (ext == 'zip') {
      await _importZippedCoreML(context, file.path!, file.name);
      return;
    }

    if (ext != 'gguf') {
      if (context.mounted) BudToast.show(context, 'Unsupported file');
      return;
    }

    // Plain .gguf
    final state = context.read<ModelsState>();
    state.addLocalModel(LocalModel(
      modelId: 'local/${file.name}',
      filename: file.name,
      localPath: file.path!,
      size: file.size,
      downloadedAt: DateTime.now(),
    ));
  }

  Future<void> _importZippedCoreML(BuildContext context, String zipPath, String zipName) async {
    if (!context.mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text('Extracting model...'),
          ],
        ),
      ),
    );

    try {
      final docs = await getApplicationDocumentsDirectory();
      final destDir = Directory('${docs.path}/Bud/CoreML');
      await destDir.create(recursive: true);

      // Stream-extract to avoid loading 200MB+ zip into RAM
      await extractFileToDisk(zipPath, destDir.path);

      // Find the extracted .mlpackage directory
      String? mlpackageName;
      for (final e in destDir.listSync()) {
        if (e is Directory && e.path.endsWith('.mlpackage')) {
          mlpackageName = e.uri.pathSegments
              .where((s) => s.isNotEmpty)
              .last;
          break;
        }
      }

      if (!context.mounted) return;
      Navigator.of(context, rootNavigator: true).pop();

      if (mlpackageName == null) {
        BudToast.show(context, 'No .mlpackage in zip');
        return;
      }

      final modelPath = '${destDir.path}/$mlpackageName';

      // If there's a tokenizer.json next to the .mlpackage it's a CoreML LLM;
      // otherwise treat it as an audio classifier (e.g. anuran classifier).
      final hasTokenizer = File('${destDir.path}/tokenizer.json').existsSync();
      final backend = hasTokenizer ? ModelBackend.coreml : ModelBackend.audioClassifier;

      final state = context.read<ModelsState>();
      state.addLocalModel(LocalModel(
        modelId: '${backend == ModelBackend.coreml ? 'coreml' : 'classifier'}/$mlpackageName',
        filename: mlpackageName,
        localPath: modelPath,
        size: await _dirSize(Directory(modelPath)),
        downloadedAt: DateTime.now(),
        backend: backend,
      ));
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        BudToast.show(context, 'Import failed', isError: true);
      }
    }
  }

  Future<int> _dirSize(Directory dir) async {
    int size = 0;
    try {
      await for (final e in dir.list(recursive: true)) {
        if (e is File) size += await e.length();
      }
    } catch (_) {}
    return size;
  }

  void _showRemote(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: BudsColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _RemoteModelSheet(),
    );
  }
}

class _FabItem extends StatefulWidget {
  final String label;
  final String sublabel;
  final Widget iconChild;
  final VoidCallback onTap;

  const _FabItem({
    required this.label,
    required this.sublabel,
    required this.iconChild,
    required this.onTap,
  });

  @override
  State<_FabItem> createState() => _FabItemState();
}

class _FabItemState extends State<_FabItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press;

  @override
  void initState() {
    super.initState();
    _press = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 100));
  }

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    HapticFeedback.lightImpact();
    await _press.forward();
    await _press.reverse();
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return ScaleTransition(
      scale: Tween<double>(begin: 1.0, end: 0.94)
          .animate(CurvedAnimation(parent: _press, curve: Curves.easeOut)),
      child: GestureDetector(
        onTap: _handleTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: c.surfaceHigh,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: c.border, width: 1),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.28),
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  widget.iconChild,
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.label,
                        style: GoogleFonts.poppins(
                          color: c.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        widget.sublabel,
                        style: GoogleFonts.poppins(
                          color: c.textMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── HF Search sheet ────────────────────────────────────────────────────────────

class _HfSearchSheet extends StatefulWidget {
  const _HfSearchSheet();

  @override
  State<_HfSearchSheet> createState() => _HfSearchSheetState();
}

class _HfSearchSheetState extends State<_HfSearchSheet> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  final _api = HfApiService();
  List<HfModel> _results = [];
  bool _searching = false;
  bool _loadingMore = false;
  bool _hasMore = true;
  int _offset = 0;
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    setState(() {
      _searching = true;
      _results = [];
      _offset = 0;
      _hasMore = true;
      _lastQuery = q;
    });
    try {
      final token = context.read<SettingsState>().hfToken;
      final r = await _api.searchModels(q, hfToken: token, offset: 0);
      if (mounted) {
        setState(() {
          _results = r;
          _offset = r.length;
          _hasMore = r.length >= 40;
        });
      }
    } catch (_) {} finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _searching) return;
    setState(() => _loadingMore = true);
    try {
      final token = context.read<SettingsState>().hfToken;
      final r = await _api.searchModels(_lastQuery,
          hfToken: token, offset: _offset);
      if (mounted) {
        setState(() {
          _results = [..._results, ...r];
          _offset += r.length;
          _hasMore = r.length >= 40;
        });
      }
    } catch (_) {} finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      maxChildSize: 0.95,
      builder: (_, sc) => Column(
        children: [
          // Handle
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
            child: Text(
              'Hugging Face',
              style: GoogleFonts.poppins(
                color: c.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          // Search bar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Container(
              decoration: BoxDecoration(
                color: c.surfaceHigh,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  HugeIcon(
                    icon: HugeIcons.strokeRoundedSearch01,
                    color: c.textMuted,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      focusNode: _focus,
                      onSubmitted: _search,
                      style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'Search Models',
                        hintStyle: GoogleFonts.poppins(color: c.textMuted, fontSize: 14),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                  if (_searching)
                    const Padding(
                      padding: EdgeInsets.only(right: 14),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: BudsColors.primary,
                        ),
                      ),
                    )
                  else if (_ctrl.text.isNotEmpty)
                    GestureDetector(
                      onTap: () {
                        _ctrl.clear();
                        _search('');
                      },
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: HugeIcon(
                          icon: HugeIcons.strokeRoundedCancel01,
                          color: c.textMuted,
                          size: 16,
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 14),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: c.border),
          // Results
          Expanded(
            child: _results.isEmpty && !_searching
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SvgPicture.asset('assets/hf_logo.svg',
                            width: 48, height: 48),
                        const SizedBox(height: 12),
                        Text(
                          'No results found',
                          style: GoogleFonts.poppins(
                              color: c.textMuted, fontSize: 14),
                        ),
                      ],
                    ),
                  )
                : NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.pixels >=
                          n.metrics.maxScrollExtent - 300) {
                        _loadMore();
                      }
                      return false;
                    },
                    child: ListView.builder(
                      controller: sc,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      itemCount: _results.length + (_loadingMore ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (i == _results.length) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: BudsColors.primary,
                                ),
                              ),
                            ),
                          );
                        }
                        return _HfResultCard(model: _results[i]);
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _HfResultCard extends StatelessWidget {
  final HfModel model;
  const _HfResultCard({required this.model});

  String _fmtCount(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  void _showDetails(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _HfDetailsSheet(model: model),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final parts = model.id.split('/');
    final repoName = parts.length > 1 ? parts.last : model.id;
    final ownerName = parts.length > 1 ? parts.first : '';
    return GestureDetector(
      onTap: () => _showDetails(context),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: c.surfaceHigh,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _HfAvatar(author: ownerName, size: 36),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        repoName,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: GoogleFonts.poppins(
                          color: c.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                      Row(
                        children: [
                          HugeIcon(
                              icon: HugeIcons.strokeRoundedDownload01,
                              color: c.textMuted,
                              size: 10),
                          const SizedBox(width: 2),
                          Text(
                            _fmtCount(model.downloads),
                            style: GoogleFonts.poppins(
                                color: c.textMuted, fontSize: 10),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Consumer<ModelsState>(
                  builder: (_, state, __) {
                    final busy = state.activeDownload != null;
                    return GestureDetector(
                      onTap: busy
                          ? null
                          : () {
                              Navigator.pop(context);
                              state.downloadBestVariant(model.id,
                                  modelName: repoName);
                            },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 7),
                        decoration: BoxDecoration(
                          color: busy ? c.surfaceHigh : BudsColors.primary,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                              color: busy ? c.border : BudsColors.primary),
                        ),
                        child: Text(
                          busy ? 'Busy' : 'Get',
                          style: GoogleFonts.poppins(
                            color: busy ? c.textMuted : Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
            if (model.isGated) ...[
              const SizedBox(height: 6),
              const _CompatBanner(
                message: 'Requires HF Token to download',
                color: Color(0xFFF39C12),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Remote model sheet ─────────────────────────────────────────────────────────

class _RemoteModelSheet extends StatefulWidget {
  const _RemoteModelSheet();

  @override
  State<_RemoteModelSheet> createState() => _RemoteModelSheetState();
}

class _RemoteModelSheetState extends State<_RemoteModelSheet> {
  final _ctrl = TextEditingController();
  bool _testing = false;
  bool? _connected;
  bool _hasSaved = false;

  @override
  void initState() {
    super.initState();
    final existing = context.read<SettingsState>().remoteModelAddress;
    if (existing != null) {
      _ctrl.text = existing;
      _hasSaved = true;
    }
    _ctrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    final addr = _ctrl.text.trim();
    if (addr.isEmpty) return;
    setState(() {
      _testing = true;
      _connected = null;
    });
    final ok = await RemoteLlmService().testConnection(addr);
    if (mounted) {
      setState(() {
        _testing = false;
        _connected = ok;
      });
    }
  }

  void _save() {
    final addr = _ctrl.text.trim();
    if (addr.isEmpty) return;
    context.read<SettingsState>().set((s) => s.remoteModelAddress = addr);
    Navigator.pop(context);
  }

  void _remove() {
    context.read<SettingsState>().set((s) => s.remoteModelAddress = null);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    final hasText = _ctrl.text.trim().isNotEmpty;
    final statusColor = _connected == null
        ? null
        : (_connected! ? BudsColors.success : BudsColors.error);

    return Padding(
      padding: EdgeInsets.fromLTRB(
          24, 12, 24, MediaQuery.of(context).viewInsets.bottom + 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text('Remote Model',
              style: GoogleFonts.poppins(
                  color: c.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text('llama.cpp server on your network',
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
          const SizedBox(height: 20),
          TextField(
            controller: _ctrl,
            keyboardType: TextInputType.url,
            autofocus: !_hasSaved,
            style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14),
            decoration: const InputDecoration(hintText: '192.168.1.10:8080'),
          ),
          if (_connected != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                      color: statusColor, shape: BoxShape.circle),
                ),
                const SizedBox(width: 7),
                Text(
                  _connected! ? 'Server reachable' : 'Unreachable',
                  style: GoogleFonts.poppins(
                      color: statusColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: hasText && !_testing ? _test : null,
                  child: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Text('Test'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: hasText ? _save : null,
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
          if (_hasSaved) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: _remove,
                child: Text(
                  'Remove Remote Model',
                  style: GoogleFonts.poppins(
                      color: BudsColors.error, fontSize: 13),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
