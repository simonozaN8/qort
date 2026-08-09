import 'package:supabase_flutter/supabase_flutter.dart';

/// Achievements + active badges + sport win-streak helper.
class AchievementService {
  AchievementService._();

  static final _client = Supabase.instance.client;

  /// Patikrina ir atrakina naujus pasiekimus. Grąžina naujai atrakintus.
  static Future<List<Map<String, dynamic>>> checkAndUnlock(String userId) async {
    final result = await _client.rpc(
      'check_user_achievements',
      params: {'p_user_id': userId},
    );
    return _asMapList(result);
  }

  /// Visi pasiekimai + unlock statusas.
  static Future<List<Map<String, dynamic>>> getAllAchievements(
    String userId,
  ) async {
    final result = await _client.rpc(
      'get_user_achievements',
      params: {'p_user_id': userId},
    );
    return _asMapList(result);
  }

  /// Aktyvūs (nepasibaigę) badge'ai.
  static Future<List<Map<String, dynamic>>> getActiveBadges(
    String userId,
  ) async {
    final result = await _client
        .from('active_badges')
        .select('*')
        .eq('user_id', userId)
        .eq('is_active', true)
        .gte('expires_at', DateTime.now().toUtc().toIso8601String())
        .order('earned_at', ascending: false);
    return _asMapList(result);
  }

  /// Live win streak pasirinktame sporte (be bye).
  static Future<int> getWinStreakForSport(String userId, String sport) async {
    final matches = await _client
        .from('matches')
        .select(
          'winner_id, player1_id, player2_id, match_details, completed_at, '
          'tournament:tournament_id(sport)',
        )
        .or('player1_id.eq.$userId,player2_id.eq.$userId')
        .eq('status', 'completed')
        .order('completed_at', ascending: false)
        .limit(30);

    var streak = 0;
    for (final raw in (matches as List)) {
      final m = Map<String, dynamic>.from(raw as Map);
      final details = m['match_details'] is Map
          ? Map<String, dynamic>.from(m['match_details'] as Map)
          : <String, dynamic>{};

      final tournament = m['tournament'] is Map
          ? Map<String, dynamic>.from(m['tournament'] as Map)
          : null;
      final matchSport = tournament?['sport']?.toString() ??
          details['sport']?.toString();

      // Blitz sportas gali būti per lobby — jei nėra sporto, praleidžiam
      if (matchSport == null ||
          matchSport.toLowerCase() != sport.toLowerCase()) {
        continue;
      }

      final isBye = details['is_bye'] == true ||
          details['is_bye']?.toString() == 'true';
      if (isBye) continue;

      final winnerId = m['winner_id']?.toString();
      final winnerTeamId = details['winner_team_id']?.toString();
      final t1Id = details['team1_id']?.toString();
      final t2Id = details['team2_id']?.toString();
      final t1Players = _asStringList(details['team1_players']);
      final t2Players = _asStringList(details['team2_players']);

      var iWon = false;
      if (winnerTeamId != null && t1Id != null) {
        if (t1Players.contains(userId)) {
          iWon = winnerTeamId == t1Id;
        } else if (t2Players.contains(userId)) {
          iWon = winnerTeamId == t2Id;
        }
      } else {
        iWon = winnerId == userId;
      }

      if (iWon) {
        streak++;
      } else {
        break;
      }
    }

    return streak;
  }

  static List<Map<String, dynamic>> _asMapList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  static List<String> _asStringList(dynamic raw) {
    if (raw is! List) return [];
    return raw.map((e) => e.toString()).toList();
  }
}
