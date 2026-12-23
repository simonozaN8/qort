import 'dart:math';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../../core/widgets/qort_form_help.dart';
import '../tournament/stage_mode.dart';
import '../tournament/stage_setup.dart';
import 'match_plan_view.dart' show PlanActions, PlanNotice;
import 'stage_fields.dart';

/// Turnyro eigos pasirinkimas iš šablonų. Grąžina pasirinkimą, nieko
/// neįrašydamas.
class StageTemplateScreen extends StatefulWidget {
  const StageTemplateScreen({
    super.key,
    required this.division,
    required this.players,
    required this.existing,
    this.otherDivisions = const [],
  });

  final String division;

  /// Kiek dalyvių tikimasi: nuo to priklauso siūlomi skaičiai.
  final int players;

  /// Kiek etapų bus pakeista.
  final int existing;

  /// Kiti divizionai, kuriuose mačų dar nėra.
  final List<String> otherDivisions;

  static Future<({StagePreset preset, bool allDivisions})?> open(
    BuildContext context, {
    required String division,
    required int players,
    required int existing,
    List<String> otherDivisions = const [],
  }) =>
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => StageTemplateScreen(
            division: division,
            players: players,
            existing: existing,
            otherDivisions: otherDivisions,
          ),
        ),
      );

  @override
  State<StageTemplateScreen> createState() => _StageTemplateScreenState();
}

class _StageTemplateScreenState extends State<StageTemplateScreen> {
  late int _players = max(2, widget.players);
  late StagePreset _preset =
      StagePreset.suggested(StageTemplate.groupsFinal, _players);
  bool _allDivisions = false;

  void _suggest(StageTemplate template) => setState(() {
        _preset =
            StagePreset.suggested(template, _players, mode: _preset.mode);
      });

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(title: const Text('Kaip vyks turnyras')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.existing > 0)
            const PlanNotice('Dabartiniai etapai bus pakeisti naujais.'),
          StageField(
            label: 'Kiek dalyvių tikitės?',
            help: 'Pagal tai pasiūlysime, kiek reikia grupių. Tikslų skaičių '
                'sistema paims sudarant mačus.',
            child: StageNumber(
              value: _players,
              min: 2,
              onChanged: (v) {
                _players = v;
                _suggest(_preset.template);
              },
            ),
          ),
          const SizedBox(height: 16),
          for (final t in StageTemplate.values) _tile(t),
        ],
      ),
      bottomNavigationBar: PlanActions(
        label: 'Naudoti: ${_preset.template.title}',
        onConfirm: () => Navigator.pop(
          context,
          (preset: _preset, allDivisions: _allDivisions),
        ),
      ),
    );
  }

  Widget _tile(StageTemplate t) {
    final p = context.qortPalette;
    final selected = t == _preset.template;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: QortTheme.card(p).copyWith(
        border: Border.all(
          color: selected ? p.primary : p.border,
          width: selected ? 2 : 1,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              onTap: selected ? null : () => _suggest(t),
              selected: selected,
              leading: Icon(
                selected ? LucideIcons.checkCircle2 : LucideIcons.circle,
                color: selected ? p.primary : p.textSecondary,
              ),
              title: Text(
                t.title,
                style: TextStyle(
                  color: p.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                t.description,
                style: TextStyle(color: p.textSecondary, height: 1.35),
              ),
            ),
            if (selected)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _options(t),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _options(StageTemplate t) {
    final p = context.qortPalette;
    final stages = _preset.build(widget.division, 'x');
    final flows = stageFlows(stages, _players);
    final problems = stageProblems(stages, flows);
    void change(StagePreset next) => setState(() => _preset = next);
    Widget toggle(String title, bool value, ValueChanged<bool> onChanged) =>
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: TextStyle(color: p.textPrimary)),
          value: value,
          onChanged: onChanged,
        );
    return [
      if (t.hasGroups)
        StageField(
          label: 'Kiek grupių?',
          help: QortFormHelpTexts.stageGroupCount,
          child: StageNumber(
            value: _preset.groups,
            max: 26,
            onChanged: (v) => change(_preset.copyWith(groups: v)),
          ),
        ),
      if (t == StageTemplate.rotating) ...[
        StageField(
          label: 'Kiek ratų?',
          help: QortFormHelpTexts.stageRotationRounds,
          child: StageNumber(
            value: _preset.rounds,
            max: 20,
            onChanged: (v) => change(_preset.copyWith(rounds: v)),
          ),
        ),
        StageField(
          label: 'Kiek dienų vienam ratui?',
          help: QortFormHelpTexts.stageRotationDays,
          child: StageNumber(
            value: _preset.days,
            max: 90,
            onChanged: (v) => change(_preset.copyWith(days: v)),
          ),
        ),
      ],
      if (t.picksBest)
        StageField(
          label: t.hasGroups
              ? 'Kiek geriausių iš grupės eina į finalus?'
              : 'Kiek pirmų eina į finalus?',
          help: QortFormHelpTexts.stageAdvancing,
          child: StageNumber(
            value: _preset.advancing,
            onChanged: (v) => change(_preset.copyWith(advancing: v)),
          ),
        ),
      if (t.optionalConsolation)
        toggle(
          'Kitiems – paguodos turnyras',
          _preset.consolation,
          (v) => change(_preset.copyWith(consolation: v)),
        ),
      StageField(
        label: 'Kas įveda rezultatus?',
        help: QortFormHelpTexts.stageScheduling,
        child: StageDropdown<StageMode>(
          value: _preset.mode,
          options: {for (final m in StageMode.values) m: m.title},
          onChanged: (v) => change(_preset.copyWith(mode: v)),
        ),
      ),
      if (widget.otherDivisions.isNotEmpty)
        toggle(
          'Taip pat ir kituose divizionuose: '
          '${widget.otherDivisions.join(', ')}',
          _allDivisions,
          (v) => setState(() => _allDivisions = v),
        ),
      const SizedBox(height: 16),
      Text(
        'Kaip vyks',
        style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w600),
      ),
      for (final (i, s) in stages.indexed)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text.rich(
            TextSpan(
              style: TextStyle(color: p.textSecondary, height: 1.4),
              children: [
                TextSpan(
                  text: '${i + 1}. ${s['name']}. ',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextSpan(
                  text: describeStage(s, stages, flows[s['id']]!).join(' '),
                ),
              ],
            ),
          ),
        ),
      if (problems.isNotEmpty) const SizedBox(height: 12),
      for (final text in {for (final list in problems.values) ...list})
        PlanNotice(text),
    ];
  }
}
