import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_palette.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../tournament/rotation/rotation.dart';
import 'organizer_overview.dart';

/// Kas dėmesio sąraše paspausta.
enum OrganizerAlert {
  disputed,
  unconfirmed,
  overdue,
  unscheduled,
  withoutDivision,
  unpaid,
  notPlayed,
}

/// Pulto langas „Dabar“: kitas žingsnis, kas laukia dėmesio ir etapų eiga.
class OrganizerOverviewView extends StatelessWidget {
  const OrganizerOverviewView({
    super.key,
    required this.tournamentName,
    required this.overview,
    required this.now,
    required this.cancelled,
    required this.onStep,
    required this.onAlert,
    required this.onSchedule,
    required this.onBroadcast,
    required this.onFinish,
    this.onHelpers,
    this.helper = false,
    this.noRp = false,
    this.extra = const [],
  });

  final String tournamentName;
  final OrganizerOverview overview;
  final DateTime now;
  final bool cancelled;
  final void Function(OrganizerStep step, StageProgress? stage) onStep;
  final ValueChanged<OrganizerAlert> onAlert;
  final VoidCallback onSchedule;
  final VoidCallback onBroadcast;
  final VoidCallback onFinish;
  final VoidCallback? onHelpers;

  /// Padėjėjas mato tą pačią eigą, bet tik mačų vedimo veiksmus.
  final bool helper;

  /// Vien besikeičiančios poros: RP neskiriami.
  final bool noRp;

