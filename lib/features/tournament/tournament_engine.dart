import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants/query_limits.dart';
import '../../core/utils/datetime_utils.dart';
import 'tournament_placement.dart';

class TournamentEngine {
  static Future<void> generateTournamentMatches(String tournamentId) async {
    final client = Supabase.instance.client;

    try {
      final tRes = await client
          .from('tournaments')
          .select()
          .eq('id', tournamentId)
          .single();

      var rawStages = tRes['stages_config'];
      List<dynamic> stages = [];
      if (rawStages is List) {
        stages = List.from(rawStages);
      } else if (rawStages is Map) {
        stages = [rawStages];
      }

      if (stages.isEmpty) return;

      final pRes = await client
          .from('tournament_participants')
          .select()
          .eq('tournament_id', tournamentId);
      List<dynamic> allParticipants = List.from(pRes);

      if (allParticipants.length < 2) return;

      // Prieš generuojant naujus, ištriname senus mačus, kad nebūtų dublikatų
      await client.from('matches').delete().eq('tournament_id', tournamentId);

      // Randame "Target" etapus (Atkrintamąsias), kurios laukia žaidėjų po grupių.
      Set<String> targetStages = {};
      for (var s in stages) {
        if (s['advance_to'] != null && s['advance_to'] != 'none') {
          targetStages.add(s['advance_to']);
        }
        if (s['drop_to'] != null && s['drop_to'] != 'none') {
          targetStages.add(s['drop_to']);
        }
      }

      // Generuojame TIK pradinius etapus
      for (var stage in stages) {
        String stageId =
            stage['id'] ?? 'stage_${DateTime.now().millisecondsSinceEpoch}';
        String format = stage['format'] ?? "Round Robin (Grupės)";
        String division = stage['division'] ?? 'Visi';

        // Jei tai etapas, kuris laukia žaidėjų po grupių - jam pradinių burtų negeneruojame!
        if (targetStages.contains(stageId)) continue;

        // Atrenkame TIK to konkretaus diviziono dalyvius
        List<dynamic> stageParticipants = allParticipants.where((p) {
          if (division == 'Visi') return true;
          return p['division'] == division;
        }).toList();

        if (stageParticipants.length < 2) continue;

        if (format.contains('Grupės') ||
            format.contains('Round Robin') ||
            format.contains('Swiss')) {
          int groupCount =
              int.tryParse(stage['group_count']?.toString() ?? '2') ?? 2;
          await _generateRoundRobinByGroupCount(
            client,
            tournamentId,
            stageId,
            stageParticipants,
            groupCount,
          );
        } else if (format.contains('Elimination') ||
            format.contains('Atkrintamosios') ||
            format.contains('Kvalifikacija') ||
            format.contains('Paguodos')) {
          bool isQual = format.contains('Kvalifikacija');
          await _generateSingleElimination(
            client,
            tournamentId,
            stageId,
            stageParticipants,
            isQualification: isQual,
          );
        } else if (format.contains('Piramidė') || format.contains('Ladder')) {
          await _assignLadderPositions(client, tournamentId, stageParticipants);
        }
      }
    } catch (e) {
      debugPrint("Klaida generuojant mačus: $e");
      rethrow;
    }
  }

  static Future<void> _generateRoundRobinByGroupCount(
    SupabaseClient client,
    String tournamentId,
    String stageId,
    List<dynamic> participants,
    int totalGroups,
  ) async {
    participants.shuffle();
    List<List<dynamic>> groups = List.generate(totalGroups, (_) => []);
    for (int i = 0; i < participants.length; i++) {
      groups[i % totalGroups].add(participants[i]);
    }
    const String alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    List<Map<String, dynamic>> matchesToInsert = [];

    for (int g = 0; g < groups.length; g++) {
      String groupName = "Grupė ${alphabet[g]}";
      List<dynamic> groupPlayers = groups[g];
      for (int i = 0; i < groupPlayers.length; i++) {
        for (int j = i + 1; j < groupPlayers.length; j++) {
          matchesToInsert.add({
            'tournament_id': tournamentId,
            'stage': stageId,
            'group_name': groupName,
            'round': 1,
            'player1_id': groupPlayers[i]['user_id'],
            'player2_id': groupPlayers[j]['user_id'],
            'status': 'pending',
            'score_p1': 0,
            'score_p2': 0,
            'created_at': DateTime.now().toIso8601String(),
          });
        }
      }
    }
    if (matchesToInsert.isNotEmpty) {
      await client.from('matches').insert(matchesToInsert);
    }
  }

  static bool isLadderFormat(String? format) =>
      (format ?? '').contains('Ladder') || (format ?? '').contains('Piramidė');

  static bool isRoundRobinFormat(String? format) {
    final f = format ?? '';
    return f.contains('Grupės') ||
        f.contains('Round Robin') ||
        f.contains('Swiss');
  }

