import 'package:supabase_flutter/supabase_flutter.dart';

/// Kuo prisijungęs vartotojas yra turnyre. Padėjėjas veda rezultatus ir laikus;
/// mokėjimai, etapai ir užbaigimas — tik valdytojui (tikrina serveris).
enum TournamentRole { manager, helper }

class TournamentHelperService {
  TournamentHelperService._();

  static SupabaseClient get _client => Supabase.instance.client;

  /// Null — vartotojas šio turnyro neveda.
  static Future<TournamentRole?> role(String tournamentId) async =>
      switch (await _client.rpc(
        'tournament_role',
        params: {'p_tournament_id': tournamentId},
      )) {
        'manager' => TournamentRole.manager,
        'helper' => TournamentRole.helper,
        _ => null,
      };

  /// Be [query] — turnyro padėjėjai, su [query] — paieškos rezultatai.
  static Future<List<Map<String, dynamic>>> list(
    String tournamentId, {
    String? query,
  }) async {
    final res = await _client.rpc(
      'list_tournament_helpers',
      params: {'p_tournament_id': tournamentId, 'p_query': query},
    );
    return List<Map<String, dynamic>>.from(res as List);
  }

  static Future<void> setHelper(
    String tournamentId,
    String userId,
    bool allowed,
  ) =>
      _client.rpc('set_tournament_helper', params: {
        'p_tournament_id': tournamentId,
        'p_user_id': userId,
        'p_allowed': allowed,
      });

  /// Turnyrai, kuriuos vartotojas padeda vesti.
  static Future<List<Map<String, dynamic>>> helping(String userId) async {
    final rows = await _client
        .from('tournament_helpers')
        .select('tournaments(*)')
        .eq('user_id', userId)
        .order('created_at', ascending: false);
    return [
      for (final r in rows)
        if (r['tournaments'] is Map)
          Map<String, dynamic>.from(r['tournaments'] as Map),
    ];
  }
}
