import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/tournament/rotation/rotation.dart';
import '../../features/tournament/stage_mode.dart';
import '../constants/query_limits.dart';
import '../utils/match_deadline.dart';
import 'match_auto_complete_service.dart';
import 'match_auto_activate_service.dart';
import 'match_proposal_service.dart';
import 'user_profile_loader.dart';

/// Kurioje pagrindinio ekrano dalyje rodomas mačas.
enum HomeMatchPlace { confirmed, challenge, unscheduled, hidden }

HomeMatchPlace homeMatchPlace(Map m, String userId, {DateTime? now}) {
  final status = m['status']?.toString() ?? 'pending';
  if (status == 'played_waiting') return HomeMatchPlace.confirmed;
  if (!const {'pending', 'scheduled', 'active'}.contains(status)) {
    return HomeMatchPlace.hidden;
  }
  final tournament = m['tournaments'];
  if (tournament is Map &&
      (tournament['finished_at'] != null ||
          const {'finished', 'cancelled', 'archived'}
              .contains(tournament['status']))) {
    return HomeMatchPlace.hidden;
  }
  if (m['scheduled_time'] != null || m['match_date'] != null) {
    return HomeMatchPlace.confirmed;
  }
  final details = m['match_details'];
  final isBlitz = details is Map && details['lobby_id'] != null;
  if (isBlitz || m['player1_id'] == null || m['player2_id'] == null) {
    return status == 'pending'
        ? HomeMatchPlace.hidden
        : HomeMatchPlace.confirmed;
  }
  if (m['stage'] == 'ladder' && status == 'pending') {
    return m['player2_id'] == userId
        ? HomeMatchPlace.challenge
        : HomeMatchPlace.confirmed;
  }
  final stages = tournament is Map ? tournament['stages_config'] : null;
  if (StageMode.ofMatch(m, stages is List ? stages : const []) ==
      StageMode.organizer) {
    return HomeMatchPlace.confirmed;
  }
  final proposed = DateTime.tryParse('${m['proposed_date']}');
  final invited = m['is_proposal_active'] == true &&
      proposed != null &&
      proposed.isAfter(now ?? DateTime.now());
  // Varžovo kvietimas rodomas atskira kortele.
  if (invited && m['proposer_id'] != userId) return HomeMatchPlace.hidden;
  return HomeMatchPlace.unscheduled;
}

class HomeDashboardData {
  final List<dynamic> allMatches;
  final List<dynamic> confirmedMatches;
  final List<dynamic> incomingProposals;
  final List<dynamic> unscheduledMatches;
  final List<dynamic> myTournaments;

  const HomeDashboardData({
    required this.allMatches,
    required this.confirmedMatches,
    required this.incomingProposals,
    required this.unscheduledMatches,
    required this.myTournaments,
  });

  /// Turnyrų progreso tekstai (liko kaip home_screen logikoje).
  static void enrichTournamentProgress({
    required List<dynamic> myTournaments,
    required List<dynamic> allMatches,
    Map<String, ({int done, int rounds})> rotation = const {},
  }) {
    for (final t in myTournaments) {
      final tData = t['tournaments'];
      if (tData == null) continue;

      final tId = t['tournament_id'];
      final tMatches =
          allMatches.where((m) => m['tournament_id'] == tId).toList();
      final totalM = tMatches.length;
      final completedM =
          tMatches.where((m) => m['status'] == 'completed').length;

      double prog = 0.0;
      String statText = "";

      var isLadder = tData['format'] == 'Ladder (Piramidė)';
      if (tData['stages_config'] != null) {
        try {
          final stages = List<dynamic>.from(tData['stages_config']);
          if (stages.isNotEmpty &&
              stages[0]['format'].toString().contains('Ladder')) {
            isLadder = true;
          }
        } catch (_) {}
      }

      final endDt = tData['end_date'] != null
          ? DateTime.tryParse(tData['end_date'])
          : null;
      final startDt = tData['start_date'] != null
          ? DateTime.tryParse(tData['start_date'])
          : null;

      var daysLeft = 0;
      if (endDt != null) {
        daysLeft = endDt.difference(DateTime.now()).inDays;
      }

      if (isLadder) {
        if (startDt != null && endDt != null) {
          final totalSec = endDt.difference(startDt).inSeconds;
          final elapSec = DateTime.now().difference(startDt).inSeconds;
          if (totalSec > 0) prog = (elapSec / totalSec).clamp(0.0, 1.0);
        }
        statText = daysLeft > 0
            ? "Liko $daysLeft d."
            : (daysLeft == 0 ? "Baigiasi šiandien!" : "Baigėsi");
      } else {
        if (totalM > 0) {
          prog = completedM / totalM;
          statText = "Sužaista $completedM/$totalM";
        } else if (hasRotation(tData['stages_config'])) {
          final r = rotation['$tId'];
          if (r == null || r.rounds == 0) {
            statText = "Besikeičiančios poros";
          } else {
            prog = (r.done / r.rounds).clamp(0.0, 1.0);
            statText = "Baigta ratų: ${r.done} iš ${r.rounds}";
          }
        } else {
          statText = "Laukiama tvarkaraščio";
        }
        if (endDt != null && daysLeft >= 0 && totalM > 0) {
          statText += " (liko $daysLeft d.)";
        }
      }

      t['calculated_progress'] = prog;
      t['status_text'] = statText;
    }
  }
}