  /// Papildomi round-robin mačai vėliau prisijungusiam dalyviui (vs visi grupės žaidėjai).
  static Future<int> addParticipantToGroup({
    required String tournamentId,
    required String stageId,
    required String userId,
    required String groupName,
  }) async {
    final client = Supabase.instance.client;

    final existingRes = await client
        .from('matches')
        .select()
        .eq('tournament_id', tournamentId)
        .eq('stage', stageId)
        .eq('group_name', groupName);
    final existing = List<Map<String, dynamic>>.from(existingRes);

    final opponents = <String>{};
    var maxMatchNum = 0;
    for (final m in existing) {
      final p1 = m['player1_id']?.toString();
      final p2 = m['player2_id']?.toString();
      if (p1 != null && p1.isNotEmpty) opponents.add(p1);
      if (p2 != null && p2.isNotEmpty) opponents.add(p2);
      final mn = int.tryParse(m['match_num']?.toString() ?? '0') ?? 0;
      if (mn > maxMatchNum) maxMatchNum = mn;
    }
    opponents.remove(userId);

    if (opponents.isEmpty) {
      throw Exception(
        'Grupėje nėra kitų žaidėjų — negalima sugeneruoti mačų.',
      );
    }

    bool pairExists(String a, String b) {
      for (final m in existing) {
        final p1 = m['player1_id']?.toString();
        final p2 = m['player2_id']?.toString();
        if ((p1 == a && p2 == b) || (p1 == b && p2 == a)) return true;
      }
      return false;
    }

    final matchesToInsert = <Map<String, dynamic>>[];
    var matchNum = maxMatchNum;
    for (final opponent in opponents) {
      if (pairExists(userId, opponent)) continue;
      matchNum++;
      matchesToInsert.add({
        'tournament_id': tournamentId,
        'stage': stageId,
        'group_name': groupName,
        'round': 1,
        'match_num': matchNum,
        'player1_id': userId,
        'player2_id': opponent,
        'status': 'pending',
        'score_p1': 0,
        'score_p2': 0,
        'created_at': DateTime.now().toIso8601String(),
      });
    }

    if (matchesToInsert.isEmpty) return 0;
    await client.from('matches').insert(matchesToInsert);
    return matchesToInsert.length;
  }

  static Future<void> _generateSingleElimination(
    SupabaseClient client,
    String tournamentId,
    String stageId,
    List<dynamic> participants, {
    bool isQualification = false,
  }) async {
    if (participants.isEmpty) return;

    final tRes = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .single();
    String playoffPlaces = "Tik nugalėtoją";
    if (tRes['stages_config'] != null) {
      List<dynamic> stages = tRes['stages_config'] is List
          ? List.from(tRes['stages_config'])
          : [tRes['stages_config']];
      var sConf = stages.where((s) => s['id'] == stageId).toList();
      if (sConf.isNotEmpty) {
        playoffPlaces =
            sConf.first['playoff_places']?.toString() ?? "Tik nugalėtoją";
      }
    }

    if (isQualification) {
      participants.shuffle();
      List<Map<String, dynamic>> matchesToInsert = [];
      int matchNum = 1;
      for (int i = 0; i < participants.length; i += 2) {
        String? p1 = participants[i]['user_id'];
        String? p2 = (i + 1 < participants.length)
            ? participants[i + 1]['user_id']
            : null;
        String status = p2 == null ? 'completed' : 'pending';
        matchesToInsert.add({
          'tournament_id': tournamentId,
          'stage': stageId,
          'round': 1,
          'match_num': matchNum++,
          'player1_id': p1,
          'player2_id': p2,
          'status': status,
          'winner_id': p2 == null ? p1 : null,
          'created_at': DateTime.now().toIso8601String(),
          if (p2 == null) 'match_details': {'score_str': 'BYE'},
        });
      }
      if (matchesToInsert.isNotEmpty) {
        await client.from('matches').insert(matchesToInsert);
      }
      return;
    }

    // Kiekvienoje poroje bent vienas žaidėjas: dviejų laisvų (BYE) pora
    // neturėtų laimėtojo, ir medis užstrigtų.
    int totalPlayers = 2;
    while (totalPlayers < participants.length) {
      totalPlayers *= 2;
    }
    final drawn = List<dynamic>.from(participants)..shuffle();
    final half = totalPlayers ~/ 2;
    final firstSlots = drawn.take(half).toList();
    final secondSlots = <dynamic>[
      ...drawn.skip(half),
      ...List.filled(totalPlayers - drawn.length, null),
    ]..shuffle();
    List<Map<String, dynamic>> matchesToInsert = [];
    int matchNum = 1;
    int currentRoundMatches = half;

    for (int i = 0; i < currentRoundMatches; i++) {
      String? p1 = firstSlots[i]['user_id'];
      String? p2 = secondSlots[i]?['user_id'];
      String status = 'pending';
      String? winnerId;
      if (p1 == null && p2 != null) {
        status = 'completed';
        winnerId = p2;
      } else if (p2 == null && p1 != null) {
        status = 'completed';
        winnerId = p1;
      }

      matchesToInsert.add({
        'tournament_id': tournamentId,
        'stage': stageId,
        'round': 1,
        'match_num': matchNum++,
        'player1_id': p1,
        'player2_id': p2,
        'status': status,
        'winner_id': winnerId,
        'created_at': DateTime.now().toIso8601String(),
        if (status == 'completed') 'match_details': {'score_str': 'BYE'},
      });
    }

    int prevMatches = currentRoundMatches;
    int r = 2;
    while (prevMatches > 1) {
      int nextMatches = (prevMatches / 2).ceil();
      for (int i = 0; i < nextMatches; i++) {
        matchesToInsert.add({
          'tournament_id': tournamentId,
          'stage': stageId,
          'round': r,
          'match_num': i + 1,
          'player1_id': null,
          'player2_id': null,
          'status': 'pending',
          'created_at': DateTime.now().toIso8601String(),
        });
      }
      prevMatches = nextMatches;
      r++;
    }

    bool playThird =
        playoffPlaces == "Dėl 3 vietos" || playoffPlaces.contains("Visas");
    bool playAll = playoffPlaces.contains("Visas");

    // Placement shell'ai — NEPRIKLAUSOMAI nuo drop_to / eliminatedPlayers.
    // 99 = 3v, 98 = 5v, 97 = 7v (pralaimėtojai užpildomi vėliau).
    // Skaičiuojami tikri dalyviai: su BYE vietų mačui pritrūktų varžovo.
    if (playThird && participants.length >= 4) {
      matchesToInsert.add({
        'tournament_id': tournamentId,
        'stage': stageId,
        'round': 99,
        'match_num': 1,
        'player1_id': null,
        'player2_id': null,
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
        'match_details': {
          'placement_match': true,
          'place': 3,
          'label': 'Dėl 3 vietos',
        },
      });
    }

    if (playAll && participants.length >= 8) {
      matchesToInsert.add({
        'tournament_id': tournamentId,
        'stage': stageId,
        'round': 98,
        'match_num': 1,
        'player1_id': null,
        'player2_id': null,
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
        'match_details': {
          'placement_match': true,
          'place': 5,
          'label': 'Dėl 5 vietos',
        },
      });
      matchesToInsert.add({
        'tournament_id': tournamentId,
        'stage': stageId,
        'round': 97,
        'match_num': 1,
        'player1_id': null,
        'player2_id': null,
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
        'match_details': {
          'placement_match': true,
          'place': 7,
          'label': 'Dėl 7 vietos',
        },
      });
    }

    if (matchesToInsert.isNotEmpty) {
      final insertedData = await client
          .from('matches')
          .insert(matchesToInsert)
          .select();
      for (var m in insertedData) {
        if (m['status'] == 'completed' &&
            m['winner_id'] != null &&
            m['round'] == 1) {
          int mNum = int.parse(m['match_num'].toString()),
              nextM = (mNum + 1) ~/ 2;
          bool isP1 = (mNum % 2) != 0;
          final nextMatches = await client
              .from('matches')
              .select()
              .eq('tournament_id', tournamentId)
              .eq('stage', stageId)
              .eq('round', 2)
              .eq('match_num', nextM);
          if (nextMatches.isNotEmpty) {
            await client
                .from('matches')
                .update({isP1 ? 'player1_id' : 'player2_id': m['winner_id']})
                .eq('id', nextMatches.first['id']);
          }
        }
      }
    }
  }

