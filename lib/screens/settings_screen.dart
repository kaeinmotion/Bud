import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import '../app/colors.dart';
import '../app/constants.dart';
import '../services/bud_storage.dart';
import '../services/conversation_store.dart';
import '../state/chat_state.dart';
import '../state/settings_state.dart';
import '../widgets/app_drawer.dart';
import '../widgets/bud_toast.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import 'app_info_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _contextCtrl;

  @override
  void initState() {
    super.initState();
    final s = context.read<SettingsState>();
    _contextCtrl = TextEditingController(text: s.contextSize.toString());
  }

  @override
  void dispose() {
    _contextCtrl.dispose();
    super.dispose();
  }

  Future<void> _save(BuildContext ctx, SettingsState s) async {
    final n = int.tryParse(_contextCtrl.text);
    if (n != null && n > 0) s.set((x) => x.contextSize = n);
    await s.save();
    if (ctx.mounted) BudToast.show(ctx, 'Settings saved');
  }

  @override
  Widget build(BuildContext context) {
    return GradientScaffold(
      appBar: AppBar(
        leading: Builder(
          builder: (ctx) => IconButton(
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedMenu01,
              color: BudsColors.of(context).textPrimary,
              size: 24,
            ),
            onPressed: () => Scaffold.of(ctx).openDrawer(),
          ),
        ),
        title: Text('Settings',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      drawer: const AppDrawer(active: DrawerItem.settings),
      body: Consumer<SettingsState>(
        builder: (ctx, s, __) => ListView(
          padding: EdgeInsets.only(
              top: MediaQuery.of(context).padding.top + kToolbarHeight + 8,
              bottom: 40),
          children: [
            const _SectionHeader('Model Init'),
            _ModelInitSection(s, _contextCtrl),
            const _SectionHeader('Generation'),
            _GenerationSection(s),
            const _SectionHeader('Advanced'),
            _AdvancedSection(s),
            const _SectionHeader('Memory'),
            _MemorySection(s),
            const _SectionHeader('Model Loading'),
            _ModelLoadingSection(s),
            const _SectionHeader('App'),
            _AppSettingsSection(s),
            const _SectionHeader('Persona'),
            _PersonaSection(s),
            const _SectionHeader('API'),
            _ApiSection(s),
            const _SectionHeader('Cache & Storage'),
            _CacheSection(),
            const _SectionHeader('Export'),
            _ExportSection(),
            if (!kReleaseMode) const _SectionHeader('Debug'),
            if (!kReleaseMode) _DebugLogSection(),
            const _SectionHeader('Danger Zone', danger: true),
            _DangerZoneSection(s: s, contextCtrl: _contextCtrl, onSave: () => _save(ctx, s)),
          ],
        ),
      ),
    );
  }
}

