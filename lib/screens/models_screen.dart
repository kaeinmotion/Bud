import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import 'package:file_picker/file_picker.dart';
import '../app/colors.dart';
import '../app/constants.dart';
import '../models/hf_model.dart';
import '../models/local_model.dart';
import '../services/hf_api_service.dart';
import '../services/remote_llm_service.dart';
import '../state/models_state.dart';
import '../state/settings_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import 'chat_screen.dart';

enum _ModelFilter { huggingFace, downloaded }

// labelColor is always legible on both dark and light backgrounds.
// HF yellow (#FFD21E) is invisible on white, so we use dark amber instead.
({Color color, Color labelColor, String providerName, String svgAsset}) _providerTheme(String hfRepoId) {
  final id = hfRepoId.toLowerCase();
  if (id.contains('gemma')) return (color: const Color(0xFF4285F4), labelColor: const Color(0xFF4285F4), providerName: 'Google', svgAsset: 'assets/google.svg');
  if (id.contains('phi')) return (color: const Color(0xFF00A4EF), labelColor: const Color(0xFF00A4EF), providerName: 'Microsoft', svgAsset: 'assets/microsoft.svg');
  if (id.contains('qwen')) return (color: const Color(0xFFFF6A00), labelColor: const Color(0xFFE06000), providerName: 'Alibaba', svgAsset: 'assets/alibaba.svg');
  if (id.contains('llama')) return (color: const Color(0xFF0866FF), labelColor: const Color(0xFF0866FF), providerName: 'Meta', svgAsset: 'assets/meta.svg');
  if (id.contains('smol')) return (color: const Color(0xFFFFD21E), labelColor: const Color(0xFF8B6000), providerName: 'HuggingFace', svgAsset: 'assets/hf_logo.svg');
  return (color: const Color(0xFF4F8EF7), labelColor: const Color(0xFF4F8EF7), providerName: 'Unknown', svgAsset: 'assets/hf_logo.svg');
}

