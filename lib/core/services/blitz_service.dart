import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Blitz lobby CRUD — kūrėjas moka už talpą, dalyviams nemokama.
class BlitzService {
  BlitzService._();

  static final _client = Supabase.instance.client;
  static const maxLobbyDuration = Duration(days: 3);

  /// Aktyvūs lobby (start ≤ dabar < end).
  static Future<List<Map<String, dynamic>>> loadActiveLobbies({
    String? sport,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    var query = _client
        .from('blitz_lobbies')
        .select(
          '*, host_profile:profiles!host_id(nickname, name, surname, photo_url), '
          'blitz_participants(count)',
        )
        .lte('start_date', now)
        .gt('end_date', now)
        .inFilter('status', ['open', 'in_progress'])
        .eq('visibility', 'open');

    if (sport != null && sport.isNotEmpty && sport != 'VISI') {
      query = query.eq('sport', sport);
    }

    final data = await query.order('created_at', ascending: false);
    return (data as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  /// Planuojami lobby (start > dabar).
  static Future<List<Map<String, dynamic>>> loadUpcomingLobbies({
    String? sport,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    var query = _client
        .from('blitz_lobbies')
        .select(
          '*, host_profile:profiles!host_id(nickname, name, surname, photo_url), '
          'blitz_participants(count)',
        )
        .gt('start_date', now)
        .inFilter('status', ['open', 'in_progress'])
        .eq('visibility', 'open');

    if (sport != null && sport.isNotEmpty && sport != 'VISI') {
      query = query.eq('sport', sport);
    }

    final data = await query.order('start_date', ascending: true);
    return (data as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  /// Mano lobby (host arba dalyvis) — visi visibility tipai.
  static Future<List<Map<String, dynamic>>> loadMyLobbies() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return [];

    const lobbySelect =
        '*, host_profile:profiles!host_id(nickname, name, surname, photo_url), '
        'blitz_participants(count)';

    final hosted = await _client
        .from('blitz_lobbies')
        .select(lobbySelect)
        .eq('host_id', userId)
        .gt('end_date', DateTime.now().toUtc().toIso8601String())
        .inFilter('status', ['open', 'in_progress', 'pending_payment']);

    final participatedData = await _client
        .from('blitz_participants')
        .select('blitz_lobbies!inner($lobbySelect)')
        .eq('user_id', userId);

    final allLobbies = <String, Map<String, dynamic>>{};

    for (final row in hosted as List) {
      final lobby = Map<String, dynamic>.from(row as Map);
      allLobbies[lobby['id'].toString()] = lobby;
    }

    for (final entry in participatedData as List) {
      final raw = entry['blitz_lobbies'];
      if (raw is Map) {
        final lobby = Map<String, dynamic>.from(raw);
        allLobbies[lobby['id'].toString()] = lobby;
      }
    }

    final now = DateTime.now().toUtc();
    final result = allLobbies.values.where((l) {
      final exp = l['end_date']?.toString() ?? l['expires_at']?.toString();
      if (exp == null) return false;
      final expDate = DateTime.tryParse(exp);
      if (expDate == null || expDate.isBefore(now)) return false;
      return l['status']?.toString() != 'finished';
    }).toList();

    result.sort(
      (a, b) => (b['created_at']?.toString() ?? '')
          .compareTo(a['created_at']?.toString() ?? ''),
    );

    return result;
  }

  /// Sukuria lobby — iš karto, be draft/approval.
  static Future<Map<String, dynamic>> createLobby({
    required String sport,
    required String format,
    required int maxParticipants,
    required int slotsCount,
    required int matchesToWin,
    required Duration validFor,
    String? name,
    String? teamSize,
    String visibility = 'open',
    String matchFormat = 'round_robin',
    String? city,
    String? venue,
    String? locationNotes,
    DateTime? startDate,
    bool hostParticipates = true,
    int? groupCount,
    int? groupAdvanceCount,
  }) async {
    final hostId = _client.auth.currentUser?.id;
    if (hostId == null) {
      throw Exception('Neprisijungta');
    }

    final profile = await _client
        .from('profiles')
        .select('is_super_admin, blitz_points')
        .eq('id', hostId)
        .maybeSingle();
    final isSuperAdmin = profile?['is_super_admin'] == true;

    // Kaina PAGAL VIETAS (bracket slots), ne pagal galvas
    final tier = await _fetchPricingTier(slotsCount);
    final priceEur = (tier?['price_eur'] as num?)?.toDouble() ?? 0;
    final tierId = tier?['id']?.toString();

    // Kodas TIK uždariems lobby
    final joinCode =
        visibility == 'closed' ? _generateJoinCode() : null;
    final duration =
        validFor > maxLobbyDuration ? maxLobbyDuration : validFor;
    final effectiveStart = (startDate ?? DateTime.now()).toUtc();
    final endDate = effectiveStart.add(duration);

    // Super admin — praleidžia mokėjimą ir iškart open
    final paymentStatus =
        isSuperAdmin ? 'free' : (priceEur > 0 ? 'unpaid' : 'free');
    final lobbyStatus =
        isSuperAdmin ? 'open' : (priceEur > 0 ? 'pending_payment' : 'open');

    final data = <String, dynamic>{
      'host_id': hostId,
      'sport': sport,
      'format': format,
      // max_teams = realus žmonių limito (slots × teamSize)
      'max_teams': maxParticipants,
      'matches_to_win': matchesToWin,
      'match_format': matchFormat,
      if (joinCode != null) 'join_code': joinCode,
      'start_date': effectiveStart.toIso8601String(),
      'end_date': endDate.toIso8601String(),
      'expires_at': endDate.toIso8601String(),
      'status': lobbyStatus,
      if (tierId != null) 'pricing_tier_id': tierId,
      'price_paid_eur': isSuperAdmin ? 0 : priceEur,
      'payment_status': paymentStatus,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (teamSize != null && teamSize.trim().isNotEmpty)
        'team_size': teamSize.trim(),
      'visibility': visibility,
      if (city != null && city.trim().isNotEmpty) 'city': city.trim(),
      if (venue != null && venue.trim().isNotEmpty) 'venue': venue.trim(),
      if (locationNotes != null && locationNotes.trim().isNotEmpty)
        'location_notes': locationNotes.trim(),
      if (matchFormat == 'groups_playoff') ...{
        'group_count': groupCount ?? 2,
        'group_advance_count': groupAdvanceCount ?? 2,
      },
    };

    if (!isSuperAdmin && priceEur > 0) {
      data['payment_code'] = _generatePaymentCode(hostId);
    }

    final result = await _client
        .from('blitz_lobbies')
        .insert(data)
        .select()
        .single();

    final lobby = Map<String, dynamic>.from(result as Map);

    if (!isSuperAdmin) {
      await _client.rpc('increment_blitz_daily_count', params: {
        'p_user_id': hostId,
      });
    }

    // Host į dalyvius — tik jei dalyvauja
    if (hostParticipates) {
      final bpSnapshot = (profile?['blitz_points'] as num?)?.toInt() ?? 0;
      await _client.from('blitz_participants').insert({
        'lobby_id': lobby['id'],
        'user_id': hostId,
        'bp_snapshot': bpSnapshot,
      });
    }

    // XP skiria UI per PointsAwardService.awardXpAction
    return lobby;
  }

  /// Patikrinti ar gali kurti lobby šiandien (anti-farming).
  static Future<Map<String, dynamic>> checkDailyLimit() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      return {'can_create': false, 'reason': 'not_authenticated'};
    }

    final result = await _client.rpc('can_create_blitz_lobby', params: {
      'p_user_id': userId,
    });

    if (result is Map) {
      return Map<String, dynamic>.from(result);
    }
    return {'can_create': false, 'reason': 'unknown'};
  }

  /// Pažymėti dienos premium (po mokėjimo / simuliacijos).
  static Future<void> markDailyPremium({double amount = 10}) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;

    await _client.rpc('mark_blitz_daily_premium', params: {
      'p_user_id': userId,
      'p_amount': amount,
    });
  }

  /// Prisijungia prie lobby pagal join kodą.
  static Future<Map<String, dynamic>> joinLobby(String joinCode) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Neprisijungta');
    }

    final normalized = joinCode.trim().toUpperCase();
    final lobbyRow = await _client
        .from('blitz_lobbies')
        .select()
        .eq('join_code', normalized)
        .eq('visibility', 'closed') // kodas veikia TIK uždariems
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .maybeSingle();

    if (lobbyRow == null) {
      throw Exception('Lobby nerasta arba pasibaigė');
    }

    final lobby = Map<String, dynamic>.from(lobbyRow as Map);

    if (lobby['status'] == 'pending_payment') {
      throw Exception('Lobby dar neapmokėtas');
    }

    final lobbyId = lobby['id'].toString();

    final existing = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', lobbyId)
        .eq('user_id', userId)
        .maybeSingle();

    if (existing != null) {
      return {...lobby, 'newly_joined': false};
    }

    final participants = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', lobbyId);

    final currentCount = (participants as List).length;
    final maxAllowed = lobby['max_teams'] as int? ?? 999;

    if (currentCount >= maxAllowed) {
      throw Exception('Lobby pilnas');
    }

    final profile = await _client
        .from('profiles')
        .select('blitz_points')
        .eq('id', userId)
        .maybeSingle();

    final bpSnapshot = (profile?['blitz_points'] as num?)?.toInt() ?? 0;

    await _client.from('blitz_participants').insert({
      'lobby_id': lobbyId,
      'user_id': userId,
      'bp_snapshot': bpSnapshot,
    });

    // XP skiria UI per PointsAwardService (tik kai newly_joined)
    return {...lobby, 'newly_joined': true};
  }