// ── Helpers ────────────────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final String title;
  final bool danger;
  const _SectionHeader(this.title, {this.danger = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 6),
      child: Text(
        title.toUpperCase(),
        style: GoogleFonts.poppins(
          color: danger ? BudsColors.error : BudsColors.of(context).textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

ButtonStyle _outlinedButtonStyle(BuildContext context) {
  final c = BudsColors.of(context);
  return OutlinedButton.styleFrom(
    backgroundColor: c.surfaceHigh,
    foregroundColor: BudsColors.primary,
    side: const BorderSide(color: BudsColors.primary),
    padding: const EdgeInsets.symmetric(vertical: 14),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
}

Widget _label(BuildContext context, String text) => Text(
      text,
      style: GoogleFonts.poppins(
          color: BudsColors.of(context).textPrimary, fontSize: 14),
    );

Widget _sublabel(BuildContext context, String text) => Text(
      text,
      style: GoogleFonts.poppins(
          color: BudsColors.of(context).textMuted, fontSize: 12),
    );

class _SegmentedRow extends StatelessWidget {
  final List<String> options;
  final String selected;
  final ValueChanged<String> onChanged;

  const _SegmentedRow({
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Row(
      children: options.map((o) {
        final active = o == selected;
        return Expanded(
          child: GestureDetector(
            onTap: () => onChanged(o),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: active ? BudsColors.primary : c.surfaceHigh,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active ? BudsColors.primary : c.border,
                ),
              ),
              child: Center(
                child: Text(
                  o,
                  style: GoogleFonts.poppins(
                    color: active ? Colors.white : c.textMuted,
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

class _SliderRow extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _label(context, label),
            Text(
              value.toInt().toString(),
              style: GoogleFonts.poppins(
                  color: BudsColors.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions ?? (max - min).toInt(),
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _SwitchRow extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SwitchRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Expanded(child: _label(context, label)),
          Switch.adaptive(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _DropdownRow extends StatelessWidget {
  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;

  const _DropdownRow({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Expanded(child: _label(context, label)),
          DropdownButton<String>(
            value: value,
            dropdownColor: c.surfaceHigh,
            style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13),
            underline: const SizedBox.shrink(),
            items: options
                .map((o) => DropdownMenuItem(value: o, child: Text(o)))
                .toList(),
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ],
      ),
    );
  }
}

// ── Sections ────────────────────────────────────────────────────────────────────

class _ModelInitSection extends StatelessWidget {
  final SettingsState s;
  final TextEditingController contextCtrl;
  const _ModelInitSection(this.s, this.contextCtrl);

  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(context, 'Compute Backend'),
          const SizedBox(height: 8),
          _SegmentedRow(
            options: const ['Auto', 'Metal', 'CPU'],
            selected: s.computeBackend == 'auto'
                ? 'Auto'
                : s.computeBackend == 'metal'
                    ? 'Metal'
                    : 'CPU',
            onChanged: (v) => s.set((x) => x.computeBackend = v.toLowerCase()),
          ),
          const SizedBox(height: 16),
          _SliderRow(
            label: 'GPU Layers',
            value: s.gpuLayers,
            min: 0,
            max: 100,
            onChanged: (v) => s.set((x) => x.gpuLayers = v),
          ),
          const SizedBox(height: 8),
          _label(context, 'Context Size'),
          const SizedBox(height: 8),
          TextField(
            keyboardType: TextInputType.number,
            controller: contextCtrl,
            style: GoogleFonts.poppins(
                color: BudsColors.of(context).textPrimary, fontSize: 14),
            decoration: const InputDecoration(hintText: '2048'),
          ),
          if (Platform.isIOS) ...[
            const SizedBox(height: 6),
            Text(
              'Lower if loading fails',
              style: GoogleFonts.poppins(
                  color: BudsColors.of(context).textMuted, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }
}

class _AdvancedSection extends StatelessWidget {
  final SettingsState s;
  const _AdvancedSection(this.s);

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
      padding: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          title: _label(context, 'Advanced'),
          leading: HugeIcon(
            icon: HugeIcons.strokeRoundedSettings02,
            color: c.textMuted,
            size: 20,
          ),
          children: [
            _SliderRow(
              label: 'Batch Size',
              value: s.batchSize,
              min: 1,
              max: 2048,
              divisions: 2047,
              onChanged: (v) => s.set((x) => x.batchSize = v),
            ),
            _SliderRow(
              label: 'Physical Batch Size',
              value: s.physicalBatchSize,
              min: 1,
              max: 2048,
              divisions: 2047,
              onChanged: (v) => s.set((x) => x.physicalBatchSize = v),
            ),
            _SliderRow(
              label: 'CPU Threads',
              value: s.cpuThreads,
              min: 1,
              max: 16,
              onChanged: (v) => s.set((x) => x.cpuThreads = v),
            ),
            _SliderRow(
              label: 'Image Max Tokens',
              value: s.imageMaxTokens,
              min: 0,
              max: 4096,
              divisions: 256,
              onChanged: (v) => s.set((x) => x.imageMaxTokens = v),
            ),
            const SizedBox(height: 8),
            _label(context, 'Flash Attention'),
            const SizedBox(height: 8),
            _SegmentedRow(
              options: const ['Auto', 'On', 'Off'],
              selected: s.flashAttention == 'auto'
                  ? 'Auto'
                  : s.flashAttention == 'on'
                      ? 'On'
                      : 'Off',
              onChanged: (v) =>
                  s.set((x) => x.flashAttention = v.toLowerCase()),
            ),
            const SizedBox(height: 12),
            _DropdownRow(
              label: 'Key Cache Type',
              value: s.keyCacheType,
              options: kCacheTypeOptions,
              onChanged: (v) => s.set((x) => x.keyCacheType = v),
            ),
            _DropdownRow(
              label: 'Value Cache Type',
              value: s.valueCacheType,
              options: kCacheTypeOptions,
              onChanged: (v) => s.set((x) => x.valueCacheType = v),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemorySection extends StatelessWidget {
  final SettingsState s;
  const _MemorySection(this.s);

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          _SwitchRow(
            label: 'Memory Lock',
            value: s.useMemoryLock,
            onChanged: (v) => s.set((x) => x.useMemoryLock = v),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Memory Mapping',
            value: s.memoryMapping,
            onChanged: (v) => s.set((x) => x.memoryMapping = v),
          ),
        ],
      ),
    );
  }
}

class _ModelLoadingSection extends StatelessWidget {
  final SettingsState s;
  const _ModelLoadingSection(this.s);

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          _SwitchRow(
            label: 'Auto Offload/Load',
            value: s.autoOffload,
            onChanged: (v) => s.set((x) => x.autoOffload = v),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Auto-navigate to Chat',
            value: s.autoNavigateToChat,
            onChanged: (v) => s.set((x) => x.autoNavigateToChat = v),
          ),
        ],
      ),
    );
  }
}

class _AppSettingsSection extends StatelessWidget {
  final SettingsState s;
  const _AppSettingsSection(this.s);

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Expanded(child: _label(context, 'Language')),
                DropdownButton<String>(
                  value: s.languageCode,
                  dropdownColor: c.surfaceHigh,
                  style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 13),
                  underline: const SizedBox.shrink(),
                  items: kSupportedLocales
                      .map((l) => DropdownMenuItem(
                            value: l.$2,
                            child: Text(l.$1),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) s.set((x) => x.languageCode = v);
                  },
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Dark Theme',
            value: s.isDarkTheme,
            onChanged: (v) => s.set((x) => x.isDarkTheme = v),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Display Memory Usage',
            value: s.displayMemoryUsage,
            onChanged: (v) => s.set((x) => x.displayMemoryUsage = v),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Haptics',
            value: s.hapticFeedback,
            onChanged: (v) => s.set((x) => x.hapticFeedback = v),
          ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _label(context, 'Font Size'),
                    Text(
                      '${s.fontSize.toInt()}pt',
                      style: GoogleFonts.poppins(
                          color: BudsColors.primary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                Slider(
                  value: s.fontSize.clamp(12.0, 20.0),
                  min: 12,
                  max: 20,
                  divisions: 8,
                  onChanged: (v) => s.set((x) => x.fontSize = v),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Show Tokens/sec',
            value: s.showTokensPerSec,
            onChanged: (v) => s.set((x) => x.showTokensPerSec = v),
          ),
          Divider(height: 1, color: c.border),
          _SwitchRow(
            label: 'Auto-clear Chat',
            value: s.autoClearChat,
            onChanged: (v) => s.set((x) => x.autoClearChat = v),
          ),
          Divider(height: 1, color: c.border),
          InkWell(
            onTap: () => AppInfoScreen.showTerms(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Expanded(child: _label(context, 'Terms of Use')),
                  HugeIcon(
                    icon: HugeIcons.strokeRoundedArrowRight01,
                    color: c.textMuted,
                    size: 16,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ApiSection extends StatelessWidget {
  final SettingsState s;
  const _ApiSection(this.s);

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return FloatingCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                HugeIcon(icon: HugeIcons.strokeRoundedKey01, color: c.textMuted, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _label(context, 'HuggingFace Token'),
                      _sublabel(context, s.hfToken != null ? 'Saved' : 'Not set'),
                    ],
                  ),
                ),
                FilledButton(
                  onPressed: () => _showTokenSheet(context, s),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text('Set Token', style: GoogleFonts.poppins(fontSize: 13)),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _label(context, 'Remote Timeout'),
                    Text(
                      '${s.remoteModelTimeoutSecs}s',
                      style: GoogleFonts.poppins(
                          color: BudsColors.primary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                Slider(
                  value: s.remoteModelTimeoutSecs.toDouble().clamp(15.0, 120.0),
                  min: 15,
                  max: 120,
                  divisions: 21,
                  onChanged: (v) => s.set((x) => x.remoteModelTimeoutSecs = v.toInt()),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showTokenSheet(BuildContext context, SettingsState s) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: BudsColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _TokenSheet(s: s),
    );
  }
}

class _TokenSheet extends StatefulWidget {
  final SettingsState s;
  const _TokenSheet({required this.s});

  @override
  State<_TokenSheet> createState() => _TokenSheetState();
}

class _TokenSheetState extends State<_TokenSheet> {
  final _ctrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ctrl.text = widget.s.hfToken ?? '';
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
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
          Text('HuggingFace Token',
              style: GoogleFonts.poppins(
                  color: c.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('huggingface.co › Settings › Access Tokens',
              style: GoogleFonts.poppins(color: c.textMuted, fontSize: 12)),
          const SizedBox(height: 16),
          TextField(
            controller: _ctrl,
            obscureText: true,
            style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 14),
            decoration: const InputDecoration(hintText: 'hf_xxxxxxxxxxxx'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _ctrl.text.trim().isEmpty
                  ? null
                  : () async {
                      await widget.s.setHfToken(_ctrl.text);
                      if (context.mounted) Navigator.pop(context);
                    },
              child: const Text('Save Token'),
            ),
          ),
        ],
      ),
    );
  }
}

class _GenerationSection extends StatelessWidget {
  final SettingsState s;
  const _GenerationSection(this.s);

  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _GenerationSlider(
            label: 'Top-P',
            value: s.defaultTopP,
            min: 0.0,
            max: 1.0,
            divisions: 100,
            display: s.defaultTopP.toStringAsFixed(2),
            onChanged: (v) => s.set((x) => x.defaultTopP = v),
          ),
          _GenerationSlider(
            label: 'Top-K',
            value: s.defaultTopK.toDouble(),
            min: 1,
            max: 100,
            divisions: 99,
            display: s.defaultTopK.toString(),
            onChanged: (v) => s.set((x) => x.defaultTopK = v.toInt()),
          ),
          _GenerationSlider(
            label: 'Repeat Penalty',
            value: s.defaultRepeatPenalty,
            min: 1.0,
            max: 1.5,
            divisions: 50,
            display: s.defaultRepeatPenalty.toStringAsFixed(2),
            onChanged: (v) => s.set((x) => x.defaultRepeatPenalty = v),
          ),
          _GenerationSlider(
            label: 'Min-P',
            value: s.defaultMinP,
            min: 0.0,
            max: 0.2,
            divisions: 40,
            display: s.defaultMinP.toStringAsFixed(3),
            onChanged: (v) => s.set((x) => x.defaultMinP = v),
          ),
          const SizedBox(height: 4),
          _sublabel(context, 'Active bud overrides these values'),
        ],
      ),
    );
  }
}

class _GenerationSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final ValueChanged<double> onChanged;

  const _GenerationSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _label(context, label),
            Text(
              display,
              style: GoogleFonts.poppins(
                  color: BudsColors.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _PersonaSection extends StatefulWidget {
  final SettingsState s;
  const _PersonaSection(this.s);

  @override
  State<_PersonaSection> createState() => _PersonaSectionState();
}

class _PersonaSectionState extends State<_PersonaSection> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.s.globalSystemPrompt);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: TextField(
        controller: _ctrl,
        minLines: 3,
        maxLines: 8,
        style: GoogleFonts.poppins(
            color: BudsColors.of(context).textPrimary, fontSize: 14),
        decoration: InputDecoration(
          hintText: 'Global context for every bud',
          hintStyle: GoogleFonts.poppins(
              color: BudsColors.of(context).textMuted, fontSize: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: BudsColors.of(context).border, width: 0.8),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: BudsColors.of(context).border, width: 0.8),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: BudsColors.primary, width: 1.2),
          ),
          contentPadding: const EdgeInsets.all(12),
        ),
        onChanged: (val) => widget.s.set((x) => x.globalSystemPrompt = val),
      ),
    );
  }
}

class _CacheSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          icon: const HugeIcon(
            icon: HugeIcons.strokeRoundedDelete01,
            color: Colors.white,
            size: 18,
          ),
          label: const Text('Clear Shortcuts Cache'),
          onPressed: () async {
            await context.read<SettingsState>().clearCache();
            if (context.mounted) BudToast.show(context, 'Cache cleared');
          },
        ),
      ),
    );
  }
}