  static Future<void> _assignLadderPositions(
    SupabaseClient client,
    String tournamentId,
    List<dynamic> participants,
  ) async {
    var last = 0;
    for (final p in participants) {
      final position = int.tryParse('${p['ladder_position']}') ?? 0;
      if (position > last) last = position;
    }
    // Jau užimtos vietos nekeičiamos, vėliau prisijungę stoja į galą.
    for (final p in participants) {
      if (p['ladder_position'] != null) continue;
      await client
          .from('tournament_participants')
          .update({'ladder_position': ++last})
          .eq('id', p['id']);
    }
  }

  static Future<Map<String, dynamic>> calculatePlayoffQualifiers(
    String tournamentId,
    String stageId,
  ) async {
    final client = Supabase.instance.client;
    final tRes = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .single();
    List<dynamic> stages = [];
    int winPts = 3, tiePts = 1, lossPts = 0;
    bool allowTies = false;
    int advancingCount = 2;
    String format = 'Round Robin (Grupės)';
    String division = 'Visi';

    if (tRes['stages_config'] != null) {
      stages = tRes['stages_config'] is List
          ? List.from(tRes['stages_config'])
          : [tRes['stages_config']];
      var currentStageConfig = stages.where((s) => s['id'] == stageId).toList();
      if (currentStageConfig.isNotEmpty) {
        var sConf = currentStageConfig.first;
        format = sConf['format'] ?? 'Round Robin (Grupės)';
        division = sConf['division']?.toString() ?? 'Visi';
        advancingCount =
            int.tryParse(sConf['advancing_players']?.toString() ?? '2') ?? 2;
        allowTies = sConf['allow_ties'] == true;
        winPts = int.tryParse(sConf['points_for_win']?.toString() ?? '3') ?? 3;
        tiePts = int.tryParse(sConf['points_for_tie']?.toString() ?? '1') ?? 1;
        lossPts =
            int.tryParse(sConf['points_for_loss']?.toString() ?? '0') ?? 0;
      }
    }

    final matches = await client
        .from('matches')
        .select()
        .eq('tournament_id', tournamentId)
        .eq('stage', stageId)
        .limit(QueryLimits.tournamentMatches);
    final participants = await client
        .from('tournament_participants')
        .select()
        .eq('tournament_id', tournamentId)
        .limit(QueryLimits.tournamentParticipants);

    List<Map<String, dynamic>> qualified = [], eliminated = [];

    if (isLadderFormat(format)) {
      final ranked = participants
          .where((p) =>
              p['ladder_position'] != null &&
              (division == 'Visi' ||
                  p['division'] == null ||
                  p['division'] == division))
          .toList()
        ..sort((a, b) => (a['ladder_position'] as int)
            .compareTo(b['ladder_position'] as int));
      for (final (i, p) in ranked.indexed) {
        (i < advancingCount ? qualified : eliminated).add({
          'user_id': p['user_id'],
          'name': p['team_name'] ?? 'Nežinomas',
          'group': 'Piramidė',
          'position': p['ladder_position'],
          'points': 0,
        });
      }
      return {'qualified': qualified, 'eliminated': eliminated};
    }

    if (format.contains('Kvalifikacija') || format.contains('Elimination')) {
      for (var m in matches) {
        if (m['status'] == 'completed') {
          String? wId = m['winner_id'];
          String? p1 = m['player1_id'];
          String? p2 = m['player2_id'];

          if (wId == null) continue;

          String? lId = (wId == p1) ? p2 : p1;

          var wList = participants.where((p) => p['user_id'] == wId).toList();
          var winnerP = wList.isNotEmpty ? wList.first : null;

          dynamic loserP;
          if (lId != null) {
            var lList = participants.where((p) => p['user_id'] == lId).toList();
            loserP = lList.isNotEmpty ? lList.first : null;
          }

          if (winnerP != null) {
            qualified.add({
              'user_id': winnerP['user_id'],
              'name': winnerP['team_name'] ?? 'Nežinomas',
              'group': 'Kvalifikacija',
              'points': 0,
            });
          }
          if (loserP != null) {
            eliminated.add({
              'user_id': loserP['user_id'],
              'name': loserP['team_name'] ?? 'Nežinomas',
              'group': 'Kvalifikacija',
              'points': 0,
            });
          }
        }
      }
      return {'qualified': qualified, 'eliminated': eliminated};
    }

    final groups = groupStandings(
      matches: matches,
      participants: participants,
      winPts: winPts,
      tiePts: tiePts,
      lossPts: lossPts,
      allowTies: allowTies,
    );

    groups.forEach((key, list) {
      for (int i = 0; i < list.length; i++) {
        if (i < advancingCount) {
          qualified.add(list[i]);
        } else {
          eliminated.add(list[i]);
        }
      }
    });

    return {'qualified': qualified, 'eliminated': eliminated};
  }

