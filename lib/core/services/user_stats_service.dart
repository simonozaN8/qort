import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/query_limits.dart';
import '../theme/qort_design_system.dart';
import '../utils/display_names.dart';

/// Unifikuota vartotojo statistika: turnyras / treniruotė / atviras / blitz.
class UserStatsService {
  UserStatsService._();

  static final _client = Supabase.instance.client;

  static Map<String, dynamic>? _matchesCache;
  static DateTime? _matchesCacheTime;
  static const _cacheTtl = Duration(minutes: 5);

  /// Invalidate cache (po naujo mačo / pull-to-refresh).
  static void invalidateCache() {
    _matchesCache = null;
    _matchesCacheTime = null;
  }

  /// Visi completed mačai, kuriuose dalyvavo [userId] (įskaitant komandinius Blitz).
  static Future<List<UnifiedMatch>> getAllUserMatches(String userId) async {
    if (_matchesCache != null &&
        _matchesCache!['userId'] == userId &&
        _matchesCacheTime != null &&
        DateTime.now().difference(_matchesCacheTime!) < _cacheTtl) {
      return List<UnifiedMatch>.from(_matchesCache!['data'] as List);
    }

    // 1+2 paraleliai: individualūs mačai + dalyvavimas (su lobby sport)
    final parallel = await Future.wait([
      _client
          .from('matches')
          .select('''
            id, status, winner_id, player1_id, player2_id, tournament_id,
            score_p1, score_p2, completed_at, created_at, match_date, match_details,
            tournament:tournament_id(id, name, sport, format),
            p1:player1_id(id, nickname, name, surname),
            p2:player2_id(id, nickname, name, surname)
          ''')
          .or('player1_id.eq.$userId,player2_id.eq.$userId')
          .eq('status', 'completed')
          .order('match_date', ascending: false)
          .limit(500),
      _client
          .from('blitz_participants')
          .select('lobby_id, lobby:lobby_id(id, sport, name)')
          .eq('user_id', userId),
    ]);

    final individual =
        List<Map<String, dynamic>>.from(parallel[0] as List);
    final participation = List<Map<String, dynamic>>.from(parallel[1] as List);

    final seenIds = individual
        .map((m) => m['id']?.toString())
        .whereType<String>()
        .toSet();

    final sportByLobby = <String, String>{};
    final lobbyIds = <String>[];
    for (final p in participation) {
      final lid = p['lobby_id']?.toString();
      if (lid == null || lid.isEmpty) continue;
      lobbyIds.add(lid);
      final lobby = p['lobby'] is Map
          ? Map<String, dynamic>.from(p['lobby'] as Map)
          : null;
      final sport = lobby?['sport']?.toString();
      if (sport != null && sport.isNotEmpty) {
        sportByLobby[lid] = sport;
      }
    }

    // Komandiniai Blitz (ne player1/2) — paraleliai per lobby, ne N+1 seka
    final teamExtra = <Map<String, dynamic>>[];
    final uniqueLobbies = lobbyIds.toSet().take(40).toList();
    if (uniqueLobbies.isNotEmpty) {
      final lobbyRows = await Future.wait(
        uniqueLobbies.map(
          (lobbyId) => _client
              .from('matches')
              .select('''
                id, status, winner_id, player1_id, player2_id,
                score_p1, score_p2, completed_at, created_at, match_date, match_details
              ''')
              .filter('match_details->>lobby_id', 'eq', lobbyId)
              .eq('status', 'completed')
              .limit(QueryLimits.tournamentMatches),
        ),
      );

      for (final rows in lobbyRows) {
        for (final raw in (rows as List)) {
          final m = Map<String, dynamic>.from(raw as Map);
          final id = m['id']?.toString();
          if (id == null || seenIds.contains(id)) continue;

          final details = _jsonMap(m['match_details']);
          if (details['match_type']?.toString() != 'blitz') continue;

          final t1Players = _asStringList(details['team1_players']);
          final t2Players = _asStringList(details['team2_players']);
          final isInTeam =
              t1Players.contains(userId) || t2Players.contains(userId);
          final isPlayer12 = m['player1_id']?.toString() == userId ||
              m['player2_id']?.toString() == userId;

          if (isInTeam && !isPlayer12) {
            seenIds.add(id);
            teamExtra.add(m);
          }
        }
      }
    }

    // Sportas Blitz mačams — papildomai jei nėra iš participants join
    final missingLobbySports = <String>{};
    for (final m in [...individual, ...teamExtra]) {
      final details = _jsonMap(m['match_details']);
      final lid = details['lobby_id']?.toString();
      if (lid != null &&
          lid.isNotEmpty &&
          !sportByLobby.containsKey(lid)) {
        missingLobbySports.add(lid);
      }
    }
    if (missingLobbySports.isNotEmpty) {
      final lobbies = await _client
          .from('blitz_lobbies')
          .select('id, sport, name')
          .inFilter('id', missingLobbySports.toList());
      for (final l in (lobbies as List)) {
        final map = Map<String, dynamic>.from(l as Map);
        final id = map['id']?.toString();
        final sport = map['sport']?.toString();
        if (id != null && sport != null && sport.isNotEmpty) {
          sportByLobby[id] = sport;
        }
      }
    }

    // Trūkstami nickname'ai (kai embed nepavyko)
    final missingProfileIds = <String>{};
    for (final m in [...individual, ...teamExtra]) {
      final details = _jsonMap(m['match_details']);
      if (details['team1_id'] != null) continue;
      final p1 = m['p1'] as Map?;
      final p2 = m['p2'] as Map?;
      if (p1 == null && m['player1_id'] != null) {
        missingProfileIds.add(m['player1_id'].toString());
      }
      if (p2 == null && m['player2_id'] != null) {
        missingProfileIds.add(m['player2_id'].toString());
      }
    }

    final nickById = <String, String>{};
    if (missingProfileIds.isNotEmpty) {
      final profiles = await _client
          .from('profiles')
          .select('id, nickname, name, surname')
          .inFilter('id', missingProfileIds.toList());
      for (final p in (profiles as List)) {
        final map = Map<String, dynamic>.from(p as Map);
        final id = map['id']?.toString();
        if (id == null) continue;
        nickById[id] = DisplayNames.shortFromMap(map, fallback: 'Nežinomas');
      }
    }

    final results = <UnifiedMatch>[];
    for (final m in [...individual, ...teamExtra]) {
      results.add(
        _toUnified(
          m,
          userId,
          sportByLobby: sportByLobby,
          nickById: nickById,
        ),
      );
    }

    // Išoriniai įrašai → UnifiedMatch (mode=external)
    try {
      final externalRecords = await _client
          .from('external_records')
          .select('*, sets:match_sets(*)')
          .eq('user_id', userId)
          .order('date_played', ascending: false)
          .limit(500);

      for (final raw in (externalRecords as List)) {
        final e = Map<String, dynamic>.from(raw as Map);
        final id = e['id']?.toString();
        if (id == null) continue;

        final recordType = e['record_type']?.toString() ?? 'friendly';
        final sport = e['sport']?.toString();
        final completedAt = _parseDate(e['date_played'] ?? e['created_at']) ??
            DateTime.now();

        var iWon = false;
        if (recordType == 'friendly') {
          iWon = e['i_won'] == true;
        } else {
          final place = (e['place_taken'] as num?)?.toInt();
          iWon = place != null && place > 0 && place <= 3;
        }

        String opponentName;
        if (recordType == 'friendly') {
          opponentName = e['opponent_name']?.toString() ?? 'Nežinomas';
        } else {
          opponentName = e['tournament_name']?.toString() ?? 'Turnyras';
        }

        var scoreStr = '';
        final sets = e['sets'] as List?;
        if (sets != null && sets.isNotEmpty) {
          final sorted = List<Map<String, dynamic>>.from(
            sets.map((s) => Map<String, dynamic>.from(s as Map)),
          )..sort(
              (a, b) => ((a['set_number'] as num?)?.toInt() ?? 0).compareTo(
                (b['set_number'] as num?)?.toInt() ?? 0,
              ),
            );
          scoreStr = sorted
              .map((s) =>
                  '${s['my_score'] ?? '?'}-${s['opponent_score'] ?? '?'}')
              .join(', ');
        }
        if (scoreStr.isEmpty && e['notes'] != null) {
          scoreStr = e['notes'].toString();
        }
        if (scoreStr.isEmpty && recordType == 'tournament') {
          final place = e['place_taken'];
          scoreStr = place != null ? '$place vieta' : '';
        }

        results.add(
          UnifiedMatch(
            id: id,
            mode: 'external',
            sport: (sport != null && sport.isNotEmpty) ? sport : null,
            tournamentName: recordType == 'tournament'
                ? e['tournament_name']?.toString()
                : null,
            opponentName: opponentName,
            myTeamName: null,
            iWon: iWon,
            isBye: false,
            scoreStr: scoreStr.isEmpty ? '—' : scoreStr,
            completedAt: completedAt,
          ),
        );
      }
    } catch (e) {
      debugPrint('UserStatsService external_records: $e');
    }

    results.sort((a, b) => b.completedAt.compareTo(a.completedAt));

    _matchesCache = {'userId': userId, 'data': results};
    _matchesCacheTime = DateTime.now();

    return results;
  }

