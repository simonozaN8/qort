import 'package:flutter/material.dart';

import '../../core/theme/qort_palette_extension.dart';
import 'match_scoring.dart';
import 'score_entry.dart';

/// Laimėti setai (arba taškai) ir jų eilutė, pvz. „6:4, 7:6“.
typedef MatchScore = ({int p1, int p2, String sets});

/// [MatchScore] be skaičių: žaista, bet rezultato niekas neskaičiavo.
const noScore = (p1: 0, p2: 0, sets: 'Draugiškas (Be rezultato)');

/// Rezultato įvedimas pagal etapo taisykles. Grąžina null, jei uždaryta.
Future<MatchScore?> showMatchScoreDialog(
  BuildContext context, {
  required String p1Name,
  required String p2Name,
  required MatchScoring scoring,
  bool allowTie = false,
  bool allowNoScore = false,
  bool finalSay = false,
}) =>
    showModalBottomSheet<MatchScore>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.qortPalette.surface,
      builder: (_) => MatchScoreSheet(
        p1Name: p1Name,
        p2Name: p2Name,
        scoring: scoring,
        allowTie: allowTie,
        allowNoScore: allowNoScore,
        finalSay: finalSay,
      ),
    );

class MatchScoreSheet extends StatefulWidget {
  const MatchScoreSheet({
    super.key,
    required this.p1Name,
    required this.p2Name,
    required this.scoring,
    this.allowTie = false,
    this.allowNoScore = false,
    this.finalSay = false,
  });

  final String p1Name;
  final String p2Name;
  final MatchScoring scoring;
  final bool allowTie;

  /// Draugiškas mačas: galima pasirinkti ir „be rezultato“.
  final bool allowNoScore;

  /// Veda organizatorius: patvirtinimo nereikia.
  final bool finalSay;

  @override
  State<MatchScoreSheet> createState() => _MatchScoreSheetState();
}

class _MatchScoreSheetState extends State<MatchScoreSheet> {
  late final _draft = ScoreDraft(widget.scoring);
  String? _error;
  String? _warning;

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void _submit() {
    var (score, error) = _draft.read();
    if (error == null && score.isEmpty) error = 'Įveskite rezultatą.';
    if (error == null) {
      final (a, b) = widget.scoring.total(score);
      if (a == b && !widget.allowTie) error = 'Šiame mače turi būti laimėtojas.';
    }
    final warning = error == null ? widget.scoring.oddity(score) : null;
    if (error != null || (warning != null && warning != _warning)) {
      setState(() {
        _error = error;
        _warning = warning;
      });
      return;
    }
    final (a, b) = widget.scoring.total(score);
    Navigator.pop(context, (p1: a, p2: b, sets: scoreText(score)));
  }

  @override
  Widget build(BuildContext context) => ScoreSheetFrame(
        title: 'Rezultatas',
        hint: widget.scoring.rule,
        error: _error,
        warning: _warning,
        button: _warning != null
            ? 'Siųsti vis tiek'
            : widget.finalSay
                ? 'Išsaugoti rezultatą'
                : 'Siųsti varžovui patvirtinti',
        onSubmit: _submit,
        footer: widget.allowNoScore
            ? TextButton(
                onPressed: () => Navigator.pop(context, noScore),
                child: const Text('Žaidėme be rezultato'),
              )
            : null,
        children: [
          ScoreBoardFields(
            draft: _draft,
            sideA: widget.p1Name,
            sideB: widget.p2Name,
            maxDigits: 3,
            onChanged: () => setState(() => _error = _warning = null),
          ),
        ],
      );
}
