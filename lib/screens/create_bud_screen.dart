import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:provider/provider.dart';
import '../app/bud_icons.dart';
import '../app/colors.dart';
import '../models/bud_persona.dart';
import '../models/bud_skill.dart';
import '../services/skill_service.dart';
import '../services/bud_repository.dart';
import '../state/buds_state.dart';
import '../widgets/floating_card.dart';
import '../widgets/gradient_scaffold.dart';
import 'edit_skill_screen.dart';

class CreateBudScreen extends StatefulWidget {
  /// Non-null = edit mode: fields pre-filled, save calls updateBud().
  final BudPersona? editBud;
  const CreateBudScreen({super.key, this.editBud});

  @override
  State<CreateBudScreen> createState() => _CreateBudScreenState();
}

class _CreateBudScreenState extends State<CreateBudScreen> {
  final _formKey      = GlobalKey<FormState>();
  final _nameCtrl     = TextEditingController();
  final _tagCtrl      = TextEditingController();
  final _aboutCtrl    = TextEditingController();
  final _promptCtrl   = TextEditingController();
  final _categoryCtrl = TextEditingController();
  String _iconKey     = 'doctor01';
  bool _saving        = false;
  List<BudSkill> _skills = [];

  bool get _isEdit => widget.editBud != null;

  @override
  void initState() {
    super.initState();
    final bud = widget.editBud;
    if (bud != null) {
      _nameCtrl.text     = bud.name;
      _tagCtrl.text      = bud.tagline;
      _aboutCtrl.text    = bud.description;
      _promptCtrl.text   = bud.systemPrompt;
      _categoryCtrl.text = bud.category;
      _iconKey           = bud.iconKey;
      SkillService.loadSkills(bud.id).then((s) {
        if (mounted) setState(() => _skills = s);
      });
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _tagCtrl.dispose();
    _aboutCtrl.dispose();
    _promptCtrl.dispose();
    _categoryCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    HapticFeedback.mediumImpact();

    final budId = _isEdit
        ? widget.editBud!.id
        : 'custom_${DateTime.now().millisecondsSinceEpoch}';

    final deviceId = await BudRepository.getOrCreateDeviceId();

    final bud = BudPersona(
      id:               budId,
      name:             _nameCtrl.text.trim(),
      iconKey:          _iconKey,
      icon:             iconFromKey(_iconKey),
      tagline:          _tagCtrl.text.trim(),
      description:      _aboutCtrl.text.trim(),
      systemPrompt:     _promptCtrl.text.trim(),
      category:         _categoryCtrl.text.trim().isEmpty ? 'General' : _categoryCtrl.text.trim(),
      accentColorValue: widget.editBud?.accentColorValue ?? BudsColors.primary.toARGB32(),
      temperature:      widget.editBud?.temperature ?? 0.7,
      maxResponseTokens: widget.editBud?.maxResponseTokens ?? 1024,
      publisherId: _isEdit ? widget.editBud!.publisherId : deviceId,
    );

    await SkillService.saveSkills(budId, _skills);

    if (!mounted) return;
    final budsState = context.read<BudsState>();
    if (_isEdit) {
      await budsState.updateBud(bud);
    } else {
      await budsState.createAndPublish(bud);
    }

    if (mounted) Navigator.pop(context);
  }

  Future<void> _addSkill() async {
    final skill = await Navigator.push<BudSkill?>(
      context,
      MaterialPageRoute(builder: (_) => const EditSkillScreen()),
    );
    if (skill != null) setState(() => _skills = [..._skills, skill]);
  }

  Future<void> _editSkill(BudSkill skill) async {
    final updated = await Navigator.push<BudSkill?>(
      context,
      MaterialPageRoute(builder: (_) => EditSkillScreen(skill: skill)),
    );
    if (updated != null) {
      setState(() => _skills =
          _skills.map((s) => s.id == updated.id ? updated : s).toList());
    }
  }

  void _deleteSkill(BudSkill skill) {
    HapticFeedback.lightImpact();
    setState(() => _skills = _skills.where((s) => s.id != skill.id).toList());
  }

  void _pickIcon() {
    final c = BudsColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.4,
        maxChildSize: 0.75,
        builder: (ctx, controller) => Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              // Handle
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: c.surfaceHigh,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Text(
                  'Choose Icon',
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
              ),
              Expanded(
                child: GridView.builder(
                  controller: controller,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 5,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 1,
                  ),
                  itemCount: budIconMap.length,
                  itemBuilder: (_, i) {
                    final key        = budIconMap.keys.elementAt(i);
                    final icon       = budIconMap.values.elementAt(i);
                    final isSelected = key == _iconKey;
                    return GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _iconKey = key);
                        Navigator.pop(ctx);
                      },
                      child: Center(
                        child: HugeIcon(
                          icon: icon,
                          color: isSelected ? BudsColors.primary : c.textMuted,
                          size: 36,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c      = BudsColors.of(context);
    final topPad = MediaQuery.of(context).padding.top + kToolbarHeight;

    return GradientScaffold(
      appBar: AppBar(
        leading: TextButton(
          style: TextButton.styleFrom(
            padding: const EdgeInsets.only(left: 16),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel',
              style: GoogleFonts.poppins(fontSize: 15, color: c.textMuted)),
        ),
        leadingWidth: 80,
        title: Text(_isEdit ? 'Edit Bud' : 'New Bud',
            style: GoogleFonts.poppins(
                fontSize: 17, fontWeight: FontWeight.w600)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton(
              onPressed: _saving ? null : _save,
              child: Text(_isEdit ? 'Save' : 'Publish',
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: _saving ? c.textMuted : BudsColors.primary,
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

            // IDENTITY
            _sectionHeader('Identity', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FloatingCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('Name', c),
                      const SizedBox(height: 6),
                      _textField(_nameCtrl, 'e.g. Nutrition Coach',
                          required: true, maxLength: 32),
                      _divider(c),
                      _fieldLabel('Tagline', c),
                      const SizedBox(height: 6),
                      _textField(_tagCtrl, 'One-line description',
                          required: true, maxLength: 80),
                    ],
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 16)),

            // CONTENT
            _sectionHeader('Content', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FloatingCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('About', c),
                      const SizedBox(height: 6),
                      _textField(_aboutCtrl,
                          'What does this bud help with?',
                          required: true, minLines: 2, maxLines: 5),
                      _divider(c),
                      _fieldLabel('System Prompt', c),
                      const SizedBox(height: 6),
                      _textField(_promptCtrl,
                          'Instructions the AI follows in every conversation',
                          required: true, minLines: 4, maxLines: 12),
                    ],
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 16)),

            // SETTINGS
            _sectionHeader('Settings', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FloatingCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Category — free text
                      _fieldLabel('Category', c),
                      const SizedBox(height: 10),
                      _textField(_categoryCtrl,
                          'e.g. Healthcare, Productivity, Education...'),
                      const SizedBox(height: 10),
                      _divider(c),

                      // Icon — grid picker
                      _fieldLabel('Icon', c),
                      const SizedBox(height: 10),
                      GestureDetector(
                        onTap: _pickIcon,
                        child: Row(
                          children: [
                            HugeIcon(
                              icon: iconFromKey(_iconKey),
                              color: BudsColors.primary,
                              size: 28,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _iconKey,
                                    style: GoogleFonts.poppins(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    'Tap to change',
                                    style: GoogleFonts.poppins(
                                      fontSize: 11,
                                      color: c.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(Icons.chevron_right,
                                size: 18, color: c.textMuted),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 16)),

            // SKILLS
            _sectionHeader('Skills', c),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    if (_skills.isNotEmpty)
                      FloatingCard(
                        padding: EdgeInsets.zero,
                        child: Column(
                          children: [
                            for (int i = 0; i < _skills.length; i++) ...[
                              _SkillRow(
                                skill: _skills[i],
                                onEdit: () => _editSkill(_skills[i]),
                                onDelete: () => _deleteSkill(_skills[i]),
                              ),
                              if (i < _skills.length - 1)
                                Divider(height: 1, indent: 16, color: c.border),
                            ],
                          ],
                        ),
                      ),
                    if (_skills.isNotEmpty) const SizedBox(height: 8),
                    FloatingCard(
                      padding: EdgeInsets.zero,
                      child: InkWell(
                        onTap: _addSkill,
                        borderRadius: BorderRadius.circular(14),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 14),
                          child: Row(
                            children: [
                              const HugeIcon(
                                icon: HugeIcons.strokeRoundedAdd01,
                                color: BudsColors.primary,
                                size: 18,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                'Add Skill',
                                style: GoogleFonts.poppins(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: BudsColors.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          'Skills are custom HTTP tools this bud can call. '
                          'The AI uses them when relevant to the conversation.',
                          style: GoogleFonts.poppins(
                              fontSize: 11, color: c.textMuted, height: 1.5),
                        ),
                      ),
                    ),
                  ],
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

  Widget _fieldLabel(String text, BudsColors c) => Text(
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

  Widget _textField(
    TextEditingController ctrl,
    String hint, {
    bool required = false,
    int? maxLength,
    int minLines = 1,
    int maxLines = 1,
  }) {
    final c = BudsColors.of(context);
    return TextFormField(
      controller: ctrl,
      minLines: minLines,
      maxLines: maxLines,
      maxLength: maxLength,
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
        counterText: '',
        isDense: true,
        contentPadding: EdgeInsets.zero,
      ),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
          : null,
    );
  }
}

class _SkillRow extends StatelessWidget {
  final BudSkill skill;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  const _SkillRow({required this.skill, required this.onEdit, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Dismissible(
      key: ValueKey(skill.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: BudsColors.error,
          borderRadius: BorderRadius.circular(14),
        ),
        child: const HugeIcon(
          icon: HugeIcons.strokeRoundedDelete01,
          color: Colors.white,
          size: 20,
        ),
      ),
      onDismissed: (_) => onDelete(),
      child: InkWell(
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              const HugeIcon(
                icon: HugeIcons.strokeRoundedCode,
                color: BudsColors.primary,
                size: 18,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      skill.name,
                      style: GoogleFonts.poppins(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                    Text(
                      skill.toolName,
                      style: GoogleFonts.poppins(
                          fontSize: 11, color: c.textMuted),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 16, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}