  static Future<void> transitionToPlayoffs(
    String tournamentId,
    String sourceStageId,
    List<dynamic> finalQualifiers,
    List<dynamic> finalEliminated,
  ) async {
    final client = Supabase.instance.client;
    final tRes = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .single();
    List<dynamic> stages = [];
    String advanceTargetId = 'none', dropTargetId = 'none';

    if (tRes['stages_config'] != null) {
      stages = tRes['stages_config'] is List
          ? List.from(tRes['stages_config'])
          : [tRes['stages_config']];
      var sourceStage = stages.where((s) => s['id'] == sourceStageId).toList();
      if (sourceStage.isNotEmpty) {
        advanceTargetId = sourceStage.first['advance_to']?.toString() ?? 'none';
        dropTargetId = sourceStage.first['drop_to']?.toString() ?? 'none';
      }
    }

    var advList = stages.where((s) => s['id'] == advanceTargetId).toList();
    var advanceStage = advList.isNotEmpty ? advList.first : null;
    var dropList = stages.where((s) => s['id'] == dropTargetId).toList();
    var dropStage = dropList.isNotEmpty ? dropList.first : null;

    for (final target in [
      if (finalQualifiers.isNotEmpty) advanceStage,
      if (finalEliminated.isNotEmpty) dropStage,
    ]) {
      if (target != null) await _ensureStageNotStarted(tournamentId, target);
    }

    if (advanceStage != null && finalQualifiers.isNotEmpty) {
      await client
          .from('matches')
          .delete()
          .eq('tournament_id', tournamentId)
          .eq('stage', advanceStage['id']);
      String advFormat = advanceStage['format'] ?? '';
      if (advFormat.contains('Grupės') || advFormat.contains('Swiss')) {
        int groupCount =
            int.tryParse(advanceStage['group_count']?.toString() ?? '2') ?? 2;
        await _generateRoundRobinByGroupCount(
          client,
          tournamentId,
          advanceStage['id'],
          finalQualifiers,
          groupCount,
        );
      } else {
        bool isQual = advFormat.contains('Kvalifikacija');
        // Placement shell'ai kuriami iš playoff_places etapo viduje —
        // eliminatedPlayers nebereikalingi (drop_to = atskiras paguodos etapas).
        await _generateSingleElimination(
          client,
          tournamentId,
          advanceStage['id'],
          finalQualifiers,
          isQualification: isQual,
        );
      }
    }

    if (dropStage != null && finalEliminated.isNotEmpty) {
      await client
          .from('matches')
          .delete()
          .eq('tournament_id', tournamentId)
          .eq('stage', dropStage['id']);
      String dropFormat = dropStage['format'] ?? '';
      if (dropFormat.contains('Grupės') || dropFormat.contains('Swiss')) {
        int groupCount =
            int.tryParse(dropStage['group_count']?.toString() ?? '2') ?? 2;
        await _generateRoundRobinByGroupCount(
          client,
          tournamentId,
          dropStage['id'],
          finalEliminated,
          groupCount,
        );
      } else {
        bool isQual = dropFormat.contains('Kvalifikacija');
        await _generateSingleElimination(
          client,
          tournamentId,
          dropStage['id'],
          finalEliminated,
          isQualification: isQual,
        );
      }
    }
  }

  /// Pakartotinai perduodant etapo poros sudaromos iš naujo, todėl jau
  /// sužaisti ar įvesti rezultatai dingtų.
  static Future<void> _ensureStageNotStarted(
    String tournamentId,
    Map stage,
  ) async {
    final matches = await _fetchAll('matches', tournamentId);
    final started = matches.where((m) =>
        m['stage'] == stage['id'] &&
        !isByeMatch(m) &&
        const {'completed', 'played_waiting', 'disputed'}
            .contains(m['status']));
    if (started.isEmpty) return;
    throw Exception(
      'etape „${stage['name'] ?? stage['id']}“ jau yra sužaistų mačų '
      '(${started.length}), todėl porų iš naujo sudaryti negalima',
    );
  }

  static Future<void> adminSwapParticipant(
    String matchId,
    int playerSlot,
    String newParticipantId,
  ) async {
    final client = Supabase.instance.client;
    String columnToUpdate = playerSlot == 1 ? 'player1_id' : 'player2_id';
    try {
      await client
          .from('matches')
          .update({
            columnToUpdate: newParticipantId,
            'status': 'pending',
            'score_p1': 0,
            'score_p2': 0,
            'winner_id': null,
          })
          .eq('id', matchId);
    } catch (e) {
      throw Exception("Klaida");
    }
  }

