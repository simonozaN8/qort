import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/datetime_utils.dart';

enum InviteAnswer { accepted, rejected, waiting }

/// Kvietimų siuntimo rezultatas.
class InviteResult {
  const InviteResult({required this.sent, this.xp = 0, this.reasons = const []});

  final int sent;
  final int xp;

  /// Kodėl kai kuriems varžovams kvietimas neišsiųstas.
  final List<String> reasons;

  factory InviteResult.fromRpc(Map result) => InviteResult(
        sent: (result['sent'] as num?)?.toInt() ?? 0,
        xp: (result['xp'] as num?)?.toInt() ?? 0,
        reasons: {
          for (final s in (result['skipped'] as List? ?? const []))
            _reason(s['reason']?.toString()),
        }.toList(),
      );

  static String _reason(String? code) => switch (code) {
        'deadline' => 'Laikas vėlesnis už mačo terminą.',
        'busy' => 'Tuo metu jau turite suderintą mačą.',
        'has_time' => 'Mačo laikas jau suderintas.',
        'organizer' => 'Šio etapo laikus skiria organizatorius.',
        'challenge' => 'Pirma turi būti priimtas iššūkis.',
        'no_opponent' => 'Varžovas dar nežinomas.',
        _ => 'Mačas jau baigtas arba nebegalioja.',
      };

  String get message => [
        if (sent > 0) 'Išsiųsta kvietimų: $sent.${xp > 0 ? ' +$xp XP' : ''}',
        if (sent == 0) 'Kvietimas neišsiųstas.',
        ...reasons,
      ].join(' ');
}

/// Mačo laiko kvietimai. Taisykles, XP ir pranešimus tvarko serveris.
class MatchProposalService {
  MatchProposalService._();

  static SupabaseClient get _client => Supabase.instance.client;

  static Future<InviteResult> send({
    required List<String> matchIds,
    required DateTime when,
    required String location,
  }) async {
    final result = await _client.rpc('send_match_invites', params: {
      'p_match_ids': matchIds,
      'p_when': DateTimeUtils.toIsoUtc(when),
      'p_location': location,
    });
    return InviteResult.fromRpc(result as Map);
  }

  /// [when] — `proposed_date`, kurį vartotojas matė.
  static Future<(InviteAnswer, int)> answer({
    required String matchId,
    required bool accept,
    required String when,
  }) async {
    final result = await _client.rpc('answer_match_invite', params: {
      'p_match_id': matchId,
      'p_accept': accept,
      'p_when': when,
    }) as Map;
    return (
      InviteAnswer.values.byName(result['state'].toString()),
      (result['xp'] as num?)?.toInt() ?? 0,
    );
  }

  /// Atšaukia sutartą laiką. `false` — laiką skyrė organizatorius, todėl tik
  /// pranešta jam. [when] — laikas, kurį vartotojas matė.
  static Future<bool> cancel({
    required String matchId,
    required String reason,
    required String when,
  }) async {
    final result = await _client.rpc('cancel_match_time', params: {
      'p_match_id': matchId,
      'p_reason': reason,
      'p_when': when,
    }) as Map;
    return result['state'] == 'cancelled';
  }

  /// Man (ar mano komandai) skirti kvietimai.
  static Future<List<Map<String, dynamic>>> mine() async {
    final rows = await _client.rpc('my_match_invites') as List;
    return [for (final r in rows) Map<String, dynamic>.from(r as Map)];
  }

  static String errorText(Object e) =>
      e is PostgrestException ? e.message : 'Nepavyko. Pabandykite dar kartą.';
}