  static UnifiedMatch _toUnified(
    Map<String, dynamic> m,
    String userId, {
    required Map<String, String> sportByLobby,
    required Map<String, String> nickById,
  }) {
    final details = _jsonMap(m['match_details']);
    final tournament = m['tournament'] is Map
        ? Map<String, dynamic>.from(m['tournament'] as Map)
        : null;
    final isBlitz = details['match_type']?.toString() == 'blitz';
    final isBye = details['is_bye'] == true ||
        details['is_bye']?.toString() == 'true';

    String? sport = tournament?['sport']?.toString();
    if (sport == null || sport.isEmpty) {
      sport = details['sport']?.toString();
    }
    if ((sport == null || sport.isEmpty) && details['lobby_id'] != null) {
      sport = sportByLobby[details['lobby_id'].toString()];
    }

    final String mode;
    if (isBlitz) {
      mode = 'blitz';
    } else if (tournament != null || m['tournament_id'] != null) {
      mode = 'tournament';
    } else {
      // open_match skelbimai ir privatūs mačai — ta pati „Treniruotė“ kategorija
      mode = 'training';
    }

    final t1Id = details['team1_id']?.toString();
    final t2Id = details['team2_id']?.toString();
    final winnerTeamId = details['winner_team_id']?.toString();
    final t1Players = _asStringList(details['team1_players']);
    final t2Players = _asStringList(details['team2_players']);
    final isTeamMatch = t1Id != null;
    final winnerId = m['winner_id']?.toString();

    var iWon = false;
    if (isTeamMatch) {
      if (winnerTeamId != null) {
        if (t1Players.contains(userId)) {
          iWon = winnerTeamId == t1Id;
        } else if (t2Players.contains(userId)) {
          iWon = winnerTeamId == t2Id;
        }
      }
    } else {
      iWon = winnerId == userId;
    }

    String? opponentName;
    String? opponentUserId;
    String? myTeamName;
    if (isTeamMatch) {
      final t1Name = details['team1_name']?.toString();
      final t2Name = details['team2_name']?.toString();
      final iAmInT1 = t1Players.contains(userId);
      myTeamName = iAmInT1 ? t1Name : t2Name;
      opponentName = iAmInT1 ? t2Name : t1Name;
    } else {
      final p1 = m['p1'] is Map ? Map<String, dynamic>.from(m['p1'] as Map) : null;
      final p2 = m['p2'] is Map ? Map<String, dynamic>.from(m['p2'] as Map) : null;
      final p1Id = m['player1_id']?.toString();
      final p2Id = m['player2_id']?.toString();
      if (p1Id == userId) {
        opponentUserId = p2Id;
        opponentName = p2 != null
            ? _displayName(p2)
            : nickById[p2Id ?? ''] ?? 'Nežinomas';
      } else {
        opponentUserId = p1Id;
        opponentName = p1 != null
            ? _displayName(p1)
            : nickById[p1Id ?? ''] ?? 'Nežinomas';
      }
    }

    final scoreStr = details['score_str']?.toString().trim().isNotEmpty == true
        ? details['score_str'].toString()
        : '${m['score_p1'] ?? 0}-${m['score_p2'] ?? 0}';

    final completedAt = _parseDate(
          m['completed_at'] ?? m['match_date'] ?? m['created_at'],
        ) ??
        DateTime.now();

    return UnifiedMatch(
      id: m['id'].toString(),
      mode: mode,
      sport: (sport != null && sport.isNotEmpty) ? sport : null,
      tournamentName: tournament?['name']?.toString(),
      opponentName: opponentName ?? 'Nežinomas',
      opponentUserId: opponentUserId,
      myTeamName: myTeamName,
      iWon: iWon,
      isBye: isBye,
      scoreStr: scoreStr,
      completedAt: completedAt,
    );
  }

