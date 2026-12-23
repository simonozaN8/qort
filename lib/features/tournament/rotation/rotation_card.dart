import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../core/services/match_proposal_service.dart';
import '../../../core/theme/qort_palette_extension.dart';
import '../../../core/theme/qort_theme.dart';
import '../../../core/utils/match_deadline.dart';
import '../../../core/widgets/match_dispute_dialog.dart';
import '../../admin/match_schedule_dialog.dart';
import '../../home/match_invite_sheet.dart';
import '../../home/match_time_actions.dart';
import '../stage_mode.dart';
import 'rotation.dart';
import 'rotation_score_sheet.dart';
import 'rotation_service.dart';

String _label(DateTime t) => DateFormat('MM-dd HH:mm').format(t);

/// Viena grupė: kas žaidžia, kada, mačai ir ką dabar galima padaryti.
class RotationCard extends StatelessWidget {
  const RotationCard({
    super.key,
    required this.meeting,
    required this.userId,
    required this.onChanged,
    this.organizer = false,
    this.helper = false,
    this.closed = false,
    this.substitutes = const {},
    this.venueType = 'Aikštelė',
    this.service = const RotationService(),
    this.now,
  });

  final RotationMeeting meeting;
  final String? userId;
  final VoidCallback onChanged;

  /// Rodoma organizatoriaus pulte (ir padėjėjui).
  final bool organizer;

  /// Padėjėjas savo paties grupėje yra žaidėjas.
  final bool helper;
  final bool closed;

  /// Turnyro dalyviai, kuriais galima pakeisti: id → vardas.
  final Map<String, String> substitutes;
  final String venueType;
  final RotationService service;
  final DateTime? now;

  RotationMeeting get m => meeting;

