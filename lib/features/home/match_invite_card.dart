import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/services/match_proposal_service.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../../core/utils/datetime_utils.dart';
import 'match_invite_sheet.dart';

typedef AnswerInvite = Future<(InviteAnswer, int)> Function({
  required String matchId,
  required bool accept,
  required String when,
});

/// Gautas kvietimas žaisti: laikas, aikštelė, ✓ ir ✗. Komandoje rodo ir balsus.
class MatchInviteCard extends StatefulWidget {
  const MatchInviteCard({
    super.key,
    required this.invite,
    required this.onChanged,
    this.answer = MatchProposalService.answer,
  });

  /// Eilutė iš `my_match_invites`.
  final Map<String, dynamic> invite;
  final VoidCallback onChanged;
  final AnswerInvite answer;

  @override
  State<MatchInviteCard> createState() => _MatchInviteCardState();
}

class _MatchInviteCardState extends State<MatchInviteCard> {
  bool _busy = false;

  Map<String, dynamic> get invite => widget.invite;

  /// Jau sutartas laikas, kai varžovas siūlo jį perkelti.
  String? get _current => invite['current_time']?.toString();

  Future<void> _answer(bool accept) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final changed = widget.onChanged;
    setState(() => _busy = true);
    try {
      final (state, xp) = await widget.answer(
        matchId: invite['match_id'].toString(),
        accept: accept,
        when: invite['proposed_date'].toString(),
      );
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(SnackBar(
        content: Text(switch (state) {
          InviteAnswer.accepted =>
            '${_current == null ? 'Mačas suderintas!' : 'Mačas perkeltas!'}'
                '${xp > 0 ? ' +$xp XP' : ''}',
          InviteAnswer.rejected => _current == null
              ? 'Kvietimas atmestas.'
              : 'Lieka sutartas laikas.',
          InviteAnswer.waiting => 'Atsakymas įrašytas. Laukiame komandos.',
        }),
        action: state == InviteAnswer.rejected && invite['can_counter'] == true
            ? SnackBarAction(
                label: 'Siūlyti kitą laiką',
                onPressed: () {
                  if (!navigator.mounted) return;
                  MatchInviteSheet.show(
                    navigator.context,
                    matches: [
                      {
                        'id': invite['match_id'],
                        'opponent_name': invite['opponent_name'],
                        'tournament_name': invite['tournament_name'],
                        'current_time': _current,
                      },
                    ],
                    onSent: changed,
                  );
                },
              )
            : null,
      ));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(MatchProposalService.errorText(e))),
      );
    }
    if (mounted) setState(() => _busy = false);
    changed();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final secondary = TextStyle(color: p.textSecondary, height: 1.4);
    final when = DateTimeUtils.fromIso(invite['proposed_date'].toString());
    final isTeam = ((invite['roster'] as num?) ?? 1) > 1;
    final vote = invite['my_vote'] as bool?;
    final tournament = invite['tournament_name']?.toString();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: QortTheme.card(p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  _current == null
                      ? '${invite['opponent_name']} kviečia žaisti'
                      : '${invite['opponent_name']} siūlo perkelti mačą',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (invite['tournament_id'] != null && _current == null)
                Text('+20 XP', style: secondary),
            ],
          ),
          if (tournament != null) Text(tournament, style: secondary),
          const SizedBox(height: 10),
          _line(LucideIcons.calendar, DateFormat('MM-dd HH:mm').format(when)),
          const SizedBox(height: 6),
          _line(LucideIcons.mapPin,
              invite['proposed_location']?.toString() ?? 'Aikštelė nenurodyta'),
          if (_current != null) ...[
            const SizedBox(height: 10),
            Text(
              'Dabar sutarta: '
              '${DateFormat('MM-dd HH:mm').format(DateTimeUtils.fromIso(_current!))}. '
              'Kol neatsakėte, galioja šis laikas.',
              style: secondary,
            ),
          ],
          if (isTeam) ...[
            const SizedBox(height: 10),
            Text(
              'Tinka: ${invite['yes']} iš ${invite['needed']} reikalingų'
              '${(invite['no'] as num? ?? 0) > 0 ? ', netinka: ${invite['no']}' : ''}.'
              '${vote == null ? '' : ' Jūs atsakėte „${vote ? 'tinka' : 'netinka'}“.'}'
              '${invite['can_decide'] == true ? ' Esate kapitonas: jūsų atsakymas galutinis.' : ''}',
              style: secondary,
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _answer(true),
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
                  onPressed: _busy ? null : () => _answer(false),
                  icon: const Icon(LucideIcons.x, size: 18),
                  label: const Text('Netinka'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: p.textPrimary,
                    side: BorderSide(color: p.border),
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
      ),
    );
  }

  Widget _line(IconData icon, String text) {
    final p = context.qortPalette;
    return Row(
      children: [
        Icon(icon, size: 16, color: p.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}
