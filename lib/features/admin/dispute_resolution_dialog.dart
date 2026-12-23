import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/datetime_utils.dart';
import '../tournament/match_scoring.dart';

enum DisputeChoice { keep, change }

/// Rodo skundą ir ginčijamą rezultatą. Grąžina null, jei uždaryta.
Future<DisputeChoice?> showDisputeResolutionDialog(
  BuildContext context, {
  required Map<String, dynamic> match,
  required String Function(dynamic userId) nameOf,
}) {
  final details = match['match_details'];
  final sets =
      details is Map ? details['score_str']?.toString().trim() ?? '' : '';
  final s1 = int.tryParse(match['score_p1']?.toString() ?? '');
  final s2 = int.tryParse(match['score_p2']?.toString() ?? '');
  final shown = shownScore(s1, s2, sets);
  final entered = s1 != null &&
      s2 != null &&
      !(details is Map && details['is_no_score'] == true);
  // Pagrindinis puslapis įvedusįjį rašo tik į `match_details`.
  final enteredBy = match['submitter_id'] ??
      (details is Map ? details['entered_by'] : null);
  final reason = match['dispute_reason']?.toString().trim() ?? '';
  final at = match['dispute_created_at'];

  return showDialog<DisputeChoice>(
    context: context,
    builder: (ctx) {
      final p = ctx.qortPalette;
      Widget text(String value, {bool strong = false}) => Text(
            value,
            style: TextStyle(
              color: strong ? p.textPrimary : p.textSecondary,
              fontSize: strong ? 16 : 13,
              fontWeight: strong ? FontWeight.bold : FontWeight.normal,
              height: 1.4,
            ),
          );
      return AlertDialog(
        backgroundColor: p.surface,
        title: Text(
          'Ginčijamas rezultatas',
          style: TextStyle(color: p.textPrimary, fontSize: 18),
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              text(
                '${nameOf(match['player1_id'])} – ${nameOf(match['player2_id'])}',
                strong: true,
              ),
              const SizedBox(height: 14),
              text(
                enteredBy == null
                    ? 'Įvestas rezultatas'
                    : 'Rezultatą įvedė ${nameOf(enteredBy)}',
              ),
              text(
                entered
                    ? '${shown.a}:${shown.b}'
                        '${shown.detail == null ? '' : ' (${shown.detail})'}'
                    : 'Rezultato nėra',
                strong: true,
              ),
              const SizedBox(height: 14),
              text([
                match['dispute_by_user_id'] == null
                    ? 'Skundas'
                    : 'Skundžia ${nameOf(match['dispute_by_user_id'])}',
                if (at != null)
                  DateFormat('MM-dd HH:mm')
                      .format(DateTimeUtils.fromIso(at.toString())),
              ].join(', ')),
              Text(
                reason.isEmpty ? 'Priežastis nenurodyta.' : reason,
                style: TextStyle(color: p.textPrimary, height: 1.4),
              ),
              const SizedBox(height: 14),
              text('Jūsų sprendimas bus galutinis ir užbaigs mačą.'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Atšaukti'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, DisputeChoice.change),
            child: const Text('Įvesti kitą'),
          ),
          if (entered)
            TextButton(
              onPressed: () => Navigator.pop(ctx, DisputeChoice.keep),
              child: Text('Palikti ${shown.a}:${shown.b}'),
            ),
        ],
      );
    },
  );
}
