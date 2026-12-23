import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/constants/match_constants.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../../core/utils/datetime_utils.dart';
import '../../core/widgets/qort_form_help.dart';
import '../tournament/match_scoring.dart';
import '../tournament/rotation/rotation.dart';
import '../tournament/stage_mode.dart';
import '../tournament/stage_setup.dart';
import 'match_plan_view.dart' show PlanNotice;
import 'stage_fields.dart';

/// Vienas etapas: suskleistas — ką jis reiškia žodžiais, išskleistas —
/// nustatymai. Reikšmes rašo tiesiai į [stage] ir praneša [onChanged].
class StageSettingsCard extends StatefulWidget {
  const StageSettingsCard({
    super.key,
    required this.stage,
    required this.stages,
    required this.flow,
    required this.started,
    required this.closed,
    required this.onChanged,
    required this.onDelete,
    required this.onPickDate,
    required this.onCreateTarget,
    this.sport,
    this.problems = const [],
    this.initiallyOpen = false,
  });

  final Map<String, dynamic> stage;

  /// Visi diviziono etapai, tarp jų ir [stage].
  final List<Map<String, dynamic>> stages;
  final StageFlow flow;

  /// Turnyro sportas: pagal jį siūlomos setų taisyklės.
  final String? sport;

  /// Mačai jau sudaryti: etapo formos nebekeisti.
  final bool started;

  /// Turnyras baigtas ar atšauktas: tik peržiūra.
  final bool closed;
  final List<String> problems;
  final bool initiallyOpen;
  final VoidCallback onChanged;
  final VoidCallback onDelete;
  final void Function(String field) onPickDate;

  /// Sukuria naują etapą ir susieja jį per [link] (`advance_to`, `drop_to`).
  final void Function(String link) onCreateTarget;

  @override
  State<StageSettingsCard> createState() => _StageSettingsCardState();
}

class _StageSettingsCardState extends State<StageSettingsCard> {
  late bool _open = widget.initiallyOpen;
  bool _more = false;
  late final _name =
      TextEditingController(text: widget.stage['name']?.toString() ?? '');

  Map<String, dynamic> get stage => widget.stage;

