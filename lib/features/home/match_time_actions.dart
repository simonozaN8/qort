import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/services/match_proposal_service.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/datetime_utils.dart';
import '../../core/utils/match_deadline.dart';
import 'match_invite_sheet.dart';

typedef CancelMatchTime = Future<bool> Function({
  required String matchId,
  required String reason,
  required String when,
});

String _label(DateTime t) => DateFormat('MM-dd HH:mm').format(t);

/// Suderinto mačo veiksmai žaidėjui: perkelti, atšaukti, o laikui praėjus —
/// pranešti, kad mačas neįvyko.
class MatchTimeActions extends StatelessWidget {
  const MatchTimeActions({
    super.key,
    required this.match,
    required this.userId,
    required this.opponentName,
    required this.onChanged,
    this.deadline,
    this.canReportMissed = false,
    this.cancel = MatchProposalService.cancel,
    this.now,
  });

  final Map<String, dynamic> match;
  final String? userId;
  final String opponentName;
  final VoidCallback onChanged;
  final DateTime? deadline;

  /// Rezultatą veda patys žaidėjai, todėl jie ir praneša, kad nežaidė.
  final bool canReportMissed;
  final CancelMatchTime cancel;
  final DateTime? now;

  static String? timeOf(Map m) =>
      (m['scheduled_time'] ?? m['match_date'])?.toString();

  static bool applies(Map m, String? userId) {
    final details = m['match_details'];
    return userId != null &&
        (m['player1_id'] == userId || m['player2_id'] == userId) &&
        m['player1_id'] != null &&
        m['player2_id'] != null &&
        timeOf(m) != null &&
        const {'pending', 'scheduled', 'active'}.contains(m['status']) &&
        !(details is Map && details['lobby_id'] != null);
  }

  /// Laiką sutarė patys žaidėjai. Atitinka `qort_match_time_flexible`.
  static bool isFlexible(Map m) {
    if (m['tournament_id'] == null) return true;
    final agreed = DateTime.tryParse('${m['agreed_time']}');
    final scheduled = DateTime.tryParse('${m['scheduled_time']}');
    return agreed != null &&
        scheduled != null &&
        agreed.isAtSameMomentAs(scheduled);
  }

  @override
  Widget build(BuildContext context) {
    if (!applies(match, userId)) return const SizedBox.shrink();
    final p = context.qortPalette;
    final today = now ?? DateTime.now();
    final time = DateTimeUtils.fromIso(timeOf(match)!);
    final past = !time.isAfter(today);
    final flexible = isFlexible(match);
    if (past && !canReportMissed) return const SizedBox.shrink();
    final proposed = DateTime.tryParse('${match['proposed_date']}')?.toLocal();
    final waiting = !past &&
        match['is_proposal_active'] == true &&
        match['proposer_id'] == userId &&
        proposed != null &&
        proposed.isAfter(today);
    final style = TextButton.styleFrom(
      foregroundColor: p.textSecondary,
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 44),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (waiting)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Siūlote perkelti į ${_label(proposed)}. Laukiama atsakymo.',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
          ),
        Wrap(
          children: [
            if (flexible && !past)
              TextButton.icon(
                onPressed: () => _reschedule(context),
                style: style,
                icon: const Icon(LucideIcons.calendarClock, size: 16),
                label: const Text('Perkelti'),
              ),
            TextButton.icon(
              onPressed: () => _cancel(context, time, past, flexible),
              style: style,
              icon: const Icon(LucideIcons.calendarX, size: 16),
              label: Text(past ? 'Mačas neįvyko' : 'Negaliu žaisti'),
            ),
          ],
        ),
      ],
    );
  }

  Map<String, dynamic> _inviteMatch({required bool scheduled}) => {
        'id': match['id'],
        'opponent_name': opponentName,
        'deadline': deadline,
        if (scheduled) 'current_time': timeOf(match),
        if (scheduled) 'current_location': match['location'],
      };

  Future<void> _reschedule(BuildContext context) => MatchInviteSheet.show(
        context,
        matches: [_inviteMatch(scheduled: true)],
        onSent: onChanged,
      );

  Future<void> _cancel(
    BuildContext context,
    DateTime time,
    bool past,
    bool flexible,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final cancelled = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.qortPalette.surface,
      builder: (_) => CancelMatchSheet(
        opponentName: opponentName,
        time: time,
        past: past,
        flexible: flexible,
        inTournament: match['tournament_id'] != null,
        deadline: deadline,
        now: now,
        submit: (reason) => cancel(
          matchId: match['id'].toString(),
          reason: reason,
          when: timeOf(match)!,
        ),
      ),
    );
    if (cancelled == null) return;
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(cancelled
          ? 'Varžovui pranešta. Mačas grįžo prie nesuderintų.'
          : 'Organizatoriui pranešta.'),
      action: cancelled
          ? SnackBarAction(
              label: 'Siūlyti kitą laiką',
              onPressed: () {
                if (!navigator.mounted) return;
                MatchInviteSheet.show(
                  navigator.context,
                  matches: [_inviteMatch(scheduled: false)],
                  onSent: onChanged,
                );
              },
            )
          : null,
    ));
    onChanged();
  }
}