  /// Traumuotų dalyvių likusius mačus įskaito varžovams (W/O). Grąžina kiek.
  ///
  /// Įvesti, bet nepatvirtinti ar ginčijami rezultatai neliečiami.
  static Future<int> processInjuries(String tournamentId) async {
    final client = Supabase.instance.client;
    final injured = {
      for (final p in await _fetchAll('tournament_participants', tournamentId))
        if (p['is_injured'] == true) p['user_id'],
    };
    if (injured.isEmpty) return 0;
    final tournament = await client
        .from('tournaments')
        .select()
        .eq('id', tournamentId)
        .single();
    if (tournament['finished_at'] != null ||
        tournament['status'] == 'cancelled') {
      return 0;
    }

    var count = 0;
    // Laimėtojas gali patekti pas kitą traumuotą — kartojama, kol yra ką.
    while (true) {
      final open = (await _fetchAll('matches', tournamentId)).where((m) =>
          m['player1_id'] != null &&
          m['player2_id'] != null &&
          !const {'completed', 'cancelled', 'played_waiting', 'disputed'}
              .contains(m['status']) &&
          // Abu traumuoti — laimėtojo nėra, sprendžia organizatorius.
          injured.contains(m['player1_id']) !=
              injured.contains(m['player2_id']));
      if (open.isEmpty) return count;
      for (final m in open.toList()) {
        final firstOut = injured.contains(m['player1_id']);
        final res = await finalizeMatchAndAdvance(
          matchId: m['id'].toString(),
          walkoverWinnerId: m[firstOut ? 'player2_id' : 'player1_id'],
          injuredUserId: m[firstOut ? 'player1_id' : 'player2_id'],
          completionNote: 'Varžovo trauma',
          adminOverride: true,
        );
        if (res['success'] != true) {
          throw Exception(res['message'] ?? 'nepavyko įskaityti W/O');
        }
        count++;
      }
    }
  }

  /// Atšaukia traumą ir dėl jos įskaitytas technines pergales. Grąžina, kiek
  /// jų liko, nes laimėtojas jau žaidė toliau.
  static Future<int> revertLocalInjury(
    String tournamentId,
    String participantId,
    String userId,
  ) async {
    final client = Supabase.instance.client;
    await client
        .from('tournament_participants')
        .update({'is_injured': false})
        .eq('id', participantId);

    final all = await _fetchAll('matches', tournamentId);
    final walkovers = all.where((m) {
      final details = m['match_details'];
      return m['status'] == 'completed' &&
          details is Map &&
          details['injured_user_id'] == userId;
    }).toList()
      // Nuo vėliausių: vietų mačai (50+), tada paskutiniai raundai.
      ..sort((a, b) => _round(b).compareTo(_round(a)));

    var kept = 0;
    for (final m in walkovers) {
      final next = _slotsFilledBy(m, all);
      if (next.any((slot) => !const {'pending', 'scheduled', 'active', 'ready'}
          .contains(slot.$1['status']))) {
        kept++;
        continue;
      }
      for (final (match, column) in next) {
        await client
            .from('matches')
            .update({column: null}).eq('id', match['id'] as String);
        match[column] = null;
      }
      final details = Map<String, dynamic>.from(m['match_details'] as Map)
        ..removeWhere((key, _) => const {
              'walkover',
              'injured_user_id',
              'score_str',
              'completion_note',
            }.contains(key));
      final reset = {
        'status': 'pending',
        'winner_id': null,
        'completed_at': null,
        'match_details': details,
      };
      await client.from('matches').update(reset).eq('id', m['id'] as String);
      m.addAll(reset);
    }
    return kept;
  }

  static int _round(Map<String, dynamic> m) =>
      int.tryParse('${m['round']}') ?? 1;

  /// To paties etapo vėlesnių mačų vietos, į kurias pateko [match] dalyviai:
  /// laimėtojas — į kitą raundą, pralaimėtojas — į mačą dėl vietos.
  static List<(Map<String, dynamic>, String)> _slotsFilledBy(
    Map<String, dynamic> match,
    List<Map<String, dynamic>> all,
  ) {
    final round = _round(match);
    // Grupėse visi mačai yra 1 raundo, vietų mačai toliau neveda.
    if (round >= 50 || match['group_name'] != null) return const [];
    final winner = match['winner_id'];
    final loser = match['player1_id'] == winner
        ? match['player2_id']
        : match['player1_id'];
    return [
      for (final m in all)
        if (m['stage'] == match['stage'] &&
            (_round(m) == round + 1 || _round(m) >= 50))
          for (final column in ['player1_id', 'player2_id'])
            if (m[column] != null &&
                m[column] == (_round(m) >= 50 ? loser : winner))
              (m, column),
    ];
  }

  // =========================================================================
  // MAČO FINALIZAVIMAS IR BRACKET PERKĖLIMAS
  // =========================================================================

  static String? _winnerFromScores(
    int s1,
    int s2,
    String? player1Id,
    String? player2Id,
  ) {
    if (s1 > s2) return player1Id;
    if (s2 > s1) return player2Id;
    return null;
  }

