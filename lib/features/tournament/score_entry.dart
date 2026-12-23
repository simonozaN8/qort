import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import 'match_scoring.dart';

/// Vieno mačo įvedami skaičiai: vienas stulpelis taškams arba po vieną
/// kiekvienam setui.
class ScoreDraft {
  ScoreDraft(this.scoring, [List<ScorePair> initial = const []]) {
    for (final (a, b) in initial) {
      _add('$a', '$b');
    }
    while (_fields.length < (scoring.sets ? scoring.setsToWin : 1)) {
      _add('', '');
    }
  }

  final MatchScoring scoring;
  final _fields = <(TextEditingController, TextEditingController)>[];

  void _add(String a, String b) => _fields
      .add((TextEditingController(text: a), TextEditingController(text: b)));

  void dispose() {
    for (final (a, b) in _fields) {
      a.dispose();
      b.dispose();
    }
  }

  bool get isEmpty =>
      _fields.every((f) => f.$1.text.isEmpty && f.$2.text.isEmpty);

  /// Kito seto stulpelis atsiranda pats, kai ankstesni nenulėmė laimėtojo.
  void _grow() {
    if (!scoring.sets || _fields.length >= scoring.maxSets) return;
    final (score, error) = read();
    if (error == null &&
        score.length == _fields.length &&
        !scoring.decided(score)) {
      _add('', '');
    }
  }

  /// Rezultatas arba klaida. Tuščias setas pabaigoje praleidžiamas.
  (List<ScorePair>, String?) read() {
    final score = <ScorePair>[];
    var gap = false;
    for (final (a, b) in _fields) {
      if (a.text.isEmpty && b.text.isEmpty) {
        gap = true;
        continue;
      }
      final x = int.tryParse(a.text), y = int.tryParse(b.text);
      if (x == null || y == null) return (score, 'Įveskite abiejų pusių skaičius.');
      if (gap) return (score, 'Praleistas setas.');
      if (scoring.sets && x == 0 && y == 0) {
        return (score, 'Setas 0 : 0. Jei jo nežaidėte, palikite tuščią.');
      }
      score.add((x, y));
    }
    return (score, null);
  }
}

/// Švieslentė rezultatui įvesti: pavadinimas kairėje, skaičiai dešinėje.
class ScoreBoardFields extends StatefulWidget {
  const ScoreBoardFields({
    super.key,
    required this.draft,
    required this.sideA,
    required this.sideB,
    this.onChanged,
    this.maxDigits = 2,
  });

  final ScoreDraft draft;
  final String sideA;
  final String sideB;
  final VoidCallback? onChanged;
  final int maxDigits;

  @override
  State<ScoreBoardFields> createState() => _ScoreBoardFieldsState();
}

class _ScoreBoardFieldsState extends State<ScoreBoardFields> {
  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final draft = widget.draft;
    final (score, _) = draft.read();
    final many = draft._fields.length > 1;
    final width = switch (draft._fields.length) { 1 => 64.0, <= 3 => 50.0, _ => 40.0 };

    Widget field(TextEditingController c, String label, bool won) => Container(
          width: width,
          margin: const EdgeInsets.only(left: 6),
          child: Semantics(
            label: label,
            child: TextField(
              controller: c,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              textAlign: TextAlign.center,
              // Bakstelėjus senas skaičius pakeičiamas nauju.
              onTap: () => c.selection =
                  TextSelection(baseOffset: 0, extentOffset: c.text.length),
              onChanged: (_) {
                setState(draft._grow);
                widget.onChanged?.call();
              },
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(widget.maxDigits),
              ],
              style: TextStyle(
                color: won ? p.primary : p.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
              decoration: const InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        );

    Widget side(String name, bool first) => Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textPrimary,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
            ),
            for (final (i, f) in draft._fields.indexed)
              field(
                first ? f.$1 : f.$2,
                many ? '$name, ${i + 1} setas' : name,
                i < score.length &&
                    (first
                        ? score[i].$1 > score[i].$2
                        : score[i].$2 > score[i].$1),
              ),
          ],
        );

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: QortTheme.card(p),
      child: Column(
        children: [
          if (many)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  const Spacer(),
                  for (var i = 1; i <= draft._fields.length; i++)
                    SizedBox(
                      width: width + 6,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(
                          '$i',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: p.textSecondary, fontSize: 12),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          side(widget.sideA, true),
          const SizedBox(height: 8),
          side(widget.sideB, false),
        ],
      ),
    );
  }
}

/// Lango rėmas: antraštė, taisyklė, turinys, klaida arba įspėjimas, mygtukas.
class ScoreSheetFrame extends StatelessWidget {
  const ScoreSheetFrame({
    super.key,
    required this.title,
    required this.children,
    required this.button,
    required this.onSubmit,
    this.hint,
    this.error,
    this.warning,
    this.footer,
  });

  final String title;
  final String? hint;
  final List<Widget> children;
  final String? error;
  final String? warning;
  final String button;
  final VoidCallback? onSubmit;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          16, 20, 16, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                hint!,
                style: TextStyle(color: p.textSecondary, height: 1.4),
              ),
            ),
          const SizedBox(height: 14),
          ...children,
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(error!, style: const TextStyle(color: Colors.redAccent)),
            ),
          if (warning != null)
            Container(
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFD97706).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$warning\nJei tikrai taip sužaidėte, siųskite.',
                style: TextStyle(color: p.textPrimary, height: 1.4),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: onSubmit,
            style:
                FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            child: Text(button),
          ),
          ?footer,
        ],
      ),
    );
  }
}