  /// XP istorija iš `points_ledger` (vienas šaltinis tiesos).
  static Future<List<Map<String, dynamic>>> getXpHistory(String userId) async {
    return _ledgerHistory(userId, 'xp');
  }

  /// XP už šiandien (nuo vietinio vidurnakčio) iš `points_ledger`.
  static Future<int> getXpToday(String userId) async {
    final now = DateTime.now();
    final localMidnight = DateTime(now.year, now.month, now.day);
    final sinceUtc = localMidnight.toUtc().toIso8601String();

    final rows = await _client
        .from('points_ledger')
        .select('amount')
        .eq('user_id', userId)
        .eq('point_type', 'xp')
        .gte('created_at', sinceUtc);

    var total = 0;
    for (final r in rows as List) {
      total += (r['amount'] as num?)?.toInt() ?? 0;
    }
    return total;
  }

  /// BP istorija iš `points_ledger`. Optional [sport] filtras.
  static Future<List<Map<String, dynamic>>> getBpHistory(
    String userId, {
    String? sport,
  }) async {
    return _ledgerHistory(userId, 'bp', sport: sport);
  }

  static Future<List<Map<String, dynamic>>> _ledgerHistory(
    String userId,
    String pointType, {
    String? sport,
  }) async {
    var query = _client
        .from('points_ledger')
        .select(
          'amount, balance_after, action_code, label, created_at, sport',
        )
        .eq('user_id', userId)
        .eq('point_type', pointType);

    if (sport != null && sport.isNotEmpty) {
      query = query.eq('sport', sport);
    }

    final result = await query.order('created_at', ascending: true);

    final events = <Map<String, dynamic>>[];
    var cumulative = 0;

    for (final r in (result as List)) {
      final map = Map<String, dynamic>.from(r as Map);
      final amount = (map['amount'] as num?)?.toInt() ?? 0;
      cumulative += amount;
      final action = map['action_code']?.toString() ?? '';
      // Su sport filtru balance_after gali būti globalus — naudok running sum
      final useRunning = sport != null && sport.isNotEmpty;
      final balanceAfter = useRunning
          ? null
          : (map['balance_after'] as num?)?.toInt();
      events.add({
        'date': map['created_at']?.toString() ?? '',
        'amount': amount,
        'action': action,
        'label': map['label']?.toString().isNotEmpty == true
            ? map['label'].toString()
            : _ledgerLabel(action),
        'cumulative': balanceAfter ?? cumulative,
      });
    }

    return events;
  }