class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key});

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  _ModelFilter _filter = _ModelFilter.huggingFace;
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
              ? _DownloadedList()
              : _CuratedList(),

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
      builder: (_) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final c = BudsColors.of(ctx);
          return Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            ),
            padding: EdgeInsets.fromLTRB(
                24, 0, 24, MediaQuery.of(ctx).padding.bottom + 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Handle bar
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 20),
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: c.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
                // Title
                Text('Filter Models',
                    style: GoogleFonts.poppins(
                        color: c.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w700)),
                const SizedBox(height: 20),
                // Section label
                Text('VIEW',
                    style: GoogleFonts.poppins(
                        color: c.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.2)),
                const SizedBox(height: 10),
                _filterTile(ctx, setLocal, c,
                    label: 'Hugging Face Models',
                    sublabel: 'Browse & download curated models',
                    logoAsset: 'assets/hf_logo.svg',
                    value: _ModelFilter.huggingFace),
                const SizedBox(height: 8),
                _filterTile(ctx, setLocal, c,
                    label: 'Downloaded Models',
                    sublabel: 'Models saved on this device',
                    icon: HugeIcons.strokeRoundedHardDrive,
                    logoAsset: null,
                    value: _ModelFilter.downloaded),
                const SizedBox(height: 24),
                // Group by
                Text('DISPLAY',
                    style: GoogleFonts.poppins(
                        color: c.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.2)),
                const SizedBox(height: 10),
                Container(
                  decoration: BoxDecoration(
                    color: c.surfaceHigh,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: c.border),
                  ),
                  child: SwitchListTile.adaptive(
                    value: _groupByType,
                    onChanged: (v) {
                      setLocal(() {});
                      setState(() => _groupByType = v);
                    },
                    title: Text('Group by Type',
                        style: GoogleFonts.poppins(
                            color: c.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w500)),
                    subtitle: Text('Organize by model category',
                        style: GoogleFonts.poppins(
                            color: c.textMuted, fontSize: 11)),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _filterTile(
    BuildContext ctx,
    StateSetter setLocal,
    BudsColors c, {
    required String label,
    required String sublabel,
    List<List<dynamic>>? icon,
    String? logoAsset,
    required _ModelFilter value,
  }) {
    final selected = _filter == value;
    return GestureDetector(
      onTap: () {
        setLocal(() {});
        setState(() => _filter = value);
        Navigator.pop(ctx);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: selected
              ? BudsColors.primary.withValues(alpha: 0.12)
              : c.surfaceHigh,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? BudsColors.primary.withValues(alpha: 0.6)
                : c.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            if (logoAsset != null)
              SvgPicture.asset(logoAsset, width: 42, height: 42)
            else
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: selected
                      ? BudsColors.primary.withValues(alpha: 0.15)
                      : c.surface,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: HugeIcon(
                    icon: icon!,
                    color: selected ? BudsColors.primary : c.textMuted,
                    size: 20,
                  ),
                ),
              ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: GoogleFonts.poppins(
                          color: selected ? BudsColors.primary : c.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600)),
                  Text(sublabel,
                      style: GoogleFonts.poppins(
                          color: c.textMuted, fontSize: 11)),
                ],
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: selected
                  ? const HugeIcon(
                      key: ValueKey(true),
                      icon: HugeIcons.strokeRoundedTick01,
                      color: BudsColors.primary,
                      size: 20,
                    )
                  : const SizedBox(key: ValueKey(false), width: 20),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Curated list ───────────────────────────────────────────────────────────────

class _CuratedList extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
          bottom: 100),
      itemCount: curatedModels.length,
      itemBuilder: (_, i) => _ModelCard(model: curatedModels[i]),
    );
  }
}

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

        // Trigger compat check once per card (cached in state).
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
                            style:
                                GoogleFonts.poppins(color: c.textMuted, fontSize: 12),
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
                // Compatibility banners
                if (!isDownloaded && !compat.hasStorage &&
                    compat.storageReason != null) ...[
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
                        style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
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
                          onTap: (state.activeDownload != null ||
                                  !compat.canDownload)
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

  void _showDetails(BuildContext context) {
    final c = BudsColors.of(context);
    final prov = _providerTheme(model.hfRepoId);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(24, 0, 24, MediaQuery.of(context).padding.bottom + 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 20),
                child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(color: c.border, borderRadius: BorderRadius.circular(2)),
                ),
              ),
            ),
            Row(
              children: [
                SvgPicture.asset(prov.svgAsset, width: 44, height: 44),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(model.name,
                          style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
                      Text(prov.providerName,
                          style: GoogleFonts.poppins(color: prov.labelColor, fontSize: 11, fontWeight: FontWeight.w500)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            _DetailRow(icon: HugeIcons.strokeRoundedTag01, label: 'Category', value: model.tagline),
            _DetailRow(icon: HugeIcons.strokeRoundedHardDrive, label: 'Size', value: model.approxSize),
            _DetailRow(icon: HugeIcons.strokeRoundedCode, label: 'Format', value: 'GGUF · Q4_K_M'),
            _DetailRow(icon: HugeIcons.strokeRoundedLink01, label: 'Repository', value: model.hfRepoId),
          ],
        ),
      ),
    );
  }

  Future<void> _load(BuildContext context, ModelsState state) async {
    final local = state.getLocal(model.hfRepoId);
    if (local == null) return;
    final settings = context.read<SettingsState>();
    final success = await state.loadModel(local);
    if (!success && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(state.error ?? 'Failed to load'),
          backgroundColor: BudsColors.error,
        ),
      );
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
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
            icon: HugeIcons.strokeRoundedAlert02,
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

// ── Downloaded list ────────────────────────────────────────────────────────────