class _ExportSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          icon: const HugeIcon(
            icon: HugeIcons.strokeRoundedShare01,
            color: Colors.white,
            size: 18,
          ),
          label: const Text('Export Chats'),
          onPressed: () => _export(context),
        ),
      ),
    );
  }

  Future<void> _export(BuildContext context) async {
    final chatState = context.read<ChatState>();
    final history = chatState.history;
    final current = chatState.messages;

    final allConversations = <Map<String, dynamic>>[];
    if (current.isNotEmpty) {
      allConversations.add({
        'title': 'Current',
        'messages': current.map((m) => {'role': m.role.name, 'content': m.content}).toList(),
      });
    }
    for (final conv in history) {
      final msgs = await ConversationStore.loadMessages(conv.id);
      allConversations.add({
        'title': conv.title,
        'createdAt': conv.createdAt.toIso8601String(),
        'messages': msgs.map((m) => {'role': m.role.name, 'content': m.content}).toList(),
      });
    }

    if (allConversations.isEmpty) {
      if (context.mounted) BudToast.show(context, 'No chats to export');
      return;
    }

    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/buds_chats.json');
    await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(allConversations));

    await Share.shareXFiles(
      [XFile(file.path)],
      subject: 'Buds Chat Export',
    );
  }
}

class _DebugLogSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          style: _outlinedButtonStyle(context),
          icon: const HugeIcon(
            icon: HugeIcons.strokeRoundedBug01,
            color: BudsColors.primary,
            size: 18,
          ),
          label: const Text('View Debug Log'),
          onPressed: () => _showLog(context),
        ),
      ),
    );
  }

  Future<void> _showLog(BuildContext context) async {
    final file = await BudStorage.budDir.then(
      (d) => File('${d.path}/debug.log'),
    );
    final content = await file.exists()
        ? await file.readAsString()
        : 'No debug.log found yet.\nTry loading a model first.';
    if (!context.mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: BudsColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (_, ctrl) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: BudsColors.of(context).border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text('Debug Log',
                        style: GoogleFonts.poppins(
                            fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                  TextButton(
                    onPressed: () async {
                      if (await file.exists()) await file.delete();
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: const Text('Clear'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: SingleChildScrollView(
                  controller: ctrl,
                  child: SelectableText(
                    content,
                    style: GoogleFonts.robotoMono(
                      fontSize: 11,
                      color: BudsColors.of(context).textPrimary,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DangerZoneSection extends StatelessWidget {
  final SettingsState s;
  final TextEditingController contextCtrl;
  final VoidCallback onSave;
  const _DangerZoneSection({required this.s, required this.contextCtrl, required this.onSave});

  @override
  Widget build(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        children: [
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: onSave,
              child: Text('Save Settings',
                  style: GoogleFonts.poppins(fontSize: 15, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: BudsColors.error),
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedRefresh, color: Colors.white, size: 18),
              label: Text('Reset Defaults',
                  style: GoogleFonts.poppins(fontSize: 14, fontWeight: FontWeight.w500)),
              onPressed: () async {
                await s.resetToOptimal();
                contextCtrl.text = s.contextSize.toString();
                if (context.mounted) BudToast.show(context, 'Reset to optimal');
              },
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF7B0000)),
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedDelete02, color: Colors.white, size: 18),
              label: Text('Reset Everything',
                  style: GoogleFonts.poppins(fontSize: 14, fontWeight: FontWeight.w500)),
              onPressed: () => _confirmResetAll(context),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmResetAll(BuildContext context) async {
    final c = BudsColors.of(context);
    final confirmed = await showModalBottomSheet<bool>(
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
                    width: 36, height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(color: c.border, borderRadius: BorderRadius.circular(2)),
                  ),
                ),
                Text('Reset Everything?',
                    style: GoogleFonts.poppins(color: c.textPrimary, fontSize: 17, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                Text(
                  'Deletes all models, history, and settings. Cannot be undone.',
                  style: GoogleFonts.poppins(color: c.textMuted, fontSize: 13, height: 1.5),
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
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF7B0000)),
                        onPressed: () => Navigator.pop(context, true),
                        child: Text('Delete All', style: GoogleFonts.poppins()),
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
    if (confirmed != true || !context.mounted) return;

    await context.read<ChatState>().stopGeneration().catchError((_) {});
    await s.resetAll();

    if (context.mounted) {
      contextCtrl.text = s.contextSize.toString();
      BudToast.show(context, 'All data deleted. Restart to complete.',
          duration: const Duration(seconds: 4));
    }
  }
}