  /// Vieningas kelias užbaigti mačą: winner_id, completed_at, bracket advance.
  ///
  /// Grąžina `{success, ...}` — jei etapas baigtas ir reikia playoff,
  /// `stage_transition_ready: true` + `transition_info` (UI preview).
  static Future<Map<String, dynamic>> finalizeMatchAndAdvance({
    required String matchId,
    int? scoreP1,
    int? scoreP2,
    String? completionNote,
    String? scoreStr,
    String? walkoverWinnerId,
    String? injuredUserId,
    bool adminOverride = false,
  }) async {
    final client = Supabase.instance.client;
    final row = await client.from('matches').select().eq('id', matchId).single();
    final match = Map<String, dynamic>.from(row as Map);

    final p1 = match['player1_id']?.toString();
    final p2 = match['player2_id']?.toString();

    // GUARD 1: abu žaidėjai
    if (p1 == null ||
        p1.isEmpty ||
        p2 == null ||
        p2.isEmpty) {
      return {
        'success': false,
        'error': 'match_incomplete',
        'message': 'Mačas neturi abiejų žaidėjų (TBD)',
      };
    }

    // GUARD 2: statusas
    final status = match['status']?.toString() ?? '';
    const allowedStatuses = {
      'active',
      'ready',
      'ongoing',
      'played_waiting',
      'in_progress',
    };
    if (!adminOverride && !allowedStatuses.contains(status)) {
      return {
        'success': false,
        'error': 'match_not_active',
        'message': 'Mačas dar neprasidėjęs (status: $status)',
        'status': status,
      };
    }

    // Techninė pergalė (varžovas neatvyko): be rezultato, laimėtojas nurodytas.
    final isWalkover = walkoverWinnerId != null;
    if (isWalkover) {
      scoreP1 = 0;
      scoreP2 = 0;
      scoreStr = walkoverScore;
    }
    final s1 = scoreP1 ?? int.tryParse(match['score_p1'].toString()) ?? 0;
    final s2 = scoreP2 ?? int.tryParse(match['score_p2'].toString()) ?? 0;
    final winnerId = walkoverWinnerId ?? _winnerFromScores(s1, s2, p1, p2);

    // GUARD 3: nugalėtojas
    if (winnerId == null || (winnerId != p1 && winnerId != p2)) {
      return {
        'success': false,
        'error': 'invalid_winner',
        'message': 'Nugalėtojas nėra šio mačo dalyvis / rezultatas netinkamas',
      };
    }

    final updatePayload = <String, dynamic>{
      'status': 'completed',
      'winner_id': winnerId,
      'completed_at': DateTimeUtils.toIsoUtc(DateTime.now()),
      'dispute_reason': null,
      'dispute_created_at': null,
      'dispute_by_user_id': null,
    };
    if (scoreP1 != null) updatePayload['score_p1'] = s1;
    if (scoreP2 != null) updatePayload['score_p2'] = s2;

    if (completionNote != null || scoreStr != null) {
      final rawDetails = match['match_details'];
      final details = rawDetails is Map
          ? Map<String, dynamic>.from(rawDetails)
          : <String, dynamic>{};
      if (completionNote != null) {
        details['completion_note'] = completionNote;
      }
      if (scoreStr != null) {
        details['score_str'] = scoreStr;
      }
      details.remove('walkover');
      if (isWalkover) details['walkover'] = true;
      details.remove('injured_user_id');
      if (injuredUserId != null) details['injured_user_id'] = injuredUserId;
      updatePayload['match_details'] = details;
    }

    await client.from('matches').update(updatePayload).eq('id', matchId);

    match['score_p1'] = s1;
    match['score_p2'] = s2;
    match['winner_id'] = winnerId;
    match['status'] = 'completed';

    // Draugiškas mačas (be turnyro): braketo / vietų / etapų logikos nėra.
    final tournamentIdStr = match['tournament_id']?.toString();
    if (tournamentIdStr == null || tournamentIdStr.isEmpty) {
      return {
        'success': true,
        'match_finalized': true,
        'stage_transition_ready': false,
        'tournament_complete': false,
      };
    }

    await moveWinnerToNextRound(match, winnerId);

    final tournamentComplete = await _isTournamentComplete(
      client,
      match['tournament_id'].toString(),
    );

    // AUTO-DETEKCIJA: ar etapas baigtas ir reikia playoff transition?
    final transitionInfo = await checkStageCompletion(match);
    if (transitionInfo['stage_completed'] == true &&
        transitionInfo['needs_transition'] == true) {
      return {
        'success': true,
        'match_finalized': true,
        'stage_transition_ready': true,
        'transition_info': transitionInfo,
        'tournament_complete': tournamentComplete,
      };
    }

    return {
      'success': true,
      'match_finalized': true,
      'stage_transition_ready': false,
      'tournament_complete': tournamentComplete,
    };
  }

