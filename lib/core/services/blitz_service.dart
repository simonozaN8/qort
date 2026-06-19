import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Blitz lobby CRUD — kūrėjas moka už talpą, dalyviams nemokama.
class BlitzService {
  BlitzService._();

  static final _client = Supabase.instance.client;
  static const maxLobbyDuration = Duration(days: 3);

  /// Aktyvūs lobby (ne pasibaigę, atviri ar vykstantys).
  static Future<List<Map<String, dynamic>>> loadActiveLobbies({
    String? sport,
  }) async {
    var query = _client
        .from('blitz_lobbies')
        .select(
          '*, host_profile:profiles!host_id(nickname, photo_url), '
          'blitz_participants(count)',
        )
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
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

  /// Mano lobby (host arba dalyvis) — visi visibility tipai.
  static Future<List<Map<String, dynamic>>> loadMyLobbies() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return [];

    const lobbySelect =
        '*, host_profile:profiles!host_id(nickname, photo_url), '
        'blitz_participants(count)';

    final hosted = await _client
        .from('blitz_lobbies')
        .select(lobbySelect)
        .eq('host_id', userId)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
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
      final exp = l['expires_at']?.toString();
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
    required int matchesToWin,
    required Duration validFor,
    String? name,
    String? teamSize,
    String visibility = 'open',
  }) async {
    final hostId = _client.auth.currentUser?.id;
    if (hostId == null) {
      throw Exception('Neprisijungta');
    }

    final teamSizeInt = _teamSizeFromFormat(format);
    final teamCount = (maxParticipants / teamSizeInt).ceil();

    final tier = await _fetchPricingTier(teamCount);
    final priceEur = (tier?['price_eur'] as num?)?.toDouble() ?? 0;
    final tierId = tier?['id']?.toString();

    final joinCode = _generateJoinCode();
    final duration =
        validFor > maxLobbyDuration ? maxLobbyDuration : validFor;
    final expiresAt = DateTime.now().toUtc().add(duration);
    final paymentStatus = priceEur > 0 ? 'unpaid' : 'free';

    final data = <String, dynamic>{
      'host_id': hostId,
      'sport': sport,
      'format': format,
      'max_teams': maxParticipants,
      'matches_to_win': matchesToWin,
      'join_code': joinCode,
      'expires_at': expiresAt.toIso8601String(),
      'status': priceEur > 0 ? 'pending_payment' : 'open',
      if (tierId != null) 'pricing_tier_id': tierId,
      'price_paid_eur': priceEur,
      'payment_status': paymentStatus,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (teamSize != null && teamSize.trim().isNotEmpty)
        'team_size': teamSize.trim(),
      'visibility': visibility,
    };

    if (priceEur > 0) {
      data['payment_code'] = _generatePaymentCode(hostId);
    }

    final result = await _client
        .from('blitz_lobbies')
        .insert(data)
        .select()
        .single();

    final lobby = Map<String, dynamic>.from(result as Map);

    final hostProfile = await _client
        .from('profiles')
        .select('blitz_points')
        .eq('id', hostId)
        .maybeSingle();
    final bpSnapshot = (hostProfile?['blitz_points'] as num?)?.toInt() ?? 0;

    await _client.from('blitz_participants').insert({
      'lobby_id': lobby['id'],
      'user_id': hostId,
      'bp_snapshot': bpSnapshot,
    });

    return lobby;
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
      return lobby;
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

    return lobby;
  }

  /// Krauti lobby pilną info (dalyviai + matches).
  static Future<Map<String, dynamic>> loadLobbyDetail(String lobbyId) async {
    final lobby = await _client
        .from('blitz_lobbies')
        .select('*, host:host_id(id, nickname, photo_url, blitz_points)')
        .eq('id', lobbyId)
        .maybeSingle();

    if (lobby == null) throw Exception('Lobby nerasta');

    final lobbyMap = Map<String, dynamic>.from(lobby as Map);
    final hostId = lobbyMap['host_id']?.toString();
    if (hostId != null) {
      await _ensureHostParticipant(lobbyId, hostId);
    }

    final participants = await _client
        .from('blitz_participants')
        .select('*, user:user_id(id, nickname, photo_url, blitz_points)')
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
          '*, player1:player1_id(nickname, photo_url), '
          'player2:player2_id(nickname, photo_url)',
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

  /// Įvesti rezultatą ir skirti BP laimėtojui.
  static Future<void> submitBlitzMatchResult({
    required String matchId,
    required String winnerId,
    required String scoreP1,
    required String scoreP2,
  }) async {
    await _client.from('matches').update({
      'status': 'completed',
      'winner_id': winnerId,
      'score_p1': scoreP1,
      'score_p2': scoreP2,
      'completed_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', matchId);

    await _client.rpc('increment_blitz_points', params: {
      'user_id_arg': winnerId,
      'amount': 50,
    });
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
    final lobby = await _client
        .from('blitz_lobbies')
        .select('match_format, format')
        .eq('id', lobbyId)
        .single();

    final lobbyMap = Map<String, dynamic>.from(lobby as Map);
    final matchFormat = lobbyMap['match_format']?.toString() ?? 'round_robin';
    final lobbyFormat = lobbyMap['format']?.toString() ?? '1v1';

    if (lobbyFormat == '1v1') {
      return _generate1v1Matches(lobbyId, matchFormat);
    }

    return _generateTeamMatches(lobbyId, matchFormat);
  }

  static Future<List<Map<String, dynamic>>> _generate1v1Matches(
    String lobbyId,
    String matchFormat,
  ) async {
    final participants = await _client
        .from('blitz_participants')
        .select('user_id')
        .eq('lobby_id', lobbyId);

    final players = (participants as List)
        .map((p) => (p as Map)['user_id']?.toString())
        .whereType<String>()
        .toList();

    final matches = <Map<String, dynamic>>[];
    final now = DateTime.now().toUtc().toIso8601String();

    if (matchFormat == 'round_robin') {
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
    } else {
      for (var i = 0; i < players.length; i += 2) {
        if (i + 1 < players.length) {
          final m = await _client
              .from('matches')
              .insert({
                'player1_id': players[i],
                'player2_id': players[i + 1],
                'status': 'scheduled',
                'tournament_id': null,
                'round': 1,
                'match_num': (i ~/ 2) + 1,
                'bracket_type': 'main',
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
    }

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
    } else {
      for (var i = 0; i < teamsList.length; i += 2) {
        if (i + 1 >= teamsList.length) continue;

        final team1 = teamsList[i];
        final team2 = teamsList[i + 1];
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
              'round': 1,
              'match_num': (i ~/ 2) + 1,
              'bracket_type': 'main',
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

    await _client.from('blitz_lobbies').update({
      'status': 'in_progress',
    }).eq('id', lobbyId);

    return matches;
  }

  static int _teamSizeFromFormat(String format) {
    switch (format) {
      case '1v1':
        return 1;
      case '2v2':
        return 2;
      case '3v3':
      case '3x3':
        return 3;
      case '5v5':
        return 5;
      default:
        final m = RegExp(r'^(\d+)[vx](\d+)$', caseSensitive: false)
            .firstMatch(format);
        if (m != null) {
          return int.tryParse(m.group(1)!) ?? 2;
        }
        return 2;
    }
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
  /// [participantCount] — max dalyvių; viduje konvertuojama į komandų skaičių.
  static double calculatePrice(
    List<Map<String, dynamic>> tiers,
    int participantCount,
    String format,
  ) {
    final teamSize = _teamSizeFromFormat(format);
    final teamCount = (participantCount / teamSize).ceil();

    for (final tier in tiers) {
      final min = (tier['min_participants'] as num?)?.toInt() ?? 0;
      final max = (tier['max_participants'] as num?)?.toInt();
      if (teamCount >= min && (max == null || teamCount <= max)) {
        return (tier['price_eur'] as num?)?.toDouble() ?? 0;
      }
    }
    return 0;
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

  static Future<void> _ensureHostParticipant(
    String lobbyId,
    String hostId,
  ) async {
    final existing = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', lobbyId)
        .eq('user_id', hostId)
        .maybeSingle();

    if (existing != null) return;

    final profile = await _client
        .from('profiles')
        .select('blitz_points')
        .eq('id', hostId)
        .maybeSingle();
    final bpSnapshot = (profile?['blitz_points'] as num?)?.toInt() ?? 0;

    await _client.from('blitz_participants').insert({
      'lobby_id': lobbyId,
      'user_id': hostId,
      'bp_snapshot': bpSnapshot,
    });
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
