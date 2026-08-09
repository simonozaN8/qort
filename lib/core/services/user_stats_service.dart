import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/query_limits.dart';
import '../theme/qort_design_system.dart';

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
            p1:player1_id(id, nickname, name),
            p2:player2_id(id, nickname, name)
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
          .select('id, nickname, name')
          .inFilter('id', missingProfileIds.toList());
      for (final p in (profiles as List)) {
        final map = Map<String, dynamic>.from(p as Map);
        final id = map['id']?.toString();
        if (id == null) continue;
        nickById[id] = _displayName(map);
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
        opponentName = p2 != null
            ? _displayName(p2)
            : nickById[p2Id ?? ''] ?? 'Nežinomas';
      } else {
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
      myTeamName: myTeamName,
      iWon: iWon,
      isBye: isBye,
      scoreStr: scoreStr,
      completedAt: completedAt,
    );
  }

  /// XP istorija — rekonstruota iš esamų lentelių (kol nėra xp_events).
  static Future<List<Map<String, dynamic>>> getXpHistory(String userId) async {
    final events = <Map<String, dynamic>>[];

    final profile = await _client
        .from('profiles')
        .select('created_at, xp, total_xp')
        .eq('id', userId)
        .maybeSingle();

    if (profile != null && profile['created_at'] != null) {
      events.add({
        'date': profile['created_at'].toString(),
        'amount': 1000,
        'action': 'welcome_bonus',
        'label': 'Sveikas atvykęs!',
      });
    }

    final createdLobbies = await _client
        .from('blitz_lobbies')
        .select('id, name, created_at')
        .eq('host_id', userId)
        .order('created_at');

    for (final l in (createdLobbies as List)) {
      final map = Map<String, dynamic>.from(l as Map);
      events.add({
        'date': map['created_at']?.toString() ?? '',
        'amount': 15,
        'action': 'blitz_lobby_created',
        'label': 'Sukurta lobby: ${map['name'] ?? 'Blitz'}',
      });
    }

    final joinedLobbies = await _client
        .from('blitz_participants')
        .select('lobby:lobby_id(id, name, host_id, created_at)')
        .eq('user_id', userId);

    for (final p in (joinedLobbies as List)) {
      final map = Map<String, dynamic>.from(p as Map);
      final lobby = map['lobby'] is Map
          ? Map<String, dynamic>.from(map['lobby'] as Map)
          : null;
      if (lobby != null && lobby['host_id']?.toString() != userId) {
        events.add({
          'date': lobby['created_at']?.toString() ?? '',
          'amount': 10,
          'action': 'blitz_lobby_joined',
          'label': 'Prisijungei prie: ${lobby['name'] ?? 'Blitz'}',
        });
      }
    }

    final tournamentRegs = await _client
        .from('tournament_participants')
        .select('created_at, tournament:tournament_id(name)')
        .eq('user_id', userId);

    for (final r in (tournamentRegs as List)) {
      final map = Map<String, dynamic>.from(r as Map);
      final t = map['tournament'] is Map
          ? Map<String, dynamic>.from(map['tournament'] as Map)
          : null;
      events.add({
        'date': map['created_at']?.toString() ?? '',
        'amount': 25,
        'action': 'tournament_registered',
        'label': 'Užregistruotas: ${t?['name'] ?? 'Turnyras'}',
      });
    }

    final matches = await getAllUserMatches(userId);
    for (final m in matches) {
      if (m.isBye || m.mode == 'external') continue;
      events.add({
        'date': m.completedAt.toIso8601String(),
        'amount': m.iWon ? 25 : 10,
        'action': m.iWon ? '${m.mode}_match_won' : '${m.mode}_match_lost',
        'label': m.iWon
            ? 'Laimėjai ${_modeLabel(m.mode)}: ${m.opponentName}'
            : 'Pralaimėjai ${_modeLabel(m.mode)}: ${m.opponentName}',
      });
    }

    events.removeWhere((e) => (e['date'] as String?)?.isEmpty != false);
    events.sort(
      (a, b) => (a['date'] as String).compareTo(b['date'] as String),
    );

    var cumulative = 0;
    for (final e in events) {
      cumulative += (e['amount'] as int?) ?? 0;
      e['cumulative'] = cumulative;
    }

    return events;
  }

  static String _modeLabel(String mode) {
    switch (mode) {
      case 'blitz':
        return 'Blitz';
      case 'tournament':
        return 'turnyre';
      case 'training':
        return 'treniruotę';
      case 'external':
        return 'išorinį';
      default:
        return 'mačą';
    }
  }

  /// BP istorija — Blitz mačai (50 laim / 10 pral).
  static Future<List<Map<String, dynamic>>> getBpHistory(String userId) async {
    final events = <Map<String, dynamic>>[];
    final matches = await getAllUserMatches(userId);

    for (final m in matches.where((m) => m.mode == 'blitz')) {
      if (m.isBye) continue;
      events.add({
        'date': m.completedAt.toIso8601String(),
        'amount': m.iWon ? 50 : 10,
        'action': m.iWon ? 'blitz_won' : 'blitz_lost',
        'label': m.iWon
            ? 'Laimėjai vs ${m.opponentName}'
            : 'Pralaimėjai vs ${m.opponentName}',
      });
    }

    events.sort(
      (a, b) => (a['date'] as String).compareTo(b['date'] as String),
    );

    var cumulative = 0;
    for (final e in events) {
      cumulative += (e['amount'] as int?) ?? 0;
      e['cumulative'] = cumulative;
    }

    return events;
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
    final nick = profile['nickname']?.toString();
    if (nick != null && nick.isNotEmpty) return nick;
    final name = profile['name']?.toString();
    if (name != null && name.isNotEmpty) return name;
    return 'Nežinomas';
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