  /// Viešas helperis: ar etapas baigtas ir reikia transition preview.
  static Future<Map<String, dynamic>> checkStageCompletion(
    Map<String, dynamic> match,
  ) async {
    final tournamentId = match['tournament_id']?.toString();
    final stageId = match['stage']?.toString();
    if (tournamentId == null ||
        stageId == null ||
        stageId.isEmpty ||
        stageId == 'null') {
      return {'stage_completed': false};
    }

    final client = Supabase.instance.client;
    final tournament = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .maybeSingle();
    if (tournament == null) return {'stage_completed': false};

    final stagesRaw = tournament['stages_config'];
    final stages = stagesRaw is List ? List.from(stagesRaw) : [];
    Map<String, dynamic>? stage;
    for (final s in stages) {
      if (s is Map && s['id']?.toString() == stageId) {
        stage = Map<String, dynamic>.from(s);
        break;
      }
    }
    if (stage == null) return {'stage_completed': false};

    final incomplete = await client
        .from('matches')
        .select('id')
        .eq('tournament_id', tournamentId)
        .eq('stage', stageId)
        .neq('status', 'completed')
        .neq('status', 'cancelled')
        .limit(QueryLimits.tournamentMatches);
    if ((incomplete as List).isNotEmpty) {
      return {'stage_completed': false};
    }

    final advanceTo = stage['advance_to']?.toString();
    final dropTo = stage['drop_to']?.toString();
    final hasAdvance =
        advanceTo != null && advanceTo.isNotEmpty && advanceTo != 'none';
    final hasDrop =
        dropTo != null && dropTo.isNotEmpty && dropTo != 'none';

    if (!hasAdvance && !hasDrop) {
      return {'stage_completed': true, 'needs_transition': false};
    }
    // „later“ — admin sukurs vėliau, ne auto
    if (advanceTo == 'later' || dropTo == 'later') {
      return {
        'stage_completed': true,
        'needs_transition': false,
        'deferred': true,
      };
    }

    var targetHasMatches = false;
    if (hasAdvance) {
      final c = await client
          .from('matches')
          .select('id')
          .eq('tournament_id', tournamentId)
          .eq('stage', advanceTo)
          .limit(1);
      targetHasMatches = (c as List).isNotEmpty;
    }
    if (!targetHasMatches && hasDrop) {
      final c = await client
          .from('matches')
          .select('id')
          .eq('tournament_id', tournamentId)
          .eq('stage', dropTo)
          .limit(1);
      targetHasMatches = (c as List).isNotEmpty;
    }
    if (targetHasMatches) {
      return {'stage_completed': true, 'needs_transition': false};
    }

    final qualifiers = await calculatePlayoffQualifiers(tournamentId, stageId);

    return {
      'stage_completed': true,
      'needs_transition': true,
      'tournament_id': tournamentId,
      'stage_id': stageId,
      'stage_name': stage['name']?.toString(),
      'advance_to': hasAdvance ? advanceTo : null,
      'drop_to': hasDrop ? dropTo : null,
      'qualified': qualifiers['qualified'],
      'eliminated': qualifiers['eliminated'],
    };
  }

  static Future<void> _assignPlayerToSlotIfNeeded(
    SupabaseClient client,
    String matchRowId,
    bool isPlayer1Slot,
    String playerId,
  ) async {
    final slotKey = isPlayer1Slot ? 'player1_id' : 'player2_id';
    final existing = await client
        .from('matches')
        .select(slotKey)
        .eq('id', matchRowId)
        .maybeSingle();
    if (existing == null) return;
    final current = existing[slotKey]?.toString();
    if (current == null || current.isEmpty || current == playerId) {
      await client
          .from('matches')
          .update({slotKey: playerId})
          .eq('id', matchRowId);
    }
  }

