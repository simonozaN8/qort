import 'package:supabase_flutter/supabase_flutter.dart';

/// Asmeniniai organizatoriaus priminimai (`send_tournament_reminders`).
/// Tekstą ir gavėjus parenka serveris.
class TournamentReminderService {
  TournamentReminderService._();

  static Future<({int notified, int skipped})> send({
    required String tournamentId,
    List<String> matchIds = const [],
    List<String> participantIds = const [],
  }) async {
    final res = await Supabase.instance.client.rpc(
      'send_tournament_reminders',
      params: {
        'p_tournament_id': tournamentId,
        'p_match_ids': matchIds,
        'p_participant_ids': participantIds,
      },
    );
    return (
      notified: (res['notified'] as num).toInt(),
      skipped: (res['skipped'] as num).toInt(),
    );
  }
}