  static String _ledgerLabel(String action) {
    switch (action) {
      case 'welcome_bonus':
        return 'Sveikas atvykęs!';
      case 'blitz_lobby_created':
        return 'Sukurta Blitz lobby';
      case 'blitz_lobby_joined':
        return 'Prisijungei prie Blitz';
      case 'tournament_registered':
        return 'Užregistruotas turnyre';
      case 'match_won':
        return 'Laimėjai mačą';
      case 'match_lost':
        return 'Pralaimėjai mačą';
      case 'blitz_match_won':
        return 'Laimėjai Blitz mačą';
      case 'blitz_match_lost':
        return 'Pralaimėjai Blitz mačą';
      case 'blitz_bp_won':
        return 'Blitz laimėjimas';
      case 'blitz_bp_lost':
        return 'Blitz pralaimėjimas';
      case 'balance_reconciliation':
        return 'Balanso sinchronizacija';
      default:
        return action.isEmpty ? 'Taškų pakeitimas' : action;
    }
  }

  /// RP istorija pagal sportą — `user_sports.rp_history`.
  /// Grąžina chart-friendly formatą: date, amount (delta), cumulative, label.
  static Future<List<Map<String, dynamic>>> getRpHistoryForSport(
    String userId,
    String sport,
  ) async {
    final result = await _client
        .from('user_sports')
        .select('rp_history')
        .eq('user_id', userId)
        .eq('sport', sport)
        .maybeSingle();

    final raw = (result?['rp_history'] as List?) ?? [];
    final history = raw
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    final events = <Map<String, dynamic>>[];
    var prevRp = 0;
    for (final h in history) {
      final rp = (h['rp'] as num?)?.toInt() ?? 0;
      final delta = rp - prevRp;
      prevRp = rp;
      events.add({
        'date': h['date']?.toString() ?? '',
        'amount': delta,
        'action': 'rp_change',
        'label': h['event']?.toString() ?? 'RP pokytis',
        'cumulative': rp,
      });
    }
    return events;
  }