  static Future<void> _fillPlacementSlot(
    SupabaseClient client,
    String tournamentId,
    String stageId,
    int placementRound,
    String playerId,
  ) async {
    final rows = await client
        .from('matches')
        .select('id, player1_id, player2_id')
        .eq('tournament_id', tournamentId)
        .eq('stage', stageId)
        .eq('round', placementRound)
        .limit(5);

    if (rows.isEmpty) return;

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final p1 = row['player1_id']?.toString();
      final p2 = row['player2_id']?.toString();
      if (p1 == playerId || p2 == playerId) return; // jau įrašytas
    }

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final p1 = row['player1_id']?.toString();
      if (p1 == null || p1.isEmpty) {
        await client
            .from('matches')
            .update({'player1_id': playerId})
            .eq('id', row['id']);
        return;
      }
    }

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final p2 = row['player2_id']?.toString();
      if (p2 == null || p2.isEmpty) {
        final p1 = row['player1_id']?.toString();
        await client.from('matches').update({
          'player2_id': playerId,
          if (p1 != null && p1.isNotEmpty) 'status': 'pending',
        }).eq('id', row['id']);
        return;
      }
    }
  }

  /// Perkelia laimėtoją/pralaimėtoją į kitą raundą (single elimination).
  static Future<void> moveWinnerToNextRound(
    Map<String, dynamic> match,
    String winnerId,
  ) async {
    final client = Supabase.instance.client;
    final r = int.tryParse(match['round'].toString()) ?? 1;
    final m = int.tryParse(match['match_num'].toString()) ?? 1;
    final tId = match['tournament_id'].toString();
    final stage = match['stage'].toString();

    final loserId = match['player1_id'] == winnerId
        ? match['player2_id']?.toString()
        : match['player1_id']?.toString();

    final nextM = (m + 1) ~/ 2;
    final isP1 = (m % 2) != 0;

    final allMatches = await client
        .from('matches')
        .select('round')
        .eq('tournament_id', tId)
        .eq('stage', stage);
    var maxRound = 1;
    var hasThirdPlace = false;
    var hasAllPlaces = false;

    for (final mx in allMatches) {
      final rnd = int.tryParse(mx['round'].toString()) ?? 1;
      if (rnd < 50 && rnd > maxRound) maxRound = rnd;
      if (rnd == 99) hasThirdPlace = true;
      if (rnd == 98 || rnd == 97 || rnd == 50) hasAllPlaces = true;
    }

    // Placement mačų grandinė (legacy 50→51/52)
    if (r == 50 && loserId != null) {
      await _fillPlacementSlot(client, tId, stage, 51, winnerId);
      await _fillPlacementSlot(client, tId, stage, 52, loserId);
      return;
    }

    if (r >= 50) return; // 97/98/99 — galutiniai placement, ne advance

    if (r < maxRound) {
      final nextMatches = await client
          .from('matches')
          .select('id')
          .eq('tournament_id', tId)
          .eq('stage', stage)
          .eq('round', r + 1)
          .eq('match_num', nextM);
      if (nextMatches.isNotEmpty) {
        await _assignPlayerToSlotIfNeeded(
          client,
          nextMatches.first['id'].toString(),
          isP1,
          winnerId,
        );
      }
    }

    if (loserId == null || loserId.isEmpty) return;

    // SF pralaimėtojas → 3 vietos (99)
    if (r == maxRound - 1 && hasThirdPlace) {
      await _fillPlacementSlot(client, tId, stage, 99, loserId);
    }

    // QF pralaimėtojai → 5v (98) ir 7v (97)
    if (r == maxRound - 2 && hasAllPlaces) {
      final placementRound = (m % 2 == 1) ? 98 : 97;
      await _fillPlacementSlot(client, tId, stage, placementRound, loserId);
    }
  }

  /// Ar sužaisti visi mačai ir nebėra etapo, į kurį dar reikia perduoti.
  /// Piramidė pati nesibaigia: ją užbaigia organizatorius.
  static Future<bool> _isTournamentComplete(
    SupabaseClient client,
    String tournamentId,
  ) async {
    final matches = (await _fetchAll('matches', tournamentId))
        .where((m) => m['stage'] != 'ladder')
        .toList();
    final playable = matches
        .where((m) => m['player1_id'] != null && m['player2_id'] != null);
    if (playable.isEmpty ||
        playable.any((m) =>
            m['status'] != 'completed' && m['status'] != 'cancelled')) {
      return false;
    }

    final tournament = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .single();
    final config = tournament['stages_config'];
    final stages = config is List ? config.whereType<Map>() : const <Map>[];
    final ids = {for (final s in stages) s['id']};
    final started = {for (final m in matches) m['stage']};
    return !stages.any((s) =>
        ids.contains(s['advance_to']) && !started.contains(s['advance_to']));
  }

  /// Užtikrina bracket perkėlimą po serverio auto-complete (be Flutter).
  static Future<void> reconcileBracketAdvances(String tournamentId) async {
    final client = Supabase.instance.client;
    final matches = await client
        .from('matches')
        .select()
        .eq('tournament_id', tournamentId)
        .eq('status', 'completed')
        .not('winner_id', 'is', null)
        .limit(QueryLimits.tournamentMatches);

    for (final raw in matches) {
      final match = Map<String, dynamic>.from(raw as Map);
      await moveWinnerToNextRound(match, match['winner_id'].toString());
    }
  }

  // =========================================================================
  // AUTOMATINIS RP IR XP IŠDALINIMAS BEI TURNYRO UŽDARYMAS
  // =========================================================================

  /// Galutinės vietos pagal dabartinius rezultatus (nieko neįrašo).
  /// Nesužaisti mačai leidžiami — žr. [computePlacements].
  static Future<TournamentFinishPlan> planFinish(String tournamentId) async {
    final client = Supabase.instance.client;
    final tournament = await client
        .from('tournaments')
        .select()
        .eq('id', tournamentId)
        .single();
    final participants =
        await _fetchAll('tournament_participants', tournamentId);
    final matches = await _fetchAll('matches', tournamentId);

    final raw = tournament['stages_config'];
    return TournamentFinishPlan(
      tournament: Map<String, dynamic>.from(tournament),
      matches: matches,
      placements: computePlacements(
        stages: [
          for (final s in raw is List ? raw : [?raw])
            if (s is Map) Map<String, dynamic>.from(s),
        ],
        participants: participants,
        matches: matches,
      ),
    );
  }

  /// Visos eilutės puslapiais: grupėje iš 33 žaidėjų jau 528 mačai.
  static Future<List<Map<String, dynamic>>> _fetchAll(
    String table,
    String tournamentId,
  ) async {
    const page = 1000;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final part = await Supabase.instance.client
          .from(table)
          .select()
          .eq('tournament_id', tournamentId)
          .order('id')
          .range(rows.length, rows.length + page - 1);
      rows.addAll(part);
      if (part.length < page) return rows;
    }
  }

  /// Įrašo vietas ir uždaro turnyrą. RP skaičiuoja ir paskiria serveris,
  /// jis taip pat pažymi nesužaistus mačus „neįvyko“.
  static Future<void> distributePointsAndCloseTournament(
    String tournamentId, {
    List<TournamentPlacement>? placements,
  }) async {
    final list = placements ?? (await planFinish(tournamentId)).placements;
    final res = await Supabase.instance.client
        .rpc('finalize_tournament_results', params: {
      'p_tournament_id': tournamentId,
      'p_results': [
        for (final p in list)
          if (p.place != null)
            {
              'participant_id': p.participantId,
              'final_place': p.place,
              'group': p.group,
              'earned_xp': p.earnedXp,
            },
      ],
    });
    _throwUnlessSuccess(res);
  }

  /// Atšaukia turnyrą: niekas negauna vietų ir RP, dalyviai gauna pranešimą.
  static Future<void> cancelTournament(
    String tournamentId, {
    String? reason,
  }) async {
    final res = await Supabase.instance.client.rpc(
      'cancel_tournament',
      params: {'p_tournament_id': tournamentId, 'p_reason': reason},
    );
    _throwUnlessSuccess(res);
  }

  static void _throwUnlessSuccess(dynamic res) {
    if (res is Map && res['success'] == true) return;
    final error = res is Map ? res['error'] : null;
    throw Exception(switch (error) {
      'already_finished' => 'turnyras jau užbaigtas, taškai išdalinti',
      'cancelled' => 'turnyras jau atšauktas',
      'no_participants' => 'turnyre nėra dalyvių',
      'nothing_played' =>
        'nesužaistas nė vienas mačas — tokį turnyrą galima tik atšaukti',
      _ => error ?? 'nežinoma klaida',
    });
  }
}
