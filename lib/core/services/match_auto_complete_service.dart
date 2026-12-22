import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/tournament/tournament_engine.dart';
import '../constants/query_limits.dart';

/// Nepatvirtintus rezultatus kas minutę užskaito serveris
/// (`auto_complete_stale_matches`). Čia laimėtojai perkeliami į kitą raundą.
class MatchAutoCompleteService {
  static final _handled = <String>{};

  static Future<void> processForUser(String userId) async {
    final rows = await Supabase.instance.client
        .from('matches')
        .select('id, tournament_id')
        .or('player1_id.eq.$userId,player2_id.eq.$userId')
        .eq('status', 'completed')
        .eq('match_details->>auto_confirmed', 'true')
        .not('tournament_id', 'is', null)
        .gte(
          'completed_at',
          DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String(),
        )
        .limit(QueryLimits.autoCompleteMatches);
    final fresh = rows.where((m) => !_handled.contains(m['id'])).toList();
    for (final tId in {for (final m in fresh) m['tournament_id'].toString()}) {
      await TournamentEngine.reconcileBracketAdvances(tId);
    }
    _handled.addAll(fresh.map((m) => m['id'].toString()));
  }
}