  static String _displayName(Map<String, dynamic> profile) {
    return DisplayNames.shortFromMap(profile, fallback: 'Nežinomas');
  }

  static Map<String, dynamic> _jsonMap(dynamic raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(
        raw.map((k, v) => MapEntry(k.toString(), v)),
      );
    }
    return <String, dynamic>{};
  }

  static List<String> _asStringList(dynamic raw) {
    if (raw is! List) return [];
    return raw.map((e) => e.toString()).toList();
  }

  static DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    return DateTime.tryParse(raw.toString());
  }
}

class UnifiedMatch {
  final String id;
  /// mode: blitz / tournament / training / external
  final String mode;
  final String? sport;
  final String? tournamentName;
  final String opponentName;
  /// 1v1 varžovo user id (jei žinomas). Team / external — null.
  final String? opponentUserId;
  final String? myTeamName;
  final bool iWon;
  final bool isBye;
  final String scoreStr;
  final DateTime completedAt;

  const UnifiedMatch({
    required this.id,
    required this.mode,
    this.sport,
    this.tournamentName,
    required this.opponentName,
    this.opponentUserId,
    this.myTeamName,
    required this.iWon,
    required this.isBye,
    required this.scoreStr,
    required this.completedAt,
  });

  String get modeLabel {
    switch (mode) {
      case 'blitz':
        return 'Blitz';
      case 'tournament':
        return 'Turnyras';
      case 'training':
        return 'Treniruotė';
      case 'external':
        return 'Išorinis';
      default:
        return 'Mačas';
    }
  }

  Color get modeColor {
    switch (mode) {
      case 'blitz':
        return QortDesignSystem.blitz;
      case 'tournament':
        return QortDesignSystem.competition;
      case 'training':
        return QortDesignSystem.training;
      case 'external':
        return const Color(0xFFD85A30);
      default:
        return QortDesignSystem.textMuted;
    }
  }
}