/// Priežastis ir pasekmės. Grąžina `true`, kai laikas atšauktas, `false`, kai
/// apie negalėjimą pranešta organizatoriui.
class CancelMatchSheet extends StatefulWidget {
  const CancelMatchSheet({
    super.key,
    required this.opponentName,
    required this.time,
    required this.past,
    required this.flexible,
    required this.inTournament,
    required this.submit,
    this.deadline,
    this.now,
    this.group = false,
  });

  /// Žaidžia ne vienas varžovas, o visa grupė.
  final bool group;

  final String opponentName;
  final DateTime time;
  final bool past;
  final bool flexible;
  final bool inTournament;
  final Future<bool> Function(String reason) submit;
  final DateTime? deadline;
  final DateTime? now;

  @override
  State<CancelMatchSheet> createState() => _CancelMatchSheetState();
}

class _CancelMatchSheetState extends State<CancelMatchSheet> {
  static const _reasons = {
    'illness': 'Liga',
    'travel': 'Kelionė',
    'family': 'Šeimos aplinkybės',
    'other': 'Kita priežastis',
  };

  late String? _reason = widget.past ? 'not_played' : null;
  bool _busy = false;
  String? _error;

  String get _consequences {
    if (!widget.flexible) {
      return 'Šio mačo laiką skyrė organizatorius. Jis gaus pranešimą su '
          'priežastimi ir nuspręs, ką daryti. Kol nenuspręsta, laikas galioja.';
    }
    final now = widget.now ?? DateTime.now();
    final late = widget.time.isBefore(now.add(const Duration(hours: 24)));
    return [
      if (widget.group)
        '${widget.past ? 'Grupė gaus pranešimą' : 'Grupė gaus pranešimą su priežastimi'}, '
            'o laiką reikės derinti iš naujo.'
      else
        widget.past
          ? 'Varžovas gaus pranešimą, o mačas grįš prie nesuderintų.'
          : 'Varžovas gaus pranešimą su priežastimi, o mačas grįš prie '
              'nesuderintų.',
      if (widget.deadline != null)
        '${deadlineLabel(widget.deadline!, now: widget.now)}.',
      if (widget.inTournament && late) 'Tai matys ir organizatorius.',
      if (widget.inTournament && !widget.past)
        'Tą patį mačą galima atšaukti ne daugiau kaip 2 kartus.',
    ].join(' ');
  }

  Future<void> _submit() async {
    if (_reason == null) {
      setState(() => _error = 'Pasirinkite priežastį.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final cancelled = await widget.submit(_reason!);
      if (mounted) Navigator.pop(context, cancelled);
      return;
    } catch (e) {
      if (mounted) setState(() => _error = MatchProposalService.errorText(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.past ? 'Mačas neįvyko' : 'Negaliu žaisti',
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${widget.opponentName}, ${_label(widget.time)}',
            style: TextStyle(color: p.textPrimary),
          ),
          const SizedBox(height: 10),
          Text(
            _consequences,
            style: TextStyle(color: p.textSecondary, height: 1.4),
          ),
          if (!widget.past) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final MapEntry(:key, :value) in _reasons.entries)
                  ChoiceChip(
                    label: Text(value),
                    selected: _reason == key,
                    onSelected: (_) => setState(() => _reason = key),
                  ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
          const SizedBox(height: 18),
          FilledButton(
            onPressed: _busy ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: Text(_busy
                ? 'Siunčiama…'
                : widget.flexible
                    ? (widget.past ? 'Grąžinti derinti' : 'Atšaukti laiką')
                    : 'Pranešti organizatoriui'),
          ),
        ],
      ),
    );
  }
}