class _DownloadedList extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Consumer<ModelsState>(
      builder: (_, state, __) {
        if (state.localModels.isEmpty) {
          return Center(
            child: Text(
              'No downloaded models',
              style: GoogleFonts.poppins(
                color: c.textMuted,
                fontSize: 14,
              ),
            ),
          );
        }
        return ListView.builder(
          padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
          bottom: 100),
          itemCount: state.localModels.length,
          itemBuilder: (_, i) =>
              _DownloadedModelCard(model: state.localModels[i]),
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
    return Consumer<ModelsState>(
      builder: (_, state, __) {
        final isActive = state.loadedPath == model.localPath;
        return FloatingCard(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: isActive
                      ? BudsColors.success.withValues(alpha: 0.15)
                      : c.surfaceHigh,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: HugeIcon(
                    icon: isActive
                        ? HugeIcons.strokeRoundedCpu
                        : HugeIcons.strokeRoundedHardDrive,
                    color: isActive ? BudsColors.success : c.textMuted,
                    size: 20,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model.filename,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                        color: c.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      model.sizeLabel,
                      style: GoogleFonts.poppins(
                        color: c.textMuted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isActive)
                const _Chip(label: 'Active', color: BudsColors.success)
              else
                _ActionButton(
                  label: 'Load',
                  icon: HugeIcons.strokeRoundedCpu,
                  onTap: () async {
                    final nav = context.read<SettingsState>().autoNavigateToChat;
                    final success = await state.loadModel(model);
                    if (success && context.mounted && nav) {
                      Navigator.pushReplacement(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const ChatScreen()),
                      );
                    }
                  },
                ),
              const SizedBox(width: 8),
              IconButton(
                icon: const HugeIcon(
                  icon: HugeIcons.strokeRoundedDelete01,
                  color: BudsColors.error,
                  size: 20,
                ),
                onPressed: () => _confirmDelete(context, state),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmDelete(BuildContext context, ModelsState state) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = BudsColors.of(ctx);
        return AlertDialog(
          backgroundColor: c.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('Delete model?',
              style: GoogleFonts.poppins(color: c.textPrimary)),
          content: Text(
            '${model.filename} will be removed.',
            style: GoogleFonts.poppins(color: c.textMuted),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel',
                  style: GoogleFonts.poppins(color: c.textMuted)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Delete',
                  style: GoogleFonts.poppins(color: BudsColors.error)),
            ),
          ],
        );
      },
    );
    if (ok == true && context.mounted) await state.deleteModel(model);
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
        label: 'Add from HuggingFace',
        sublabel: 'Search & download GGUF',
        icon: null as List<List<dynamic>>?,
        iconWidget: SvgPicture.asset('assets/hf_logo.svg', width: 40, height: 40) as Widget?,
        onTap: () {
          widget.onClose();
          _showHfSearch(context);
        },
      ),
      (
        label: 'Add Local Model',
        sublabel: 'Pick a .gguf file',
        icon: HugeIcons.strokeRoundedFolder01 as List<List<dynamic>>?,
        iconWidget: null as Widget?,
        onTap: () {
          widget.onClose();
          _pickLocal(context);
        },
      ),
      (
        label: 'Add Remote Model',
        sublabel: 'Connect via IP:port',
        icon: HugeIcons.strokeRoundedServerStack01 as List<List<dynamic>>?,
        iconWidget: null as Widget?,
        onTap: () {
          widget.onClose();
          _showRemote(context);
        },
      ),
    ];

    return items.asMap().entries.map((entry) {
      final delay = entry.key * 0.12;
      final itemAnim = CurvedAnimation(
        parent: _ctrl,
        curve: Interval(delay, (delay + 0.5).clamp(0, 1),
            curve: Curves.easeOutBack),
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
              icon: entry.value.icon,
              iconWidget: entry.value.iconWidget,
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
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['gguf'],
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    if (file.path == null) return;
    if (!context.mounted) return;

    final state = context.read<ModelsState>();
    final local = LocalModel(
      modelId: 'local/${file.name}',
      filename: file.name,
      localPath: file.path!,
      size: file.size,
      downloadedAt: DateTime.now(),
    );
    state.addLocalModel(local);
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
  final List<List<dynamic>>? icon;
  final Widget? iconWidget;
  final VoidCallback onTap;

  const _FabItem({
    required this.label,
    required this.sublabel,
    this.icon,
    this.iconWidget,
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
    return ScaleTransition(
      scale: Tween<double>(begin: 1.0, end: 0.94)
          .animate(CurvedAnimation(parent: _press, curve: Curves.easeOut)),
      child: GestureDetector(
        onTap: _handleTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Builder(builder: (context) {
              final c = BudsColors.of(context);
              return Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                color: c.surfaceHigh.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: c.border.withValues(alpha: 0.8), width: 1),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  widget.iconWidget != null
                    ? SizedBox(
                        width: 40,
                        height: 40,
                        child: Center(child: widget.iconWidget!),
                      )
                    : Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: BudsColors.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Center(
                          child: HugeIcon(
                              icon: widget.icon!,
                              color: BudsColors.primary,
                              size: 20),
                        ),
                      ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.label,
                        style: GoogleFonts.poppins(
                          color: c.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        widget.sublabel,
                        style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  HugeIcon(
                    icon: HugeIcons.strokeRoundedArrowRight01,
                    color: c.textMuted,
                    size: 16,
                  ),
                ],
              ),
            );
            }),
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
    setState(() => _searching = true);
    try {
      final token = context.read<SettingsState>().hfToken;
      final r = await _api.searchModels(q, hfToken: token);
      if (mounted) setState(() => _results = r);
    } catch (_) {} finally {
      if (mounted) setState(() => _searching = false);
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
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: Row(
              children: [
                SvgPicture.asset('assets/hf_logo.svg', width: 34, height: 34),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Hugging Face',
                      style: GoogleFonts.poppins(
                        color: c.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Search GGUF models',
                      style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11),
                    ),
                  ],
                ),
              ],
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
                        hintText: 'Search models...',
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
                        SvgPicture.asset('assets/hf_logo.svg', width: 48, height: 48),
                        const SizedBox(height: 12),
                        Text(
                          'No results found',
                          style: GoogleFonts.poppins(color: c.textMuted, fontSize: 14),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    controller: sc,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    itemCount: _results.length,
                    itemBuilder: (_, i) => _HfResultCard(model: _results[i]),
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
    final c = BudsColors.of(context);
    final parts = model.id.split('/');
    final repoName = parts.length > 1 ? parts.last : model.id;
    final ownerName = parts.length > 1 ? parts.first : '';
    final visibleTags = model.tags.where((t) => !t.contains(':')).take(4).toList();

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(24, 0, 24, MediaQuery.of(context).padding.bottom + 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 20),
                child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(color: c.border, borderRadius: BorderRadius.circular(2)),
                ),
              ),
            ),
            Row(
              children: [
                SvgPicture.asset('assets/hf_logo.svg', width: 44, height: 44),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(repoName,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 17, fontWeight: FontWeight.w700)),
                      if (ownerName.isNotEmpty)
                        Text(ownerName,
                            style: GoogleFonts.poppins(color: const Color(0xFF8B6000), fontSize: 11, fontWeight: FontWeight.w500)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            _DetailRow(icon: HugeIcons.strokeRoundedDownload01, label: 'Downloads', value: _fmtCount(model.downloads)),
            _DetailRow(icon: HugeIcons.strokeRoundedFavourite, label: 'Likes', value: _fmtCount(model.likes)),
            _DetailRow(icon: HugeIcons.strokeRoundedCode, label: 'Format', value: 'GGUF'),
            _DetailRow(icon: HugeIcons.strokeRoundedLink01, label: 'Repository', value: model.id),
            if (visibleTags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HugeIcon(icon: HugeIcons.strokeRoundedTag01, color: c.textMuted, size: 16),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 90,
                      child: Text('Tags',
                          style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w500)),
                    ),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: visibleTags.map((t) => Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: BudsColors.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(t,
                              style: GoogleFonts.poppins(color: BudsColors.primary, fontSize: 10)),
                        )).toList(),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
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
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.surfaceHigh,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: BudsColors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: BudsColors.primary.withValues(alpha: 0.2)),
              ),
              child: Center(
                child: Text(
                  repoName.isNotEmpty ? repoName[0].toUpperCase() : '?',
                  style: GoogleFonts.poppins(
                    color: BudsColors.primary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(repoName,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                  if (ownerName.isNotEmpty)
                    Text(ownerName,
                        style: GoogleFonts.poppins(color: c.textMuted, fontSize: 11)),
                  Row(
                    children: [
                      HugeIcon(icon: HugeIcons.strokeRoundedDownload01, color: c.textMuted, size: 11),
                      const SizedBox(width: 3),
                      Text('${_fmtCount(model.downloads)} downloads',
                          style: GoogleFonts.poppins(color: c.textMuted, fontSize: 10)),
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
                          state.downloadBestVariant(model.id, modelName: model.id.split('/').last);
                        },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      color: busy ? c.surfaceHigh : BudsColors.primary,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: busy ? c.border : BudsColors.primary),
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
    setState(() {
      _testing = true;
      _connected = null;
    });
    final ok = await RemoteLlmService().testConnection(addr);
    if (mounted) setState(() {
      _testing = false;
      _connected = ok;
    });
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
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.border,
                borderRadius: BorderRadius.circular(2),
              ),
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
          if (_connected != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  HugeIcon(
                    icon: _connected!
                        ? HugeIcons.strokeRoundedTick01
                        : HugeIcons.strokeRoundedAlert02,
                    color: _connected! ? BudsColors.success : BudsColors.error,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _connected!
                        ? 'Server reachable'
                        : 'Could not reach server',
                    style: GoogleFonts.poppins(
                      color:
                          _connected! ? BudsColors.success : BudsColors.error,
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
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Test Connection'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    final addr = _ctrl.text.trim();
                    if (addr.isEmpty) return;
                    context
                        .read<SettingsState>()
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