  /// Prisijungti prie ATVIRO lobby pagal ID (be kodo).
  static Future<Map<String, dynamic>> joinOpenLobby(String lobbyId) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Neprisijungta');
    }

    final lobbyRow = await _client
        .from('blitz_lobbies')
        .select()
        .eq('id', lobbyId)
        .eq('visibility', 'open')
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .maybeSingle();

    if (lobbyRow == null) {
      throw Exception('Lobby nerasta arba pasibaigė');
    }

    final lobby = Map<String, dynamic>.from(lobbyRow as Map);

    if (lobby['status'] == 'pending_payment') {
      throw Exception('Lobby dar neapmokėtas');
    }

    final id = lobby['id'].toString();

    // Host atidaro savo lobby be auto-join (gali būti tik organizatorius)
    if (lobby['host_id']?.toString() == userId) {
      return {...lobby, 'newly_joined': false};
    }

    final existing = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', id)
        .eq('user_id', userId)
        .maybeSingle();

    if (existing != null) {
      return {...lobby, 'newly_joined': false};
    }

    final participants = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', id);

    final currentCount = (participants as List).length;
    final maxAllowed = lobby['max_teams'] as int? ?? 999;

    if (currentCount >= maxAllowed) {
      throw Exception('Lobby pilnas');
    }

    final profile = await _client
        .from('profiles')
        .select('blitz_points')
        .eq('id', userId)
        .maybeSingle();

    final bpSnapshot = (profile?['blitz_points'] as num?)?.toInt() ?? 0;

    await _client.from('blitz_participants').insert({
      'lobby_id': id,
      'user_id': userId,
      'bp_snapshot': bpSnapshot,
    });

    return {...lobby, 'newly_joined': true};
  }

  /// Krauti lobby pilną info (dalyviai + matches).
  static Future<Map<String, dynamic>> loadLobbyDetail(String lobbyId) async {
    final lobby = await _client
        .from('blitz_lobbies')
        .select('*, host:host_id(id, nickname, name, surname, photo_url, blitz_points)')
        .eq('id', lobbyId)
        .maybeSingle();

    if (lobby == null) throw Exception('Lobby nerasta');

    final lobbyMap = Map<String, dynamic>.from(lobby as Map);
    // NEKVIEČIAME _ensureHostParticipant — host gali būti tik organizatorius
    // (hostParticipates=false). Anksčiau čia auto-insert'as perrašydavo tą pasirinkimą.

    final participants = await _client
        .from('blitz_participants')
        .select(
          '*, user:user_id(id, nickname, name, surname, photo_url, blitz_points, is_test_bot)',
        )
        .eq('lobby_id', lobbyId)
        .order('created_at');

    final teams = await _client
        .from('blitz_teams')
        .select()
        .eq('lobby_id', lobbyId)
        .order('team_number');

    final matches = await _client
        .from('matches')
        .select(
          '*, player1:player1_id(nickname, name, surname, photo_url), '
          'player2:player2_id(nickname, name, surname, photo_url)',
        )
        .filter('match_details->>lobby_id', 'eq', lobbyId)
        .order('created_at');

    return {
      ...lobbyMap,
      'participants': (participants as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList(),
      'teams': (teams as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList(),
      'matches': (matches as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList(),
    };
  }

  /// Pradėti mačą tarp 2 dalyvių.
  static Future<Map<String, dynamic>> createBlitzMatch({
    required String lobbyId,
    required String player1Id,
    required String player2Id,
  }) async {
    final match = await _client
        .from('matches')
        .insert({
          'player1_id': player1Id,
          'player2_id': player2Id,
          'status': 'scheduled',
          'tournament_id': null,
          'match_date': DateTime.now().toUtc().toIso8601String(),
          'match_details': {
            'match_type': 'blitz',
            'lobby_id': lobbyId,
          },
        })
        .select()
        .single();

    await _client.from('blitz_lobbies').update({
      'status': 'in_progress',
    }).eq('id', lobbyId);

    return Map<String, dynamic>.from(match as Map);
  }

  /// Įvesti rezultatą ir skirti BP (+ XP).
  ///
  /// [winnerId] — 1v1: user_id; komandiniuose: team_id.
  /// [scoreP1]/[scoreP2] — laimėtų setų skaičius (kaip turnyruose).
  /// [scoreStr] — detalus rezultatas, pvz. "6-3, 4-6, 6-3".
  static Future<void> submitBlitzMatchResult({
    required String matchId,
    required String winnerId,
    required String scoreP1,
    required String scoreP2,
    String? scoreStr,
    List<Map<String, int>>? sets,
  }) async {
    final match = await _client
        .from('matches')
        .select('match_details, player1_id, player2_id')
        .eq('id', matchId)
        .single();

    // Švari JSON kopija — neprarandame esamų laukų (lobby_id, teams, …)
    final details = _jsonMap(match['match_details']);
    if (scoreStr != null && scoreStr.trim().isNotEmpty) {
      details['score_str'] = scoreStr.trim();
    }
    if (sets != null && sets.isNotEmpty) {
      details['sets'] = sets
          .map((s) => {'p1': s['p1'], 'p2': s['p2']})
          .toList();
    }

    final isTeamMatch = details['team1_id'] != null;
    final scoreP1Val = int.tryParse(scoreP1) ?? 0;
    final scoreP2Val = int.tryParse(scoreP2) ?? 0;

    if (isTeamMatch) {
      final winnerTeamId = winnerId;
      final team1Id = details['team1_id']?.toString();
      final team1Players = _asStringList(details['team1_players']);
      final team2Players = _asStringList(details['team2_players']);

      final winnerPlayers =
          winnerTeamId == team1Id ? team1Players : team2Players;
      final loserPlayers =
          winnerTeamId == team1Id ? team2Players : team1Players;

      details['winner_team_id'] = winnerTeamId;

      await _client.from('matches').update({
        'status': 'completed',
        'winner_id': null,
        'score_p1': scoreP1Val,
        'score_p2': scoreP2Val,
        'completed_at': DateTime.now().toUtc().toIso8601String(),
        'match_details': details,
      }).eq('id', matchId);

      for (final userId in winnerPlayers) {
        await _client.rpc('increment_blitz_points', params: {
          'user_id_arg': userId,
          'amount': 50,
        });
        await _client.rpc('award_xp_by_action', params: {
          'p_user_id': userId,
          'p_action_code': 'blitz_match_won',
        });
      }

      for (final userId in loserPlayers) {
        await _client.rpc('increment_blitz_points', params: {
          'user_id_arg': userId,
          'amount': 10,
        });
        await _client.rpc('award_xp_by_action', params: {
          'p_user_id': userId,
          'p_action_code': 'blitz_match_lost',
        });
      }
      return;
    }

    // 1v1 — winner_id = user → trigger skiria XP (blitz_match_won/lost)
    await _client.from('matches').update({
      'status': 'completed',
      'winner_id': winnerId,
      'score_p1': scoreP1Val,
      'score_p2': scoreP2Val,
      'completed_at': DateTime.now().toUtc().toIso8601String(),
      'match_details': details,
    }).eq('id', matchId);

    await _client.rpc('increment_blitz_points', params: {
      'user_id_arg': winnerId,
      'amount': 50,
    });

    final loserId = match['player1_id']?.toString() == winnerId
        ? match['player2_id']?.toString()
        : match['player1_id']?.toString();

    if (loserId != null) {
      await _client.rpc('increment_blitz_points', params: {
        'user_id_arg': loserId,
        'amount': 10,
      });
    }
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

  /// Sukurti naują komandą.
  static Future<Map<String, dynamic>> createTeam({
    required String lobbyId,
    required String name,
  }) async {
    final existing = await _client
        .from('blitz_teams')
        .select('team_number')
        .eq('lobby_id', lobbyId);

    final rows = (existing as List).cast<Map>();
    final maxNum = rows.isEmpty
        ? 0
        : rows
            .map((t) => (t['team_number'] as num?)?.toInt() ?? 0)
            .reduce((a, b) => a > b ? a : b);

    final result = await _client
        .from('blitz_teams')
        .insert({
          'lobby_id': lobbyId,
          'team_number': maxNum + 1,
          'name': name.trim(),
        })
        .select()
        .single();

    return Map<String, dynamic>.from(result as Map);
  }

  /// Priskirti dalyvį komandai (arba pašalinti jei teamId == null).
  static Future<void> assignParticipantToTeam({
    required String participantId,
    String? teamId,
  }) async {
    await _client.from('blitz_participants').update({
      'team_id': teamId,
    }).eq('id', participantId);
  }

  /// Pašalinti komandą (dalyvių team_id → NULL per FK).
  static Future<void> deleteTeam(String teamId) async {
    await _client.from('blitz_teams').delete().eq('id', teamId);
  }

  /// Pervadinti komandą.
  static Future<void> renameTeam({
    required String teamId,
    required String newName,
  }) async {
    await _client.from('blitz_teams').update({
      'name': newName.trim(),
    }).eq('id', teamId);
  }

  /// Auto-paskirstyti dalyvius į komandas (snake draft pagal kompozitinį score).
  ///
  /// score = sport_level * 1000 + bp_snapshot — lygis dominuoja, BP tie-breaker.
  static Future<void> autoDistributeTeams(String lobbyId) async {
    final lobby = await _client
        .from('blitz_lobbies')
        .select('format, sport')
        .eq('id', lobbyId)
        .single();

    final lobbyMap = Map<String, dynamic>.from(lobby as Map);
    final format = lobbyMap['format']?.toString() ?? '2v2';
    final sport = lobbyMap['sport']?.toString() ?? '';
    final teamSize = _teamSizeFromFormat(format);

    final participantsRaw = await _client
        .from('blitz_participants')
        .select('''
          id,
          user_id,
          bp_snapshot,
          user:user_id(
            id,
            user_sports(level, sport)
          )
        ''')
        .eq('lobby_id', lobbyId);

    final list = (participantsRaw as List).map((row) {
      final p = Map<String, dynamic>.from(row as Map);
      final user = Map<String, dynamic>.from(
        (p['user'] as Map?) ?? const {},
      );
      final sports = (user['user_sports'] as List?) ?? [];

      var sportLevel = 1;
      for (final s in sports) {
        final sportRow = Map<String, dynamic>.from(s as Map);
        if ((sportRow['sport']?.toString() ?? '') == sport) {
          sportLevel = (sportRow['level'] as num?)?.toInt() ?? 1;
          break;
        }
      }

      final bp = (p['bp_snapshot'] as num?)?.toInt() ?? 0;
      final score = sportLevel * 1000 + bp;

      return {
        'id': p['id'],
        'user_id': p['user_id'],
        'sport_level': sportLevel,
        'bp_snapshot': bp,
        'score': score,
      };
    }).toList();

    if (list.isEmpty) return;

    list.sort((a, b) => (b['score'] as int).compareTo(a['score'] as int));

    final teamCount = (list.length / teamSize).ceil();
    if (teamCount <= 0) return;

    await _client.from('blitz_teams').delete().eq('lobby_id', lobbyId);

    final teams = <Map<String, dynamic>>[];
    for (var i = 0; i < teamCount; i++) {
      final team = await _client
          .from('blitz_teams')
          .insert({
            'lobby_id': lobbyId,
            'team_number': i + 1,
            'name': 'Komanda ${i + 1}',
          })
          .select()
          .single();
      teams.add(Map<String, dynamic>.from(team as Map));
    }

    for (var i = 0; i < list.length; i++) {
      final round = i ~/ teamCount;
      final indexInRound = i % teamCount;
      final teamIdx =
          round.isEven ? indexInRound : teamCount - 1 - indexInRound;

      await _client.from('blitz_participants').update({
        'team_id': teams[teamIdx]['id'],
      }).eq('id', list[i]['id']);
    }

    for (final p in list) {
      debugPrint(
        'Auto-distribute: ${p['user_id']} - level=${p['sport_level']}, '
        'BP=${p['bp_snapshot']}, score=${p['score']}',
      );
    }
  }

  /// Sugeneruoti mačus pagal lobby formatą.
  static Future<List<Map<String, dynamic>>> generateMatches(
    String lobbyId,
  ) async {
    final existing = await _client
        .from('matches')
        .select('id')
        .filter('match_details->>lobby_id', 'eq', lobbyId)
        .limit(1);

    if ((existing as List).isNotEmpty) {
      throw Exception(
        'Mačai jau sugeneruoti. Pakartotinis generavimas dubliuotų bracketą.',
      );
    }

    final lobby = await _client
        .from('blitz_lobbies')
        .select('match_format, format, group_advance_count')
        .eq('id', lobbyId)
        .single();

    final lobbyMap = Map<String, dynamic>.from(lobby as Map);
    final matchFormat = lobbyMap['match_format']?.toString() ?? 'round_robin';
    final lobbyFormat = lobbyMap['format']?.toString() ?? '1v1';
    final groupAdvance =
        (lobbyMap['group_advance_count'] as num?)?.toInt() ?? 2;
    final formatLower = lobbyFormat.toLowerCase().trim();

    if (matchFormat == 'groups_playoff') {
      return _generateGroupStageMatches(
        lobbyId,
        lobbyFormat,
        groupAdvance,
      );
    }

    if (formatLower == '1v1' ||
        formatLower == '1x1' ||
        formatLower == 'singles') {
      return _generate1v1Matches(lobbyId, matchFormat);
    }

    return _generateTeamMatches(lobbyId, matchFormat);
  }

  /// Grupių etapas (round-robin viduje grupių). Playoff generuojamas vėliau.
  static Future<List<Map<String, dynamic>>> _generateGroupStageMatches(
    String lobbyId,
    String lobbyFormat,
    int advanceCount,
  ) async {
    final formatLower = lobbyFormat.toLowerCase().trim();
    final isTeam = !(formatLower == '1v1' ||
        formatLower == '1x1' ||
        formatLower == 'singles');

    final entities = <String>[];
    final teamPlayersMap = <String, List<String>>{};
    final teamNamesMap = <String, String>{};

    if (isTeam) {
      final teams = await _client
          .from('blitz_teams')
          .select('id, name, team_number')
          .eq('lobby_id', lobbyId)
          .order('team_number');

      for (final raw in (teams as List)) {
        final t = Map<String, dynamic>.from(raw as Map);
        final teamId = t['id']?.toString();
        if (teamId == null) continue;
        final players = await _client
            .from('blitz_participants')
            .select('user_id')
            .eq('team_id', teamId);
        final playerIds = (players as List)
            .map((p) => (p as Map)['user_id']?.toString())
            .whereType<String>()
            .toList();
        if (playerIds.isEmpty) continue;
        teamPlayersMap[teamId] = playerIds;
        teamNamesMap[teamId] = t['name']?.toString() ?? 'Komanda';
        entities.add(teamId);
      }
    } else {
      final participants = await _client
          .from('blitz_participants')
          .select('user_id')
          .eq('lobby_id', lobbyId);
      final seen = <String>{};
      for (final raw in (participants as List)) {
        final id = (raw as Map)['user_id']?.toString();
        if (id == null || id.isEmpty) continue;
        if (seen.add(id)) entities.add(id);
      }
    }

    if (entities.length < 4) {
      throw Exception(
        'Groups+Playoff reikia bent 4 ${isTeam ? "komandų" : "dalyvių"}',
      );
    }

    final lobbyMeta = await _client
        .from('blitz_lobbies')
        .select('group_count')
        .eq('id', lobbyId)
        .single();
    var groupCount = (lobbyMeta['group_count'] as num?)?.toInt() ?? 2;
    if (groupCount < 2) groupCount = 2;
    // Bent 2 entity per grupę
    while (groupCount > 1 && (entities.length ~/ groupCount) < 2) {
      groupCount--;
    }

    entities.shuffle(Random());

    final n = entities.length;
    final baseSize = n ~/ groupCount;
    final remainder = n % groupCount;
    final groups = <List<String>>[];
    var idx = 0;
    for (var g = 0; g < groupCount; g++) {
      final gSize = g < remainder ? baseSize + 1 : baseSize;
      groups.add(entities.sublist(idx, idx + gSize));
      idx += gSize;
    }

    final matches = <Map<String, dynamic>>[];
    final now = DateTime.now().toUtc().toIso8601String();

    for (var g = 0; g < groups.length; g++) {
      final group = groups[g];
      var matchNum = 1;
      for (var i = 0; i < group.length; i++) {
        for (var j = i + 1; j < group.length; j++) {
          final details = <String, dynamic>{
            'match_type': 'blitz',
            'lobby_id': lobbyId,
            'is_group_stage': true,
            'group_num': g + 1,
            'group_advance_count': advanceCount,
          };

          String? p1Id;
          String? p2Id;

          if (isTeam) {
            p1Id = teamPlayersMap[group[i]]?.first;
            p2Id = teamPlayersMap[group[j]]?.first;
            details['team1_id'] = group[i];
            details['team2_id'] = group[j];
            details['team1_name'] = teamNamesMap[group[i]];
            details['team2_name'] = teamNamesMap[group[j]];
            details['team1_players'] = teamPlayersMap[group[i]];
            details['team2_players'] = teamPlayersMap[group[j]];
          } else {
            p1Id = group[i];
            p2Id = group[j];
          }

          if (p1Id == null || p2Id == null) continue;

          final m = await _client
              .from('matches')
              .insert({
                'player1_id': p1Id,
                'player2_id': p2Id,
                'status': 'scheduled',
                'tournament_id': null,
                'round': 0,
                'match_num': matchNum++,
                'bracket_type': 'group_${g + 1}',
                'match_date': now,
                'match_details': details,
              })
              .select()
              .single();
          matches.add(Map<String, dynamic>.from(m as Map));
        }
      }
    }

    await _client.from('blitz_lobbies').update({
      'status': 'in_progress',
      'group_count': groupCount,
      'group_advance_count': advanceCount,
    }).eq('id', lobbyId);

    debugPrint(
      'Blitz groups: lobby=$lobbyId groups=$groupCount '
      'sizes=${groups.map((g) => g.length).toList()} '
      'entities=$n matches=${matches.length}',
    );

    return matches;
  }

  /// Playoff bracket iš grupių standings (top N iš kiekvienos).
  static Future<List<Map<String, dynamic>>> _generatePlayoffFromGroups(
    String lobbyId,
    int advanceCount,
  ) async {
    final groupMatchesRaw = await _client
        .from('matches')
        .select(
          'id, winner_id, player1_id, player2_id, status, match_details',
        )
        .filter('match_details->>lobby_id', 'eq', lobbyId)
        .eq('round', 0);

    final groupMatches = (groupMatchesRaw as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();

    if (groupMatches.isEmpty) {
      throw Exception('Nėra grupių etapo mačų');
    }

    final groups = <int, List<Map<String, dynamic>>>{};
    for (final m in groupMatches) {
      final details = _jsonMap(m['match_details']);
      final gNum = (details['group_num'] as num?)?.toInt() ?? 1;
      groups.putIfAbsent(gNum, () => []).add(m);
    }

    // groupNum -> {entityId -> wins}
    final standings = <int, Map<String, int>>{};

    for (final entry in groups.entries) {
      final gNum = entry.key;
      standings[gNum] = {};

      for (final m in entry.value) {
        final details = _jsonMap(m['match_details']);
        final t1 = details['team1_id']?.toString();
        final t2 = details['team2_id']?.toString();
        final p1 = m['player1_id']?.toString();
        final p2 = m['player2_id']?.toString();

        if (t1 != null) {
          standings[gNum]!.putIfAbsent(t1, () => 0);
          if (t2 != null) standings[gNum]!.putIfAbsent(t2, () => 0);
          final winnerTeam = details['winner_team_id']?.toString();
          if (winnerTeam != null) {
            standings[gNum]![winnerTeam] =
                (standings[gNum]![winnerTeam] ?? 0) + 1;
          }
        } else {
          if (p1 != null) standings[gNum]!.putIfAbsent(p1, () => 0);
          if (p2 != null) standings[gNum]!.putIfAbsent(p2, () => 0);
          final winnerId = m['winner_id']?.toString();
          if (winnerId != null) {
            standings[gNum]![winnerId] =
                (standings[gNum]![winnerId] ?? 0) + 1;
          }
        }
      }
    }

    final playoffEntities = <String>[];
    final sortedGroups = standings.keys.toList()..sort();
    for (final gNum in sortedGroups) {
      final ranked = standings[gNum]!.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (var i = 0; i < advanceCount && i < ranked.length; i++) {
        playoffEntities.add(ranked[i].key);
      }
    }

    if (playoffEntities.length < 2) {
      throw Exception('Nepavyko sudaryti playoff (per mažai kandidatų)');
    }

    final teamsData = await _client
        .from('blitz_teams')
        .select('id, name')
        .eq('lobby_id', lobbyId);

    final teamPlayersMap = <String, List<String>>{};
    final teamNamesMap = <String, String>{};
    for (final raw in (teamsData as List)) {
      final t = Map<String, dynamic>.from(raw as Map);
      final tid = t['id']?.toString();
      if (tid == null) continue;
      final players = await _client
          .from('blitz_participants')
          .select('user_id')
          .eq('team_id', tid);
      teamPlayersMap[tid] = (players as List)
          .map((p) => (p as Map)['user_id']?.toString())
          .whereType<String>()
          .toList();
      teamNamesMap[tid] = t['name']?.toString() ?? 'Komanda';
    }

    final isTeam = playoffEntities.any(teamPlayersMap.containsKey);
    final bracket = _buildBracket(playoffEntities);
    final matches = <Map<String, dynamic>>[];
    final now = DateTime.now().toUtc().toIso8601String();
    var matchNum = 1;

    for (final b in bracket) {
      final isBye = b['is_bye'] == 'true';
      final p1 = b['player1'];
      final p2 = b['player2'];

      final details = <String, dynamic>{
        'match_type': 'blitz',
        'lobby_id': lobbyId,
        'is_playoff': true,
      };

      String? p1Id;
      String? p2Id;

      if (isTeam && p1 != null && teamPlayersMap.containsKey(p1)) {
        final t1Players = teamPlayersMap[p1] ?? [];
        final t2Players =
            p2 != null ? (teamPlayersMap[p2] ?? []) : <String>[];
        if (t1Players.isEmpty) continue;
        p1Id = t1Players.first;
        p2Id = isBye ? null : (t2Players.isNotEmpty ? t2Players.first : null);
        details['team1_id'] = p1;
        details['team2_id'] = p2;
        details['team1_name'] = teamNamesMap[p1];
        details['team2_name'] = p2 != null ? teamNamesMap[p2] : null;
        details['team1_players'] = t1Players;
        details['team2_players'] = isBye ? null : t2Players;
        if (isBye) details['winner_team_id'] = p1;
      } else {
        p1Id = p1;
        p2Id = p2;
      }

      if (isBye) {
        details['is_bye'] = true;
        details['score_str'] = 'BYE';
      }

      final m = await _client
          .from('matches')
          .insert({
            'player1_id': p1Id,
            'player2_id': p2Id,
            'status': isBye ? 'completed' : 'scheduled',
            'winner_id': isBye && !isTeam ? p1Id : null,
            'tournament_id': null,
            'round': 1,
            'match_num': matchNum++,
            'bracket_type': 'main',
            'match_date': now,
            if (isBye) 'completed_at': now,
            if (isBye) 'score_p1': 0,
            if (isBye) 'score_p2': 0,
            'match_details': details,
          })
          .select()
          .single();
      matches.add(Map<String, dynamic>.from(m as Map));
    }

    debugPrint(
      'Blitz playoff: lobby=$lobbyId entities=${playoffEntities.length} '
      'matches=${matches.length}',
    );

    return matches;
  }

  static Future<List<Map<String, dynamic>>> _generate1v1Matches(
    String lobbyId,
    String matchFormat,
  ) async {
    final participants = await _client
        .from('blitz_participants')
        .select('user_id')
        .eq('lobby_id', lobbyId);

    // Unikalūs žaidėjai (apsauga nuo dublikatų eilučių)
    final seen = <String>{};
    final players = <String>[];
    for (final raw in (participants as List)) {
      final id = (raw as Map)['user_id']?.toString();
      if (id == null || id.isEmpty) continue;
      if (seen.add(id)) players.add(id);
    }

    debugPrint(
      'Blitz generate1v1: lobby=$lobbyId format=$matchFormat '
      'raw=${(participants).length} unique=${players.length}',
    );

    final matches = <Map<String, dynamic>>[];
    final now = DateTime.now().toUtc().toIso8601String();
    final format = matchFormat.trim();

    if (format == 'round_robin') {
      for (var i = 0; i < players.length; i++) {
        for (var j = i + 1; j < players.length; j++) {
          final m = await _client
              .from('matches')
              .insert({
                'player1_id': players[i],
                'player2_id': players[j],
                'status': 'scheduled',
                'tournament_id': null,
                'match_date': now,
                'match_details': {
                  'match_type': 'blitz',
                  'lobby_id': lobbyId,
                },
              })
              .select()
              .single();
          matches.add(Map<String, dynamic>.from(m as Map));
        }
      }
    } else if (format == 'single_elimination') {
      final bracket = _buildBracket(players);
      debugPrint(
        'Blitz single_elim 1v1: players=${players.length} '
        'slots=${bracket.length} '
        'byes=${bracket.where((b) => b['is_bye'] == 'true').length}',
      );

      var matchNum = 1;
      for (final b in bracket) {
        final isBye = b['is_bye'] == 'true';
        final m = await _client
            .from('matches')
            .insert({
              'player1_id': b['player1'],
              'player2_id': b['player2'],
              'status': isBye ? 'completed' : 'scheduled',
              'winner_id': isBye ? b['player1'] : null,
              'tournament_id': null,
              'round': 1,
              'match_num': matchNum++,
              'bracket_type': 'main',
              'match_date': now,
              if (isBye) 'completed_at': now,
              if (isBye) 'score_p1': 0,
              if (isBye) 'score_p2': 0,
              'match_details': {
                'match_type': 'blitz',
                'lobby_id': lobbyId,
                if (isBye) 'is_bye': true,
                if (isBye) 'score_str': 'BYE',
              },
            })
            .select()
            .single();
        matches.add(Map<String, dynamic>.from(m as Map));
      }
    } else {
      throw Exception('Nežinomas match_format: $matchFormat');
    }

    debugPrint(
      'Blitz generate1v1 done: created=${matches.length} matches',
    );

    await _client.from('blitz_lobbies').update({
      'status': 'in_progress',
    }).eq('id', lobbyId);

    return matches;
  }

  static Future<List<Map<String, dynamic>>> _generateTeamMatches(
    String lobbyId,
    String matchFormat,
  ) async {
    final teams = await _client
        .from('blitz_teams')
        .select('id, name, team_number')
        .eq('lobby_id', lobbyId)
        .order('team_number');

    final teamsList = (teams as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();

    final teamPlayers = <String, List<String>>{};
    for (final team in teamsList) {
      final teamId = team['id'].toString();
      final players = await _client
          .from('blitz_participants')
          .select('user_id')
          .eq('team_id', teamId);

      teamPlayers[teamId] = (players as List)
          .map((p) => (p as Map)['user_id']?.toString())
          .whereType<String>()
          .toList();
    }

    final matches = <Map<String, dynamic>>[];
    final now = DateTime.now().toUtc().toIso8601String();

    if (matchFormat == 'round_robin') {
      for (var i = 0; i < teamsList.length; i++) {
        for (var j = i + 1; j < teamsList.length; j++) {
          final team1 = teamsList[i];
          final team2 = teamsList[j];
          final t1Id = team1['id'].toString();
          final t2Id = team2['id'].toString();
          final t1Players = teamPlayers[t1Id] ?? [];
          final t2Players = teamPlayers[t2Id] ?? [];
          if (t1Players.isEmpty || t2Players.isEmpty) continue;

          final m = await _client
              .from('matches')
              .insert({
                'player1_id': t1Players.first,
                'player2_id': t2Players.first,
                'status': 'scheduled',
                'tournament_id': null,
                'match_date': now,
                'match_details': {
                  'match_type': 'blitz',
                  'lobby_id': lobbyId,
                  'team1_id': t1Id,
                  'team2_id': t2Id,
                  'team1_name': team1['name'],
                  'team2_name': team2['name'],
                  'team1_players': t1Players,
                  'team2_players': t2Players,
                },
              })
              .select()
              .single();
          matches.add(Map<String, dynamic>.from(m as Map));
        }
      }
    } else if (matchFormat.trim() == 'single_elimination') {
      // Tik komandos su bent 1 žaidėju
      final eligible = teamsList.where((t) {
        final id = t['id'].toString();
        return (teamPlayers[id] ?? []).isNotEmpty;
      }).toList();

      final teamIds = eligible.map((t) => t['id'].toString()).toList();
      final bracket = _buildBracket(teamIds);
      final teamById = {
        for (final t in eligible) t['id'].toString(): t,
      };

      debugPrint(
        'Blitz single_elim teams: teams=${teamIds.length} '
        'slots=${bracket.length} '
        'byes=${bracket.where((b) => b['is_bye'] == 'true').length}',
      );

      var matchNum = 1;
      for (final b in bracket) {
        final isBye = b['is_bye'] == 'true';
        final team1Id = b['player1']!;
        final team2Id = b['player2'];
        final team1 = teamById[team1Id]!;
        final team2 = team2Id != null ? teamById[team2Id] : null;
        final t1Players = teamPlayers[team1Id] ?? [];
        final t2Players =
            team2Id != null ? (teamPlayers[team2Id] ?? []) : <String>[];

        final m = await _client
            .from('matches')
            .insert({
              'player1_id': t1Players.first,
              'player2_id': isBye ? null : t2Players.first,
              'status': isBye ? 'completed' : 'scheduled',
              // Team mačuose winner per match_details.winner_team_id
              'winner_id': null,
              'tournament_id': null,
              'round': 1,
              'match_num': matchNum++,
              'bracket_type': 'main',
              'match_date': now,
              if (isBye) 'completed_at': now,
              if (isBye) 'score_p1': 0,
              if (isBye) 'score_p2': 0,
              'match_details': {
                'match_type': 'blitz',
                'lobby_id': lobbyId,
                'team1_id': team1Id,
                'team2_id': team2Id,
                'team1_name': team1['name'],
                'team2_name': team2?['name'],
                'team1_players': t1Players,
                'team2_players': isBye ? null : t2Players,
                if (isBye) 'is_bye': true,
                if (isBye) 'winner_team_id': team1Id,
                if (isBye) 'score_str': 'BYE',
              },
            })
            .select()
            .single();
        matches.add(Map<String, dynamic>.from(m as Map));
      }
    } else {
      throw Exception('Nežinomas match_format: $matchFormat');
    }

    await _client.from('blitz_lobbies').update({
      'status': 'in_progress',
    }).eq('id', lobbyId);

    return matches;
  }

  /// Power-of-2 bracket su BYE: [{player1, player2?, is_bye}].
  static List<Map<String, String?>> _buildBracket(List<String> players) {
    final n = players.length;
    if (n == 0) return [];

    var nextPow2 = 1;
    while (nextPow2 < n) {
      nextPow2 *= 2;
    }
    final byeCount = nextPow2 - n;

    final shuffled = List<String>.from(players)..shuffle(Random());
    final bracket = <Map<String, String?>>[];

    // Pirmi byeCount — BYE (praeina į kitą rundą)
    for (var i = 0; i < byeCount; i++) {
      bracket.add({
        'player1': shuffled[i],
        'player2': null,
        'is_bye': 'true',
      });
    }

    // Likę — poros
    final remaining = shuffled.sublist(byeCount);
    for (var i = 0; i + 1 < remaining.length; i += 2) {
      bracket.add({
        'player1': remaining[i],
        'player2': remaining[i + 1],
        'is_bye': 'false',
      });
    }

    return bracket;
  }

  static int _teamSizeFromFormat(String format) {
    final f = format.toLowerCase().trim();
    final m = RegExp(r'^(\d+)[vx](\d+)$').firstMatch(f);
    if (m != null) {
      return int.tryParse(m.group(1)!) ?? 1;
    }
    return 1;
  }

  /// Pažymi lobby apmokėtu (super admin / webhook).
  static Future<void> markLobbyPaid(String lobbyId) async {
    await _client.from('blitz_lobbies').update({
      'payment_status': 'paid',
      'paid_at': DateTime.now().toUtc().toIso8601String(),
      'paid_by': _client.auth.currentUser?.id,
      'status': 'open',
    }).eq('id', lobbyId);
  }

  /// Aktyvūs kainų tier'ai (admin UI).
  static Future<List<Map<String, dynamic>>> loadPricingTiers() async {
    final data = await _client
        .from('blitz_pricing_tiers')
        .select()
        .eq('is_active', true)
        .order('display_order');

    return (data as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  /// Kaina pagal tier sąrašą (be RPC) — UI preview.
  ///
  /// Kaina pagal bracket VIETAS (slots), ne pagal žmonių skaičių.
  static double calculatePriceBySlots(
    List<Map<String, dynamic>> tiers,
    int slotsCount,
  ) {
    for (final tier in tiers) {
      final min = (tier['min_participants'] as num?)?.toInt() ?? 0;
      final max = (tier['max_participants'] as num?)?.toInt();
      if (slotsCount >= min && (max == null || slotsCount <= max)) {
        return (tier['price_eur'] as num?)?.toDouble() ?? 0;
      }
    }
    return 0;
  }

  /// [participantCount] — max žmonių; konvertuojama į vietas per formatą.
  static double calculatePrice(
    List<Map<String, dynamic>> tiers,
    int participantCount,
    String format,
  ) {
    final teamSize = _teamSizeFromFormat(format);
    final slots = (participantCount / teamSize).ceil();
    return calculatePriceBySlots(tiers, slots);
  }

  /// Profilio Blitz statistika.
  static Future<Map<String, dynamic>> getUserBlitzStats(String userId) async {
    final organized = await _client
        .from('blitz_lobbies')
        .select('id')
        .eq('host_id', userId);

    final played = await _client
        .from('blitz_participants')
        .select('lobby_id')
        .eq('user_id', userId);

    final playedMatches = await _client
        .from('matches')
        .select('id, winner_id, player1_id, player2_id, match_details')
        .or('player1_id.eq.$userId,player2_id.eq.$userId')
        .eq('status', 'completed');

    var wonCount = 0;
    var playedCount = 0;
    for (final raw in (playedMatches as List)) {
      final m = Map<String, dynamic>.from(raw as Map);
      final details = m['match_details'];
      if (details is Map) {
        if (details['match_type']?.toString() != 'blitz') continue;
        if (details['is_bye'] == true) continue;
      } else {
        continue;
      }
      playedCount++;
      if (m['winner_id']?.toString() == userId) {
        wonCount++;
      } else if (details['winner_team_id'] != null) {
        // Team win — jei user yra laimėjusioje komandoje
        final winnerTeam = details['winner_team_id']?.toString();
        final t1 = details['team1_id']?.toString();
        final t1Players = (details['team1_players'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            [];
        final t2Players = (details['team2_players'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            [];
        final winners = winnerTeam == t1 ? t1Players : t2Players;
        if (winners.contains(userId)) wonCount++;
      }
    }

    return {
      'organized': (organized as List).length,
      'lobbies_joined': (played as List).length,
      'matches_played': playedCount,
      'matches_won': wonCount,
      'matches_lost': playedCount - wonCount,
    };
  }

  static Future<Map<String, dynamic>?> _fetchPricingTier(int count) async {
    final result = await _client.rpc(
      'get_blitz_pricing_tier',
      params: {'participant_count': count},
    );

    if (result == null) return null;
    if (result is List) {
      if (result.isEmpty) return null;
      return Map<String, dynamic>.from(result.first as Map);
    }
    if (result is Map) {
      return Map<String, dynamic>.from(result);
    }
    return null;
  }

  /// Sukurti test botus ir prijungti prie lobby (super admin).
  static Future<List<Map<String, dynamic>>> addTestBotsToLobby({
    required String lobbyId,
    required int count,
  }) async {
    final botsResult = await _client.rpc('create_test_bots', params: {
      'p_count': count,
    });

    final bots = (botsResult as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final botIds = bots.map((b) => b['id'].toString()).toList();

    await _client.rpc('join_bots_to_lobby', params: {
      'p_lobby_id': lobbyId,
      'p_bot_ids': botIds,
    });

    return bots;
  }

  /// Išvalyti visus test botus.
  static Future<int> cleanupTestBots() async {
    final result = await _client.rpc('cleanup_test_bots');
    if (result is int) return result;
    if (result is num) return result.toInt();
    return int.tryParse(result?.toString() ?? '') ?? 0;
  }

  /// Automatiškai užpildyti scheduled mačų rezultatus (test mode).
  /// Single elimination / Groups+Playoff: po rundos baigimo generuoja sekančią.
  static Future<int> autoPlayMatches(String lobbyId) async {
    var totalCompleted = 0;
    const maxIterations = 15;

    for (var iteration = 0; iteration < maxIterations; iteration++) {
      final matches = await _client
          .from('matches')
          .select('id, player1_id, player2_id, match_details, status')
          .filter('match_details->>lobby_id', 'eq', lobbyId)
          .eq('status', 'scheduled');

      final scheduled = matches as List;
      final random = Random();

      for (final raw in scheduled) {
        final match = Map<String, dynamic>.from(raw as Map);
        final matchId = match['id']?.toString();
        if (matchId == null) continue;

        final details = _jsonMap(match['match_details']);
        // BYE jau completed — papildoma apsauga
        if (details['is_bye'] == true) continue;
        if (match['player2_id'] == null && details['team2_id'] == null) {
          continue;
        }

        final isTeam = details['team1_id'] != null;

        final sets = <Map<String, int>>[];
        var p1SetsWon = 0;
        var p2SetsWon = 0;

        while (p1SetsWon < 2 && p2SetsWon < 2) {
          final aWins = random.nextBool();
          final loserGames = random.nextInt(5); // 0–4
          final finalA = aWins ? 6 : loserGames;
          final finalB = aWins ? loserGames : 6;
          sets.add({'p1': finalA, 'p2': finalB});
          if (finalA > finalB) {
            p1SetsWon++;
          } else {
            p2SetsWon++;
          }
        }

        final scoreStr =
            sets.map((s) => '${s['p1']}-${s['p2']}').join(', ');

        final String winnerId;
        if (isTeam) {
          winnerId = p1SetsWon > p2SetsWon
              ? details['team1_id'].toString()
              : details['team2_id'].toString();
        } else {
          final p1Id = match['player1_id']?.toString();
          final p2Id = match['player2_id']?.toString();
          if (p1Id == null || p2Id == null) continue;
          winnerId = p1SetsWon > p2SetsWon ? p1Id : p2Id;
        }

        await submitBlitzMatchResult(
          matchId: matchId,
          winnerId: winnerId,
          scoreP1: p1SetsWon.toString(),
          scoreP2: p2SetsWon.toString(),
          scoreStr: scoreStr,
          sets: sets,
        );

        final updated = await _client
            .from('matches')
            .select('match_details')
            .eq('id', matchId)
            .maybeSingle();
        if (updated != null) {
          final md = _jsonMap(updated['match_details']);
          md['auto_played'] = true;
          await _client
              .from('matches')
              .update({'match_details': md})
              .eq('id', matchId);
        }

        totalCompleted++;
      }

      final lobby = await _client
          .from('blitz_lobbies')
          .select('match_format, group_advance_count')
          .eq('id', lobbyId)
          .single();

      final format = lobby['match_format']?.toString() ?? 'round_robin';

      if (format == 'groups_playoff') {
        final groupMatches = await _client
            .from('matches')
            .select('id, status')
            .filter('match_details->>lobby_id', 'eq', lobbyId)
            .eq('round', 0);

        final groupList = groupMatches as List;
        final allGroupDone = groupList.isNotEmpty &&
            groupList.every((m) => (m as Map)['status'] == 'completed');

        final playoffMatches = await _client
            .from('matches')
            .select('id')
            .filter('match_details->>lobby_id', 'eq', lobbyId)
            .gte('round', 1);

        final playoffList = playoffMatches as List;

        if (allGroupDone && playoffList.isEmpty) {
          final advance =
              (lobby['group_advance_count'] as num?)?.toInt() ?? 2;
          await _generatePlayoffFromGroups(lobbyId, advance);
          continue;
        }

        if (playoffList.isNotEmpty) {
          final generated = await _generateNextEliminationRound(lobbyId);
          if (generated == 0) break;
          continue;
        }

        // Grupių etapas dar nebaigtas arba nėra mačų
        break;
      }

      if (format == 'single_elimination') {
        final generated = await _generateNextEliminationRound(lobbyId);
        if (generated == 0) break;
        continue;
      }

      // round_robin — viskas sugeneruota iš karto
      break;
    }

    return totalCompleted;
  }

  /// Generuoja kitos rundos mačus single elimination'e.
  static Future<int> _generateNextEliminationRound(String lobbyId) async {
    final allMatches = await _client
        .from('matches')
        .select(
          'id, round, match_num, winner_id, status, match_details, '
          'player1_id, player2_id',
        )
        .filter('match_details->>lobby_id', 'eq', lobbyId)
        .not('round', 'is', null)
        .order('round')
        .order('match_num');

    final matches = (allMatches as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
    if (matches.isEmpty) return 0;

    final rounds = <int, List<Map<String, dynamic>>>{};
    for (final m in matches) {
      final r = (m['round'] as num?)?.toInt() ?? 0;
      if (r <= 0) continue;
      rounds.putIfAbsent(r, () => []).add(m);
    }
    if (rounds.isEmpty) return 0;

    var lastCompletedRound = 0;
    final sortedRoundKeys = rounds.keys.toList()..sort();
    for (final r in sortedRoundKeys) {
      final allDone =
          rounds[r]!.every((m) => m['status']?.toString() == 'completed');
      if (allDone) {
        lastCompletedRound = r;
      } else {
        break; // tik nuoseklios baigtos rundos
      }
    }

    if (lastCompletedRound == 0) return 0;

    final nextRound = lastCompletedRound + 1;
    if (rounds.containsKey(nextRound)) return 0;

    final lastRound = List<Map<String, dynamic>>.from(
      rounds[lastCompletedRound]!,
    )..sort((a, b) {
        final an = (a['match_num'] as num?)?.toInt() ?? 0;
        final bn = (b['match_num'] as num?)?.toInt() ?? 0;
        return an.compareTo(bn);
      });

    final isTeamBracket = lastRound.any(
      (m) => _jsonMap(m['match_details'])['team1_id'] != null,
    );

    final winners = <String>[];
    final seenWinners = <String>{};
    for (final m in lastRound) {
      String? w;
      if (isTeamBracket) {
        final details = _jsonMap(m['match_details']);
        w = details['winner_team_id']?.toString();
      } else {
        w = m['winner_id']?.toString();
      }
      if (w == null || w.isEmpty) continue;
      // Apsauga nuo dubliuotos 1 rundos (tie patys laimėtojai 2x)
      if (seenWinners.add(w)) winners.add(w);
    }

    if (winners.length < 2) return 0;

    final now = DateTime.now().toUtc().toIso8601String();
    var generated = 0;
    final isPlayoff = lastRound.any(
      (m) => _jsonMap(m['match_details'])['is_playoff'] == true,
    );

    if (isTeamBracket) {
      final teamMeta = <String, Map<String, dynamic>>{};
      for (final m in lastRound) {
        final details = _jsonMap(m['match_details']);
        for (final side in ['1', '2']) {
          final tid = details['team${side}_id']?.toString();
          if (tid == null) continue;
          teamMeta[tid] = {
            'name': details['team${side}_name'],
            'players': _asStringList(details['team${side}_players']),
          };
        }
      }

      for (var i = 0; i + 1 < winners.length; i += 2) {
        final t1Id = winners[i];
        final t2Id = winners[i + 1];
        final t1 = teamMeta[t1Id] ?? {};
        final t2 = teamMeta[t2Id] ?? {};
        final t1Players = (t1['players'] as List<String>?) ?? [];
        final t2Players = (t2['players'] as List<String>?) ?? [];
        if (t1Players.isEmpty || t2Players.isEmpty) continue;

        await _client.from('matches').insert({
          'player1_id': t1Players.first,
          'player2_id': t2Players.first,
          'status': 'scheduled',
          'tournament_id': null,
          'round': nextRound,
          'match_num': (i ~/ 2) + 1,
          'bracket_type': 'main',
          'match_date': now,
          'match_details': {
            'match_type': 'blitz',
            'lobby_id': lobbyId,
            if (isPlayoff) 'is_playoff': true,
            'team1_id': t1Id,
            'team2_id': t2Id,
            'team1_name': t1['name'],
            'team2_name': t2['name'],
            'team1_players': t1Players,
            'team2_players': t2Players,
          },
        });
        generated++;
      }
    } else {
      for (var i = 0; i + 1 < winners.length; i += 2) {
        await _client.from('matches').insert({
          'player1_id': winners[i],
          'player2_id': winners[i + 1],
          'status': 'scheduled',
          'tournament_id': null,
          'round': nextRound,
          'match_num': (i ~/ 2) + 1,
          'bracket_type': 'main',
          'match_date': now,
          'match_details': {
            'match_type': 'blitz',
            'lobby_id': lobbyId,
            if (isPlayoff) 'is_playoff': true,
          },
        });
        generated++;
      }
    }

    return generated;
  }

  static String _generateJoinCode() {
    final random = DateTime.now().millisecondsSinceEpoch.toString();
    return random.substring(random.length - 6).toUpperCase();
  }

  static String _generatePaymentCode(String userId) {
    final year = DateTime.now().year;
    final userShort = userId.replaceAll('-', '').length >= 4
        ? userId.replaceAll('-', '').substring(0, 4).toUpperCase()
        : userId.toUpperCase();
    final random = (DateTime.now().millisecondsSinceEpoch % 9999)
        .toString()
        .padLeft(4, '0');
    return 'BLITZ-$year-$userShort-$random';
  }
}
