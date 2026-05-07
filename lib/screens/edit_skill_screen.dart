import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../app/colors.dart';
import '../models/bud_skill.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';

class EditSkillScreen extends StatefulWidget {
  final BudSkill? skill; // null = create new
  const EditSkillScreen({super.key, this.skill});

  @override
  State<EditSkillScreen> createState() => _EditSkillScreenState();
}

class _EditSkillScreenState extends State<EditSkillScreen> {
  final _formKey      = GlobalKey<FormState>();
  final _nameCtrl     = TextEditingController();
  final _toolCtrl     = TextEditingController();
  final _descCtrl     = TextEditingController();
  final _urlCtrl      = TextEditingController();
  final _hintCtrl     = TextEditingController();
  String _method      = 'GET';
  bool _autoTool      = true; // auto-derive toolName from name

  @override
  void initState() {
    super.initState();
    final s = widget.skill;
    if (s != null) {
      _nameCtrl.text  = s.name;
      _toolCtrl.text  = s.toolName;
      _descCtrl.text  = s.description;
      _urlCtrl.text   = s.url;
      _hintCtrl.text  = s.paramHints ?? '';
      _method         = s.method;
      _autoTool       = false;
    }
    _nameCtrl.addListener(_onNameChanged);
  }

  void _onNameChanged() {
    if (!_autoTool) return;
    final derived = _nameCtrl.text
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), '')
        .replaceAll(RegExp(r'\s+'), '_');
    _toolCtrl.text = derived;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _toolCtrl.dispose();
    _descCtrl.dispose();
    _urlCtrl.dispose();
    _hintCtrl.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    HapticFeedback.mediumImpact();
    final skill = BudSkill(
      id: widget.skill?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
      name: _nameCtrl.text.trim(),
      toolName: _toolCtrl.text.trim(),
      description: _descCtrl.text.trim(),
      method: _method,
      url: _urlCtrl.text.trim(),
      paramHints: _hintCtrl.text.trim().isEmpty ? null : _hintCtrl.text.trim(),
    );
    Navigator.pop(context, skill);
  }

  @override
  Widget build(BuildContext context) {
    final c      = BudsColors.of(context);
    final topPad = MediaQuery.of(context).padding.top + kToolbarHeight;
    final isNew  = widget.skill == null;

    return GradientScaffold(
      appBar: AppBar(
        leading: TextButton(
          style: TextButton.styleFrom(
            padding: const EdgeInsets.only(left: 16),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => Navigator.pop(context, null),
          child: Text('Cancel',
              style: GoogleFonts.poppins(fontSize: 15, color: c.textMuted)),
        ),
        leadingWidth: 80,
        title: Text(isNew ? 'New Skill' : 'Edit Skill',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton(
              onPressed: _save,
              child: Text('Save',
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: BudsColors.primary,
                  )),
            ),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: topPad + 20)),

            _sectionHeader('Identity', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FloatingCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _label('Skill Name', c),
                      const SizedBox(height: 6),
                      _field(_nameCtrl, 'e.g. Weather Checker', required: true),
                      _divider(c),
                      _label('Tool Trigger', c),
                      const SizedBox(height: 6),
                      _field(
                        _toolCtrl,
                        'e.g. check_weather',
                        required: true,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[a-z0-9_]')),
                        ],
                        onChanged: (_) => _autoTool = false,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 16)),

            _sectionHeader('Behavior', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FloatingCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _label('Description', c),
                      const SizedBox(height: 6),
                      _field(_descCtrl,
                          'e.g. Gets current weather for a given city.',
                          required: true, minLines: 2, maxLines: 4),
                      _divider(c),
                      _label('Param Hints (optional)', c),
                      const SizedBox(height: 6),
                      _field(_hintCtrl, 'e.g. city: city name, units: metric'),
                    ],
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 16)),

            _sectionHeader('Request', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FloatingCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _label('Method', c),
                      const SizedBox(height: 8),
                      Row(
                        children: ['GET', 'POST'].map((m) {
                          final selected = _method == m;
                          return Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: GestureDetector(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _method = m);
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 6),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? BudsColors.primary
                                      : c.surfaceHigh,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  m,
                                  style: GoogleFonts.poppins(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: selected ? Colors.white : c.textMuted,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      _divider(c),
                      _label('URL', c),
                      const SizedBox(height: 6),
                      _field(_urlCtrl,
                          'https://api.example.com/endpoint',
                          required: true,
                          keyboardType: TextInputType.url),
                    ],
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 48)),
          ],
        ),
      ),
    );
  }

  SliverToBoxAdapter _sectionHeader(String text, BudsColors c) =>
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(
            text.toUpperCase(),
            style: GoogleFonts.poppins(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: c.textMuted,
              letterSpacing: 0.8,
            ),
          ),
        ),
      );

  Widget _label(String text, BudsColors c) => Text(
        text,
        style: GoogleFonts.poppins(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: c.textMuted,
          letterSpacing: 0.3,
        ),
      );

  Widget _divider(BudsColors c) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Divider(height: 1, color: c.border),
      );

  Widget _field(
    TextEditingController ctrl,
    String hint, {
    bool required = false,
    int minLines = 1,
    int maxLines = 1,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    ValueChanged<String>? onChanged,
  }) {
    final c = BudsColors.of(context);
    return TextFormField(
      controller: ctrl,
      minLines: minLines,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      onChanged: onChanged,
      style: GoogleFonts.poppins(fontSize: 14, color: c.textPrimary),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: GoogleFonts.poppins(fontSize: 14, color: c.textMuted),
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        isDense: true,
        contentPadding: EdgeInsets.zero,
      ),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
          : null,
    );
  }
}
