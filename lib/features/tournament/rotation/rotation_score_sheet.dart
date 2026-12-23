import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/services/match_proposal_service.dart';
import '../../../core/theme/qort_palette_extension.dart';
import 'rotation.dart';

/// Visų grupės mačų rezultatai vienu kartu. Grąžina tai, ką grąžino [submit].
class RotationScoreSheet extends StatefulWidget {
  const RotationScoreSheet({
    super.key,
    required this.meeting,
    required this.submit,
    required this.finalSay,
  });

  final RotationMeeting meeting;
  final Future<bool> Function(List<(int, int)?> scores) submit;

  /// Veda organizatorius: patvirtinimo nereikia.
  final bool finalSay;

  @override
  State<RotationScoreSheet> createState() => _RotationScoreSheetState();
}

class _RotationScoreSheetState extends State<RotationScoreSheet> {
  late final _fields = [
    for (final g in widget.meeting.games)
      (
        TextEditingController(text: g.score?.$1.toString()),
        TextEditingController(text: g.score?.$2.toString()),
      ),
  ];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final (a, b) in _fields) {
      a.dispose();
      b.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final scores = <(int, int)?>[];
    String? error;
    for (final (i, (a, b)) in _fields.indexed) {
      final x = int.tryParse(a.text), y = int.tryParse(b.text);
      if (a.text.isEmpty && b.text.isEmpty) {
        scores.add(null);
      } else if (x == null || y == null) {
        error ??= '${i + 1} mače įveskite abiejų porų taškus.';
      } else if (x == 0 && y == 0) {
        error ??= '${i + 1} mačas 0 : 0. Jei nežaidėte, palikite tuščią.';
      } else {
        scores.add((x, y));
      }
    }
    if (error == null && scores.every((s) => s == null)) {
      error = 'Įveskite bent vieno mačo rezultatą.';
    }
    setState(() => _error = error);
    if (error != null) return;
    setState(() => _busy = true);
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
    Widget field(TextEditingController c, String label) => SizedBox(
          width: 64,
          child: Semantics(
            label: label,
            child: TextField(
              controller: c,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(2),
              ],
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
              decoration: const InputDecoration(isDense: true),
            ),
          ),
        );
    Widget pair(List<String> ids, TextEditingController c) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  m.namesOf(ids),
                  style: TextStyle(color: p.textPrimary),
                ),
              ),
              const SizedBox(width: 12),
              field(c, 'Taškai: ${m.namesOf(ids)}'),
            ],
          ),
        );
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Grupės rezultatai',
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Kiekvienas žaidėjas gauna savo poros taškus. Nesužaistą mačą '
            'palikite tuščią.',
            style: TextStyle(color: p.textSecondary, height: 1.4),
          ),
          for (final (i, g) in m.games.indexed) ...[
            const Divider(height: 24),
            Text(
              '${i + 1} mačas',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
            pair(g.a, _fields[i].$1),
            pair(g.b, _fields[i].$2),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _submit,
            style:
                FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            child: Text(_busy
                ? 'Siunčiama…'
                : widget.finalSay
                    ? 'Išsaugoti rezultatus'
                    : 'Siųsti kitiems patvirtinti'),
          ),
        ],
      ),
    );
  }
}