  /// Papildomos kortelės po dėmesio sąrašo.
  final List<Widget> extra;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final o = overview;
    final closed = o.step == OrganizerStep.closed;
    final started = o.phase > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tournamentName,
          style: TextStyle(
            color: p.textPrimary,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          _count(o.participants, 'dalyvis', 'dalyviai', 'dalyvių'),
          style: TextStyle(color: p.textSecondary, fontSize: 13),
        ),
        const SizedBox(height: 16),
        _phases(p),
        const SizedBox(height: 16),
        _nextStep(p),
        if (!closed) ...[
          const SizedBox(height: 12),
          _attention(p),
          ...extra,
        ],
        if (o.stages.isNotEmpty) ...[
          const SizedBox(height: 12),
          _flow(p),
        ],
        if (!closed && (started || !helper)) ...[
          const SizedBox(height: 12),
          _card(p, 'Kiti veiksmai', [
            if (started)
              _tool(p, LucideIcons.calendarClock, 'Mačų laikai ir aikštelės',
                  onSchedule),
            if (!helper)
              _tool(p, LucideIcons.megaphone, 'Pranešimas visiems dalyviams',
                  onBroadcast),
            if (!helper && onHelpers != null)
              _tool(p, LucideIcons.userPlus, 'Padėjėjai', onHelpers!),
            if (!helper && o.step != OrganizerStep.finish)
              _tool(p, LucideIcons.flag, 'Užbaigti arba atšaukti turnyrą',
                  onFinish),
          ]),
        ],
      ],
    );
  }

  Widget _phases(QortPalette p) => Row(
        children: [
          for (final (i, label)
              in const ['Registracija', 'Etapai', 'Pabaiga'].indexed) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: Column(
                children: [
                  Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: i <= overview.phase ? p.primary : p.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    style: TextStyle(
                      color: i == overview.phase
                          ? p.textPrimary
                          : p.textSecondary,
                      fontSize: 12,
                      fontWeight: i == overview.phase
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );

  Widget _nextStep(QortPalette p) {
    final (title, detail, action) = helper ? _helperTexts() : _stepTexts();
    return _box(
      p,
      border: p.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            overview.step == OrganizerStep.closed
                ? 'Turnyro būsena'
                : 'Kitas žingsnis',
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Text(
            title,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (detail != null) ...[
            const SizedBox(height: 4),
            Text(
              detail,
              style: TextStyle(color: p.textSecondary, fontSize: 14),
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 14),
            ElevatedButton(
              onPressed: () => onStep(overview.step, overview.stage),
              style: ElevatedButton.styleFrom(
                backgroundColor: p.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: Text(action),
            ),
          ],
        ],
      ),
    );
  }

  (String, String?, String?) _helperTexts() => switch (overview.step) {
        OrganizerStep.playMatches || OrganizerStep.closed => _stepTexts(),
        OrganizerStep.addStages ||
        OrganizerStep.waitParticipants ||
        OrganizerStep.createMatches =>
          ('Mačai dar nesudaryti', 'Juos sudaro turnyro organizatorius.', null),
        OrganizerStep.nextRound ||
        OrganizerStep.passOn ||
        OrganizerStep.chooseRouting =>
          (
            'Laukiama organizatoriaus',
            'Etapo mačai sužaisti. Kitus sudaro turnyro organizatorius.',
            null,
          ),
        OrganizerStep.finish => (
            'Visi mačai sužaisti',
            'Turnyrą užbaigia organizatorius.',
            null,
          ),
      };

  /// Besikeičiančių porų etape vienas įrašas yra visa grupė, ne vienas mačas.
  String _gamesOrGroups(List<Map<String, dynamic>> list) {
    final groups = list.where((m) => m['players'] is List).length;
    if (groups == 0) return 'mačų';
    return groups == list.length ? 'grupių' : 'mačų ir grupių';
  }

  (String, String?, String?) _stepTexts() {
    final o = overview;
    final s = o.stage;
    final where = s == null
        ? ''
        : s.division == 'Visi'
            ? s.name
            : '${s.division}, ${s.name}';
    return switch (o.step) {
      OrganizerStep.addStages => (
          'Sukurkite etapus',
          'Nuo etapų priklauso, kaip bus sudaromi mačai.',
          'Kurti etapus',
        ),
      OrganizerStep.waitParticipants => (
          'Laukiama dalyvių',
          'Mačus galima sudaryti, kai užsiregistruoja bent du.',
          null,
        ),
      OrganizerStep.createMatches => (
          'Sudarykite mačus',
          'Darykite tai, kai registracija baigta.',
          'Sudaryti mačus',
        ),
      OrganizerStep.playMatches => o.openMatches == 0
          ? (
              'Vyksta piramidė',
              'Žaidėjai kviečia vieni kitus. Pabaigą lemia etapo data '
                  'arba jūs.',
              'Atidaryti mačus',
            )
          : (
              'Laukiama ${_gamesOrGroups(o.open)}: ${o.openMatches}',
              'Galima ir nelaukti: nesužaisti mačai užbaigti turnyro '
                  'netrukdo.',
              'Atidaryti mačus',
            ),
      OrganizerStep.nextRound => (
          'Sudarykite kitą ratą',
          '$where: baigtas ${s!.swissRound} ratas iš ${s.swissRounds}.',
          'Sudaryti kitą ratą',
        ),
      OrganizerStep.passOn => (
          'Perduokite dalyvius toliau',
          s!.total == 0
              ? '$where: mačų nebuvo, bet kitas etapas laukia.'
              : '$where: etapas baigtas.',
          'Peržiūrėti ir perduoti',
        ),
      OrganizerStep.chooseRouting => (
          'Nuspręskite, kas toliau',
          '$where: etapas baigtas, bet nenurodyta, kur eina dalyviai.',
          'Atidaryti etapus',
        ),
      OrganizerStep.finish => (
          'Užbaikite turnyrą',
          'Peržiūrėkite vietas ir taškus prieš patvirtindami.',
          'Peržiūrėti ir užbaigti',
        ),
      OrganizerStep.closed => cancelled
          ? ('Turnyras atšauktas', 'Vietos ir RP neskirstomi.', null)
          : ('Turnyras baigtas', noRp ? 'Vietos patvirtintos.' : 'Vietos ir RP išdalinti.',
              'Atidaryti mačus'),
    };
  }

  Widget _attention(QortPalette p) {
    final o = overview;
    const red = Color(0xFFDC2626);
    const amber = Color(0xFFD97706);
    final rows = [
      if (o.disputed.isNotEmpty)
        _alert(
          p,
          LucideIcons.shieldAlert,
          red,
          'Ginčijami rezultatai: ${o.disputed.length}',
          'Spręsti',
          OrganizerAlert.disputed,
        ),
      if (!helper && o.withoutDivision.isNotEmpty)
        _alert(
          p,
          LucideIcons.userX,
          amber,
          'Dalyviai be diviziono: ${o.withoutDivision.length}',
          'Parinkti',
          OrganizerAlert.withoutDivision,
        ),
      if (o.overdue.isNotEmpty)
        _alert(
          p,
          LucideIcons.clock,
          amber,
          'Laikas praėjo, rezultato nėra: ${o.overdue.length}',
          'Rodyti',
          OrganizerAlert.overdue,
        ),
      if (o.unconfirmed.isNotEmpty)
        _alert(
          p,
          LucideIcons.hourglass,
          amber,
          _gamesOrGroups(o.unconfirmed) == 'mačų'
              ? 'Laukia varžovo patvirtinimo: ${o.unconfirmed.length}'
              : 'Laukia žaidėjų patvirtinimo: ${o.unconfirmed.length}',
          'Rodyti',
          OrganizerAlert.unconfirmed,
        ),
      if (o.unscheduled.isNotEmpty)
        _alert(
          p,
          LucideIcons.calendar,
          amber,
          '${_gamesOrGroups(o.unscheduled) == 'grupių' ? 'Grupės' : 'Mačai'} '
              'be laiko: ${o.unscheduled.length}',
          'Skirti',
          OrganizerAlert.unscheduled,
        ),
      if (!helper && o.unpaid.isNotEmpty)
        _alert(
          p,
          LucideIcons.euro,
          amber,
          'Nesumokėjo: ${o.unpaid.length}',
          'Rodyti',
          OrganizerAlert.unpaid,
        ),
      if (o.notPlayed.isNotEmpty)
        _alert(
          p,
          LucideIcons.user,
          p.textSecondary,
          'Dar nežaidė nė karto: ${o.notPlayed.length}',
          'Rodyti',
          OrganizerAlert.notPlayed,
        ),
    ];
    return _card(p, 'Reikia dėmesio', [
      if (rows.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Nieko nelaukia.',
            style: TextStyle(color: p.textSecondary, fontSize: 14),
          ),
        )
      else
        ...rows,
    ]);
  }

  Widget _alert(
    QortPalette p,
    IconData icon,
    Color color,
    String text,
    String action,
    OrganizerAlert alert,
  ) =>
      Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: p.textPrimary, fontSize: 14),
            ),
          ),
          TextButton(
            onPressed: () => onAlert(alert),
            style: TextButton.styleFrom(foregroundColor: p.primary),
            child: Text(action),
          ),
        ],
      );

  Widget _flow(QortPalette p) {
    final closed = overview.step == OrganizerStep.closed;
    final divisions = {for (final s in overview.stages) s.division};
    return _card(p, 'Eiga', [
      for (final division in divisions) ...[
        if (divisions.length > 1 || division != 'Visi')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              division,
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
          ),
        for (final s in overview.stages)
          if (s.division == division) _stageRow(p, s, closed),
      ],
    ]);
  }

  Widget _stageRow(QortPalette p, StageProgress s, bool closed) {
    final state = !s.started
        ? 'Neprasidėjo'
        : s.isLadder
            ? 'Sužaista mačų: ${s.done}'
            : 'Sužaista ${isRotatingFormat(s.stage['format']) ? 'grupių: ' : ''}'
                '${s.done} iš ${s.total}'
                '${s.swissRound == null ? '' : ', ratas ${s.swissRound} iš ${s.swissRounds}'}';
    final unplayed = s.passedOn && s.open > 0 && !s.isLadder
        ? ', liko nesužaistų: ${s.open}'
        : '';
    // Pagrindinio žingsnio mygtukas jau yra viršuje.
    final offer = !helper && !closed && s.step != null && s != overview.stage;
    final action = !s.readyAt(now) && s.step != OrganizerStep.chooseRouting
        ? (s.isLadder ? 'Baigti etapą' : 'Nelaukti')
        : switch (s.step) {
            OrganizerStep.nextRound => 'Kitas ratas',
            OrganizerStep.passOn => 'Perduoti',
            _ => 'Nuspręsti',
          };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.name,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '$state$unplayed',
                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
              if (offer)
                TextButton(
                  onPressed: () => onStep(s.step!, s),
                  style: TextButton.styleFrom(foregroundColor: p.primary),
                  child: Text(action),
                ),
            ],
          ),
          if (s.started && !s.isLadder && s.total > 0) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: s.done / s.total,
                minHeight: 4,
                color: s.passedOn || s.done == s.total && s.swissRound == null
                    ? p.success
                    : p.primary,
                backgroundColor: p.border,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tool(
    QortPalette p,
    IconData icon,
    String text,
    VoidCallback onTap,
  ) =>
      InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 18, color: p.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(color: p.textPrimary, fontSize: 14),
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 16, color: p.textSecondary),
            ],
          ),
        ),
      );

  Widget _card(QortPalette p, String title, List<Widget> children) => _box(
        p,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            ...children,
          ],
        ),
      );

  Widget _box(QortPalette p, {required Widget child, Color? border}) =>
      Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border ?? p.border),
        ),
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      );
}

String _count(int n, String one, String few, String many) {
  final tens = n % 100;
  final ones = n % 10;
  final word = ones == 0 || (tens > 10 && tens < 20)
      ? many
      : ones == 1
          ? one
          : few;
  return '$n $word';
}
