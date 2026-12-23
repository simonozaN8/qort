import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/match_proposal_service.dart';
import '../../../core/utils/datetime_utils.dart';
import '../match_scoring.dart';
import 'rotation.dart';

/// Serverio veiksmai su besikeičiančiomis poromis.
class RotationService {
  const RotationService();

  static SupabaseClient get _client => Supabase.instance.client;

  Future<List<RotationStage>> state(String tournamentId) async {
    final rows = await _client
        .rpc('rotation_state', params: {'p_tournament_id': tournamentId});
    return [for (final r in rows as List) RotationStage(r as Map)];
  }

  Future<List<RotationMeeting>> mine() async {
    final rows = await _client.rpc('my_rotation_meetings');
    return [
      for (final r in rows as List)
        RotationMeeting(Map<String, dynamic>.from(r as Map)),
    ];
  }

  /// Kiek ratų baigta mano turnyruose, pagal turnyro id.
  Future<Map<String, ({int done, int rounds})>> progress() async {
    final rows = await _client.rpc('my_rotation_progress') as Map;
    return {
      for (final e in rows.entries)
        e.key.toString(): (
          done: (e.value['done'] as num).toInt(),
          rounds: (e.value['rounds'] as num).toInt(),
        ),
    };
  }

  Future<void> start(String tournamentId, String stage, {required bool replace}) =>
      _client.rpc('rotation_start', params: {
        'p_tournament_id': tournamentId,
        'p_stage': stage,
        'p_replace': replace,
      });

  Future<void> reset(String tournamentId) =>
      _client.rpc('rotation_reset', params: {'p_tournament_id': tournamentId});

  Future<bool> nextRound(String tournamentId, String stage) async =>
      await _client.rpc('rotation_next_round', params: {
        'p_tournament_id': tournamentId,
        'p_stage': stage,
      }) ==
      true;

  Future<InviteResult> propose(String id, DateTime when, String location) async {
    final r = await _client.rpc('rotation_propose', params: {
      'p_meeting': id,
      'p_when': DateTimeUtils.toIsoUtc(when),
      'p_location': location,
    });
    return InviteResult.fromRpc(r as Map);
  }

  /// [when] — laikas, kurį vartotojas matė.
  Future<(InviteAnswer, int)> answer(String id, bool accept, String when) async {
    final r = await _client.rpc('rotation_answer', params: {
      'p_meeting': id,
      'p_accept': accept,
      'p_when': when,
    }) as Map;
    return (
      InviteAnswer.values.byName(r['state'].toString()),
      (r['xp'] as num?)?.toInt() ?? 0,
    );
  }

  /// `false` — laiką skyrė organizatorius, todėl tik pranešta jam.
  Future<bool> cancel(String id, String reason, String when) async {
    final r = await _client.rpc('rotation_cancel', params: {
      'p_meeting': id,
      'p_reason': reason,
      'p_when': when,
    }) as Map;
    return r['state'] == 'cancelled';
  }

  /// `true` — užskaityta iškart, `false` — laukiama kitų patvirtinimo.
  Future<bool> submit(
    String id,
    List<List<ScorePair>?> scores, {
    required bool sets,
  }) async {
    final r = await _client.rpc('rotation_submit', params: {
      'p_meeting': id,
      'p_scores': [
        for (final score in scores)
          if (score == null)
            null
          else if (sets)
            [for (final (a, b) in score) [a, b]]
          else
            [score.first.$1, score.first.$2],
      ],
    }) as Map;
    return r['state'] == 'completed';
  }

  Future<void> confirm(String id) =>
      _client.rpc('rotation_confirm', params: {'p_meeting': id});

  Future<void> dispute(String id, String reason) =>
      _client.rpc('rotation_dispute',
          params: {'p_meeting': id, 'p_reason': reason});

  Future<void> schedule(String id, String when, String location) =>
      _client.rpc('rotation_schedule', params: {
        'p_meeting': id,
        'p_when': when,
        'p_location': location,
      });

  Future<void> replace(String id, String oldPlayer, String newPlayer) =>
      _client.rpc('rotation_replace', params: {
        'p_meeting': id,
        'p_old': oldPlayer,
        'p_new': newPlayer,
      });
}