  Future<void> _run(
    BuildContext context,
    Future<String?> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    String? text;
    try {
      text = await action();
    } catch (e) {
      text = MatchProposalService.errorText(e);
    }
    if (text != null) {
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(text)));
    }
    onChanged();
  }

  Future<T?> _sheet<T>(BuildContext context, Widget child) =>
      showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: context.qortPalette.surface,
        builder: (_) => child,
      );

  Future<void> _propose(BuildContext context) => MatchInviteSheet.show(
        context,
        matches: [
          {
            'id': m.id,
            'opponent_name': m.othersThan(userId),
            'deadline': m.deadline,
            if (m.time != null) 'current_time': m.json['scheduled_time'],
            if (m.time != null) 'current_location': m.location,
          },
        ],
        send: ({required matchIds, required when, required location}) =>
            service.propose(m.id, when, location),
        onSent: onChanged,
      );

  Future<void> _answer(BuildContext context, bool accept) =>
      _run(context, () async {
        final (state, xp) = await service.answer(
            m.id, accept, m.json['proposed_time'].toString());
        return switch (state) {
          InviteAnswer.accepted =>
            'Tinka visiems, laikas suderintas!${xp > 0 ? ' +$xp XP' : ''}',
          InviteAnswer.waiting => 'Atsakymas įrašytas. Laukiame kitų.',
          InviteAnswer.rejected => m.time == null
              ? 'Kiti sužinos. Pasiūlykite laiką, kuris jums tinka.'
              : 'Lieka sutartas laikas.',
        };
      });

  Future<void> _cancel(BuildContext context, DateTime today) async {
    final messenger = ScaffoldMessenger.of(context);
    final cancelled = await _sheet<bool>(
      context,
      CancelMatchSheet(
        opponentName: m.othersThan(userId),
        time: m.time!,
        past: !m.time!.isAfter(today),
        flexible: m.agreed,
        inTournament: true,
        group: true,
        deadline: m.deadline,
        now: now,
        submit: (reason) =>
            service.cancel(m.id, reason, m.json['scheduled_time'].toString()),
      ),
    );
    if (cancelled == null) return;
    messenger.showSnackBar(SnackBar(
      content: Text(cancelled
          ? 'Grupei pranešta. Pasiūlykite kitą laiką.'
          : 'Organizatoriui pranešta.'),
    ));
    onChanged();
  }

  Future<void> _enter(BuildContext context, {required bool finalSay}) async {
    final messenger = ScaffoldMessenger.of(context);
    final done = await _sheet<bool>(
      context,
      RotationScoreSheet(
        meeting: m,
        finalSay: finalSay,
        submit: (scores) => service.submit(m.id, scores),
      ),
    );
    if (done == null) return;
    messenger.showSnackBar(SnackBar(
      content: Text(done
          ? 'Rezultatai užskaityti.'
          : 'Išsiųsta. Kiti grupės žaidėjai turi patvirtinti.'),
    ));
    onChanged();
  }

  Future<void> _dispute(BuildContext context) async {
    final reason = await showMatchDisputeDialog(context);
    if (reason == null || !context.mounted) return;
    await _run(context, () async {
      await service.dispute(m.id, reason);
      return 'Ginčas perduotas organizatoriui.';
    });
  }

  Future<void> _schedule(BuildContext context) async {
    final changes = await showMatchScheduleDialog(
      context,
      match: {
        'scheduled_time': m.json['scheduled_time'],
        'location_name': m.location,
      },
      title: m.players.map((p) => p.name).join(', '),
      nameOf: (id) => m.nameOf('$id'),
      venueType: venueType,
    );
    if (changes == null || !context.mounted) return;
    final when = changes['scheduled_time'];
    if (when == null) return;
    await _run(context, () async {
      await service.schedule(
        m.id,
        when.toString(),
        [
          for (final key in ['location_name', 'venue_name'])
            if ('${changes[key] ?? ''}'.isNotEmpty) changes[key],
        ].join(', '),
      );
      return 'Laikas paskirtas, grupei pranešta.';
    });
  }

  Future<void> _replace(BuildContext context) async {
    final picked = await showDialog<(String, String)>(
      context: context,
      builder: (_) => _ReplaceDialog(
        players: m.players,
        substitutes: {
          for (final e in substitutes.entries)
            if (!m.has(e.key)) e.key: e.value,
        },
      ),
    );
    if (picked == null || !context.mounted) return;
    await _run(context, () async {
      await service.replace(m.id, picked.$1, picked.$2);
      return 'Žaidėjas pakeistas, grupei pranešta.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final today = now ?? DateTime.now();
    final mine = m.has(userId);
    final secondary = TextStyle(color: p.textSecondary, height: 1.4);
    final primary = TextStyle(color: p.textPrimary, height: 1.4);
    final (status, color) = switch (m.status) {
      'completed' => ('Baigta', const Color(0xFF15803D)),
      'waiting' => ('Laukia patvirtinimo', const Color(0xFFD97706)),
      'disputed' => ('Ginčas', Colors.red),
      'cancelled' => ('Neįvyko', p.textSecondary),
      _ when m.time != null => ('Suderinta', p.primary),
      _ => ('Laikas nesuderintas', p.textSecondary),
    };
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
                  m.title,
                  style: primary.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                status,
                style: TextStyle(
                  color: color,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if (m.tournamentName != null)
            Text(m.tournamentName!, style: secondary),
          const SizedBox(height: 6),
          Text(m.players.map((x) => x.name).join(', '), style: primary),
          if (m.isOpen) ..._time(context, today, mine, secondary, primary),
          if (mine || organizer || m.games.any((g) => g.score != null)) ...[
            const SizedBox(height: 12),
            for (final g in m.games) _game(context, g),
          ],
          if (m.isWaiting && m.confirmUntil != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Rezultatą įvedė ${m.nameOf(m.submittedBy ?? '')}. '
                'Nepatvirtinus bus užskaityta ${_label(m.confirmUntil!)}.',
                style: secondary,
              ),
            ),
          if (m.status == 'disputed')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                m.disputeReason ?? 'Teisingą rezultatą nuspręs organizatorius.',
                style: secondary,
              ),
            ),
          if (!closed) ..._actions(context, today, mine),
        ],
      ),
    );
  }

  List<Widget> _time(BuildContext context, DateTime today, bool mine,
      TextStyle secondary, TextStyle primary) {
    final p = context.qortPalette;
    final answer = mine && m.needsAnswer(userId, today) && !closed;
    final missing = [
      for (final x in m.players)
        if (x.accepts != true) x.id == userId ? 'jūsų' : x.name,
    ];
    return [
      const SizedBox(height: 8),
      if (m.time != null)
        Row(
          children: [
            Icon(LucideIcons.calendar, size: 16, color: p.textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                [_label(m.time!), if (m.location != null) m.location!]
                    .join(', '),
                style: primary.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        )
      else if (m.mode == StageMode.organizer)
        Text('Laiką skirs organizatorius.', style: secondary)
      else if (m.deadline != null)
        Text(
          DateUtils.dateOnly(today).isAfter(m.deadline!)
              ? 'Terminas praėjo, bet dar galite sužaisti.'
              : '${deadlineLabel(m.deadline!, now: today)}.',
          style: secondary,
        ),
      if (m.hasProposal(today) && (mine || organizer)) ...[
        const SizedBox(height: 8),
        Text(
          '${m.time == null ? 'Siūloma' : 'Siūloma perkelti į'}: '
          '${_label(m.proposed!)}, ${m.proposedLocation}.',
          style: primary,
        ),
        Text('Laukiama atsakymo: ${missing.join(', ')}.', style: secondary),
        if (answer) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _answer(context, true),
                  icon: const Icon(LucideIcons.check, size: 18),
                  label: const Text('Tinka'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF15803D),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(44),
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _answer(context, false),
                  icon: const Icon(LucideIcons.x, size: 18),
                  label: const Text('Netinka'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: p.textPrimary,
                    minimumSize: const Size.fromHeight(44),
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    ];
  }

  Widget _game(BuildContext context, RotationGame g) {
    final p = context.qortPalette;
    final score = g.score;
    TextStyle style(List<String> side) => TextStyle(
          color: p.textPrimary,
          fontSize: 13,
          height: 1.3,
          fontWeight:
              side.contains(userId) ? FontWeight.w700 : FontWeight.normal,
        );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(child: Text(g.a.map(m.nameOf).join('\n'), style: style(g.a))),
          SizedBox(
            width: 68,
            child: Text(
              score == null ? '–' : '${score.$1} : ${score.$2}',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: score == null ? p.textSecondary : p.textPrimary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          Expanded(
            child: Text(
              g.b.map(m.nameOf).join('\n'),
              textAlign: TextAlign.end,
              style: style(g.b),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _actions(BuildContext context, DateTime today, bool mine) {
    // Padėjėjas savo grupės rezultatą veda kaip žaidėjas.
    final decides = organizer && !(helper && mine);
    final plays = mine && m.mode != StageMode.organizer;
    Widget action(IconData icon, String label, VoidCallback onPressed) =>
        TextButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 16),
          label: Text(label),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(0, 44),
          ),
        );
    final list = [
      if (m.isWaiting && mine && m.needsConfirm(userId)) ...[
        action(LucideIcons.check, 'Patvirtinti', () {
          _run(context, () async {
            await service.confirm(m.id);
            return 'Patvirtinta.';
          });
        }),
        action(LucideIcons.alertTriangle, 'Apskųsti', () => _dispute(context)),
      ],
      if (m.isOpen) ...[
        if (!organizer && mine && m.playersArrange)
          action(
            LucideIcons.calendarClock,
            m.time == null
                ? (m.hasProposal(today) ? 'Siūlyti kitą laiką' : 'Siūlyti laiką')
                : 'Perkelti',
            () => _propose(context),
          ),
        if (!organizer &&
            mine &&
            m.time != null &&
            (m.time!.isAfter(today) || m.mode != StageMode.organizer))
          action(
            LucideIcons.calendarX,
            m.time!.isAfter(today) ? 'Negaliu žaisti' : 'Susitikimas neįvyko',
            () => _cancel(context, today),
          ),
        if (organizer) ...[
          action(
            LucideIcons.calendarClock,
            m.time == null ? 'Skirti laiką' : 'Keisti laiką',
            () => _schedule(context),
          ),
          if (substitutes.isNotEmpty)
            action(LucideIcons.userCheck, 'Pakeisti žaidėją',
                () => _replace(context)),
        ],
      ],
      if (decides || (plays && m.isOpen))
        action(
          LucideIcons.pencil,
          m.games.any((g) => g.score != null)
              ? 'Taisyti rezultatus'
              : 'Įvesti rezultatus',
          () => _enter(context, finalSay: decides),
        ),
    ];
    return list.isEmpty
        ? const []
        : [const SizedBox(height: 8), Wrap(children: list)];
  }
}

class _ReplaceDialog extends StatefulWidget {
  const _ReplaceDialog({required this.players, required this.substitutes});

  final List<RotationPlayer> players;
  final Map<String, String> substitutes;

  @override
  State<_ReplaceDialog> createState() => _ReplaceDialogState();
}

class _ReplaceDialogState extends State<_ReplaceDialog> {
  String? _old;
  String? _new;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    Widget pick(String label, String? value, Map<String, String> options,
            ValueChanged<String?> onChanged) =>
        DropdownButtonFormField<String>(
          initialValue: value,
          isExpanded: true,
          dropdownColor: p.surface,
          style: TextStyle(color: p.textPrimary, fontSize: 15),
          decoration: InputDecoration(labelText: label),
          items: [
            for (final e in options.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: onChanged,
        );
    return AlertDialog(
      backgroundColor: p.surface,
      title: Text('Pakeisti žaidėją', style: TextStyle(color: p.textPrimary)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          pick('Kas negali žaisti?', _old, {
            for (final x in widget.players) x.id: x.name,
          }, (v) => setState(() => _old = v)),
          const SizedBox(height: 12),
          pick('Kas žais vietoj?', _new, widget.substitutes,
              (v) => setState(() => _new = v)),
          const SizedBox(height: 12),
          Text(
            'Savo grupėje jis žais kaip įprasta, o šie mačai prisidės prie jo '
            'vidurkio.',
            style: TextStyle(color: p.textSecondary, fontSize: 13),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Atšaukti'),
        ),
        TextButton(
          onPressed: _old == null || _new == null
              ? null
              : () => Navigator.pop(context, (_old!, _new!)),
          child: const Text('Pakeisti'),
        ),
      ],
    );
  }
}