  @override
  void didUpdateWidget(StageSettingsCard old) {
    super.didUpdateWidget(old);
    final name = stage['name']?.toString() ?? '';
    if (name != _name.text) _name.text = name;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _set(String key, dynamic value) {
    stage[key] = value;
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final secondary = TextStyle(color: p.textSecondary, height: 1.45);
    final dates = [
      for (final key in ['start_date', 'end_date'])
        if (stage[key] != null) DateTimeUtils.formatDateOnly(stage[key]),
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: QortTheme.card(p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  stage['name']?.toString() ?? 'Etapas',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (!widget.closed)
                TextButton(
                  onPressed: () => setState(() => _open = !_open),
                  child: Text(_open ? 'Suskleisti' : 'Keisti'),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (final line in describeStage(stage, widget.stages, widget.flow))
            Text(line, style: secondary),
          if (_scoring.rule != null) Text(_scoring.rule!, style: secondary),
          Text(
            'Rezultatus įveda: '
            '${StageMode.of(stage).title.toLowerCase()}.'
            '${dates.isEmpty ? '' : ' Vyksta ${dates.join(' – ')}.'}',
            style: secondary,
          ),
          if (widget.problems.isNotEmpty && !widget.closed) ...[
            const SizedBox(height: 12),
            for (final text in widget.problems) PlanNotice(text),
          ],
          if (_open && !widget.closed) ..._settings(),
        ],
      ),
    );
  }

  List<Widget> _settings() {
    final p = context.qortPalette;
    final kind = StageKind.of(stage);
    final shape = widget.started ? null : _set;
    final many = stageGroupCount(stage) > 1;
    final linkable = kind?.linkable ?? true;
    // Besikeičiančios poros žaidžia visą divizioną vienu etapu.
    final kinds = [
      for (final k in StageKind.values)
        if (k.linkable || k == kind || widget.stages.length == 1) k,
    ];
    return [
      const Divider(height: 28),
      TextField(
        controller: _name,
        decoration: const InputDecoration(labelText: 'Pavadinimas'),
        onChanged: (v) => _set('name', v),
      ),
      if (widget.started)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            'Mačai jau sudaryti, todėl žaidimo būdo ir grupių skaičiaus '
            'pakeisti nebegalima.',
            style: TextStyle(color: p.textSecondary, height: 1.4),
          ),
        ),
      StageField(
        label: 'Kaip žaidžiama?',
        help: [
          for (final k in kinds) '${k.title}. ${k.description}',
        ].join('\n\n'),
        child: StageDropdown<StageKind>(
          value: kind,
          options: {for (final k in kinds) k: k.title},
          onChanged:
              shape == null
              ? null
              : (k) {
                  if (!k.linkable) {
                    stage['advance_to'] = 'none';
                    stage['drop_to'] = 'none';
                  }
                  shape('format', k.format);
                },
        ),
      ),
      if (kind != null && kind.hasTable)
        StageField(
          label: 'Kiek grupių?',
          help: QortFormHelpTexts.stageGroupCount,
          child: StageNumber(
            value: stageGroupCount(stage),
            max: 26,
            onChanged:
                shape == null ? null : (v) => shape('group_count', v),
          ),
        ),
      if (kind == StageKind.swiss)
        StageField(
          label: 'Kiek ratų?',
          help: QortFormHelpTexts.stageSwissRounds,
          child: StageDropdown<int>(
            value: int.tryParse('${stage['swiss_rounds']}') ?? 0,
            options: {
              0: 'Automatiškai',
              for (var i = 2; i <= 12; i++) i: '$i',
            },
            onChanged: (v) => _set('swiss_rounds', v == 0 ? null : v),
          ),
        ),
      if (kind == StageKind.knockout)
        StageField(
          label: 'Dėl kurių vietų žaidžiama?',
          help: QortFormHelpTexts.stagePlayoffPlaces,
          child: StageDropdown<String>(
            value: stagePlacesOf(stage),
            options: stagePlaces,
            onChanged:
                shape == null ? null : (v) => shape('playoff_places', v),
          ),
        ),
      if (kind == StageKind.rotating) ..._rotation(),
      ..._scoringFields(),
      if (linkable)
        StageField(
        label: switch (kind) {
          StageKind.knockout => 'Kur eina nugalėtojas?',
          StageKind.qualifier => 'Kur eina laimėję?',
          _ => 'Kur eina geriausi?',
        },
        help: QortFormHelpTexts.stageAdvanceTo,
        child: _target('advance_to'),
      ),
      if (kind != null &&
          kind.picksBest &&
          {stage['advance_to'], stage['drop_to']}
              .any((t) => !const {null, '', 'none'}.contains(t)))
        StageField(
          label: kind.hasTable && many
              ? 'Kiek geriausių iš kiekvienos grupės?'
              : 'Kiek geriausių eina toliau?',
          help: QortFormHelpTexts.stageAdvancing,
          child: StageNumber(
            value: stageAdvancing(stage),
            onChanged: (v) => _set('advancing_players', v),
          ),
        ),
      if (linkable)
        StageField(
        label: kind == StageKind.knockout || kind == StageKind.qualifier
            ? 'Kur eina pralaimėję?'
            : 'Kur eina kiti?',
        help: QortFormHelpTexts.stageDropTo,
        child: _target('drop_to'),
      ),
      StageField(
        label: 'Kas įveda rezultatus?',
        help: QortFormHelpTexts.stageScheduling,
        child: StageDropdown<StageMode>(
          value: StageMode.of(stage),
          options: {for (final m in StageMode.values) m: m.title},
          onChanged: (v) => _set('scheduling_type', v.label),
        ),
      ),
      if (linkable)
        StageField(
        label: 'Iki kada sužaisti?',
        help: QortFormHelpTexts.stageEndDate,
        child: _date('end_date', 'Iki turnyro pabaigos'),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => setState(() => _more = !_more),
          icon: Icon(
            _more ? LucideIcons.chevronUp : LucideIcons.chevronDown,
            size: 18,
          ),
          label: Text(_more ? 'Mažiau nustatymų' : 'Daugiau nustatymų'),
        ),
      ),
      if (_more) ..._moreSettings(kind),
      if (!widget.started)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            onPressed: widget.onDelete,
            icon: const Icon(LucideIcons.trash2, size: 18),
            label: const Text('Ištrinti etapą'),
          ),
        ),
    ];
  }

  MatchScoring get _scoring => MatchScoring.of(stage, sport: widget.sport);

  /// Taškais arba pagal sporto taisykles. Pradėjus nebekeičiama: įvesti
  /// rezultatai nebesutaptų.
  List<Widget> _scoringFields() {
    final s = _scoring;
    void save(MatchScoring next) {
      stage.addAll(next.toStage());
      widget.onChanged();
    }

    void Function(V)? edit<V>(MatchScoring Function(V) next) =>
        widget.started ? null : (v) => save(next(v));
    MatchScoring sets({int? win, int? to, int? last}) => MatchScoring.sets(
          games: s.games,
          setsToWin: win ?? s.setsToWin,
          setTo: to ?? s.setTo,
          lastSetTo: last ?? s.lastSetTo,
        );
    final unit = s.games ? 'geimų' : 'taškų';
    return [
      if (s.sets || MatchScoring.sportHasSets(widget.sport))
        StageField(
          label: 'Kaip skaičiuojamas rezultatas?',
          help: QortFormHelpTexts.stageScoring,
          child: StageDropdown<bool>(
            value: s.sets,
            options: const {
              true: 'Setais, pagal sporto taisykles',
              false: 'Taškais, pvz. 16 : 8',
            },
            onChanged: edit((v) => v
                ? MatchScoring.ofSport(widget.sport,
                    short: isRotatingFormat(stage['format']))
                : const MatchScoring.points()),
          ),
        ),
      if (s.sets) ...[
        StageField(
          label: 'Kiek setų reikia laimėti?',
          help: QortFormHelpTexts.stageSetsToWin,
          child: StageDropdown<int>(
            value: s.setsToWin,
            options: const {
              1: 'Vieną, žaidžiamas vienas setas',
              2: 'Du iš trijų',
              3: 'Tris iš penkių',
            },
            onChanged: edit((v) => sets(win: v)),
          ),
        ),
        StageField(
          label: 'Iki kiek $unit žaidžiamas setas?',
          help: QortFormHelpTexts.stageSetTo,
          child: StageNumber(
            value: s.setTo,
            max: 99,
            onChanged: edit((v) => sets(to: v)),
          ),
        ),
        if (s.setsToWin > 1)
          StageField(
            label: 'Lemiamas setas',
            help: QortFormHelpTexts.stageLastSet,
            child: StageDropdown<int>(
              value: s.lastSetTo,
              options: {
                0: 'Toks pat kaip kiti',
                for (final n in {10, 15, if (s.lastSetTo > 0) s.lastSetTo})
                  n: 'Trumpas, iki $n taškų',
              },
              onChanged: edit((v) => sets(last: v)),
            ),
          ),
      ] else ...[
        StageField(
          label: 'Kada baigiasi mačas?',
          help: QortFormHelpTexts.stagePointsEnd,
          child: StageDropdown<PointsEnd>(
            value: s.end,
            options: const {
              PointsEnd.open: 'Riba nenustatyta',
              PointsEnd.first: 'Kai kas nors surenka tiek taškų',
              PointsEnd.total: 'Kai iš viso sužaista tiek taškų',
            },
            onChanged: edit((v) => MatchScoring.points(
                  end: v,
                  pointsTo: s.pointsTo > 0
                      ? s.pointsTo
                      : (v == PointsEnd.total ? 24 : 21),
                )),
          ),
        ),
        if (s.end != PointsEnd.open)
          StageField(
            label: 'Kiek taškų?',
            help: QortFormHelpTexts.stagePointsEnd,
            child: StageNumber(
              value: s.pointsTo,
              max: 99,
              onChanged:
                  edit((v) => MatchScoring.points(end: s.end, pointsTo: v)),
            ),
          ),
      ],
    ];
  }

  /// Ratų nustatymus galima keisti ir prasidėjus: jie galioja kitiems ratams.
  List<Widget> _rotation() => [
        StageField(
          label: 'Kiek ratų?',
          help: QortFormHelpTexts.stageRotationRounds,
          child: StageNumber(
            value: rotationRounds(stage),
            max: 20,
            onChanged: (v) => _set('rotation_rounds', v),
          ),
        ),
        StageField(
          label: 'Kiek dienų vienam ratui?',
          help: QortFormHelpTexts.stageRotationDays,
          child: StageNumber(
            value: rotationDays(stage),
            max: 90,
            onChanged: (v) => _set('rotation_days', v),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            'Paskutinis ratas – finalas',
            style: TextStyle(color: context.qortPalette.textPrimary),
          ),
          subtitle: Text(
            'Geriausi keturi žaidžia vienoje grupėje. Reikia bent 8 dalyvių.',
            style: TextStyle(color: context.qortPalette.textSecondary),
          ),
          value: rotationHasFinal(stage),
          onChanged: (v) => _set('rotation_final', v),
        ),
        StageField(
          label: 'Kiek mažiausiai mačų reikia sužaisti?',
          help: QortFormHelpTexts.stageRotationMinGames,
          child: StageNumber(
            value: rotationMinGames(stage),
            max: 60,
            onChanged: (v) => _set('rotation_min_games', v),
          ),
        ),
      ];

  Widget _date(String key, String empty) => OutlinedButton.icon(
        onPressed: () => widget.onPickDate(key),
        icon: const Icon(LucideIcons.calendar, size: 16),
        label: Text(DateTimeUtils.formatDateOnly(stage[key], fallback: empty)),
      );

  Widget _target(String link) {
    final advance = link == 'advance_to';
    final own = stage['id'].toString();
    final value = stage[link]?.toString() ?? 'none';
    return StageDropdown<String>(
      value: value,
      options: {
        'none': advance ? 'Niekur, čia jų pabaiga' : 'Toliau nežaidžia',
        for (final s in widget.stages)
          if (s['id'].toString() != own && !isRotatingFormat(s['format']))
            s['id'].toString(): 'Į etapą „${s['name'] ?? 'Etapas'}“',
        '+': advance ? 'Į naują etapą: finalas' : 'Į naują etapą: paguoda',
        'later': 'Nuspręsiu vėliau',
      },
      onChanged: (v) =>
          v == '+' ? widget.onCreateTarget(link) : _set(link, v),
    );
  }

  List<Widget> _moreSettings(StageKind? kind) {
    Widget points(String label, String help, String key, int fallback) =>
        StageField(
          label: label,
          help: help,
          child: StageNumber(
            value: int.tryParse('${stage[key]}') ?? fallback,
            min: 0,
            max: 10,
            onChanged: (v) => _set(key, v),
          ),
        );
    return [
      StageField(
        label: 'Kada prasideda?',
        help: QortFormHelpTexts.stageStartDate,
        child: _date('start_date', 'Nenurodyta'),
      ),
      if (StageMode.of(stage) != StageMode.organizer)
        StageField(
          label: 'Per kiek laiko varžovas turi patvirtinti rezultatą?',
          help: QortFormHelpTexts.stageConfirmTime,
          child: StageDropdown<int>(
            value: MatchConstants.confirmMinutesOptions.containsKey(
                    int.tryParse('${stage['confirm_minutes']}'))
                ? int.parse('${stage['confirm_minutes']}')
                : MatchConstants.defaultConfirmMinutes,
            options: MatchConstants.confirmMinutesOptions,
            onChanged: (v) => _set('confirm_minutes', v),
          ),
        ),
      if (kind != null && kind.hasTable) ...[
        points('Taškai už pergalę', QortFormHelpTexts.stagePointsWin,
            'points_for_win', 3),
        points('Taškai už pralaimėjimą', QortFormHelpTexts.stagePointsLoss,
            'points_for_loss', 0),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            'Galimos lygiosios',
            style: TextStyle(color: context.qortPalette.textPrimary),
          ),
          value: stage['allow_ties'] == true,
          onChanged: (v) => _set('allow_ties', v),
        ),
        if (stage['allow_ties'] == true)
          points('Taškai už lygiąsias', QortFormHelpTexts.stagePointsTie,
              'points_for_tie', 1),
      ],
      const SizedBox(height: 8),
    ];
  }
}
