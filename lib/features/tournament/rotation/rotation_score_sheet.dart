import 'package:flutter/material.dart';

import '../../../core/services/match_proposal_service.dart';
import '../../../core/theme/qort_palette_extension.dart';
import '../match_scoring.dart';
import '../score_entry.dart';
import 'rotation.dart';

/// Visų grupės mačų rezultatai vienu kartu. Grąžina tai, ką grąžino [submit].
class RotationScoreSheet extends StatefulWidget {
  const RotationScoreSheet({
    super.key,
    required this.meeting,
    required this.submit,
    required this.finalSay,
    this.userId,
  });

  final RotationMeeting meeting;
  final Future<bool> Function(List<List<ScorePair>?> scores) submit;

  /// Veda organizatorius: patvirtinimo nereikia.
  final bool finalSay;
  final String? userId;

  @override
  State<RotationScoreSheet> createState() => _RotationScoreSheetState();
}

class _RotationScoreSheetState extends State<RotationScoreSheet> {
  late final _drafts = [
    for (final g in widget.meeting.games)
      ScoreDraft(widget.meeting.scoring, widget.meeting.detailOf(g)),
  ];
  bool _busy = false;
  String? _error;
  String? _warning;

  @override
  void dispose() {
    for (final d in _drafts) {
      d.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final scoring = widget.meeting.scoring;
    final scores = <List<ScorePair>?>[];
    String? error, warning;
    for (final (i, d) in _drafts.indexed) {
      final (score, wrong) = d.read();
      if (wrong != null) {
        error ??= '${i + 1} mačas. $wrong';
      } else if (score.isEmpty) {
        scores.add(null);
      } else if (score.first == (0, 0)) {
        error ??= '${i + 1} mačas 0 : 0. Jei nežaidėte, palikite tuščią.';
      } else {
        final odd = scoring.oddity(score);
        if (odd != null) warning ??= '${i + 1} mačas. $odd';
        scores.add(score);
      }
    }
    if (error == null && scores.every((s) => s == null)) {
      error = 'Įveskite bent vieno mačo rezultatą.';
    }
    if (error != null || (warning != null && warning != _warning)) {
      setState(() {
        _error = error;
        _warning = error == null ? warning : null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final done = await widget.submit(scores);
      if (mounted) Navigator.pop(context, done);
      return;
    } catch (e) {
      if (mounted) setState(() => _error = MatchProposalService.errorText(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final m = widget.meeting;
    return ScoreSheetFrame(
      title: 'Grupės rezultatai',
      hint: [
        ?m.scoring.rule,
        'Nesužaistą mačą palikite tuščią.',
      ].join(' '),
      error: _error,
      warning: _warning,
      button: _busy
          ? 'Siunčiama…'
          : _warning != null
              ? 'Siųsti vis tiek'
              : widget.finalSay
                  ? 'Išsaugoti rezultatus'
                  : 'Siųsti kitiems patvirtinti',
      onSubmit: _busy ? null : _submit,
      children: [
        for (final (i, g) in m.games.indexed) ...[
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 14, bottom: 6),
            child: Text(
              '${i + 1} mačas',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          ),
          ScoreBoardFields(
            draft: _drafts[i],
            sideA: m.shortNamesOf(g.a),
            sideB: m.shortNamesOf(g.b),
            onChanged: () => setState(() => _error = _warning = null),
          ),
        ],
      ],
    );
  }
}