/// Pagrindinio ekrano duomenys — mačai, pasiūlymai, turnyrai.
class HomeDashboardService {
  HomeDashboardService._();

  static SupabaseClient get _client => Supabase.instance.client;

  static Future<List<Map<String, dynamic>>> _invites() async {
    try {
      return await MatchProposalService.mine();
    } catch (e) {
      debugPrint('Kvietimai nepasiekiami: $e');
      return const [];
    }
  }

  static Future<HomeDashboardData> load(String userId) async {
    final myTourneysRes = await _client
        .from('tournament_participants')
        .select('tournament_id, tournaments(*)')
        .eq('user_id', userId)
        .limit(QueryLimits.myTournaments);

    await MatchAutoCompleteService.processForUser(userId);
    await MatchAutoActivateService.processForUser(userId);

    final myMatchesRes = await _client
        .from('matches')
        .select('*, tournaments(name, sport, format, stages_config, '
            'end_date, status, finished_at)')
        .or('player1_id.eq.$userId,player2_id.eq.$userId')
        .order('created_at', ascending: false)
        .limit(QueryLimits.homeMatches);

    final opponentIds = <String>{};
    for (final m in myMatchesRes) {
      if (m['player1_id'] != null && m['player1_id'] != userId) {
        opponentIds.add(m['player1_id'] as String);
      }
      if (m['player2_id'] != null && m['player2_id'] != userId) {
        opponentIds.add(m['player2_id'] as String);
      }
    }

    final oppNames =
        await UserProfileLoader.loadDisplayNames(opponentIds.toList());

    final confirmed = <dynamic>[];
    final incoming = <dynamic>[
      for (final invite in await _invites())
        {...invite, 'card_type': 'time_proposal'},
    ];
    final unscheduled = <dynamic>[];

    for (final m in myMatchesRes) {
      final oppId = (m['player1_id'] == userId)
          ? m['player2_id']
          : m['player1_id'];
      final tournament = m['tournaments'];
      m['opponent_name'] = oppId != null
          ? (oppNames[oppId] ?? "Nežinomas varžovas")
          : "Laukia varžovo...";
      m['tournament_name'] = tournament?['name'] ?? "Turnyras";
      m['deadline'] = tournament == null
          ? null
          : matchDeadline(
              m,
              stages: tournament['stages_config'],
              tournamentEnd: tournament['end_date'],
            );

      switch (homeMatchPlace(m, userId)) {
        case HomeMatchPlace.confirmed:
          confirmed.add(m);
        case HomeMatchPlace.challenge:
          m['card_type'] = 'ladder_challenge';
          incoming.add(m);
        case HomeMatchPlace.unscheduled:
          unscheduled.add(m);
        case HomeMatchPlace.hidden:
      }
    }

    // Ištrynus turnyrą dalyviai lieka (ON DELETE SET NULL) — home rodo tik
    // gyvus turnyrus. Archyvuoti / atšaukti iš „Mano turnyrai“ nerodome.
    final myTournaments = List<dynamic>.from(myTourneysRes).where((row) {
      if (row['tournament_id'] == null) return false;
      final data = row['tournaments'];
      if (data is! Map) return false;
      final status = data['status']?.toString() ?? '';
      if (status == 'archived' || status == 'cancelled') return false;
      return true;
    }).toList();

    return HomeDashboardData(
      allMatches: List<dynamic>.from(myMatchesRes),
      confirmedMatches: confirmed,
      incomingProposals: incoming,
      unscheduledMatches: unscheduled,
      myTournaments: myTournaments,
    );
  }
}
