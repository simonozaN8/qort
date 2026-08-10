import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants/query_limits.dart';
import '../../core/utils/datetime_utils.dart';
import '../../core/utils/rp_calculator.dart';
import '../../core/services/user_sports_service.dart';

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

    List<dynamic> paddedParticipants = List.from(participants);
    int nextPowerOf2 = 2;
    while (nextPowerOf2 < paddedParticipants.length) {
      nextPowerOf2 *= 2;
    }
    while (paddedParticipants.length < nextPowerOf2) {
      paddedParticipants.add({'user_id': null, 'team_name': 'BYE'});
    }

    paddedParticipants.shuffle();
    List<Map<String, dynamic>> matchesToInsert = [];
    int matchNum = 1;
    int totalPlayers = paddedParticipants.length;
    int currentRoundMatches = totalPlayers ~/ 2;

    for (int i = 0; i < currentRoundMatches; i++) {
      String? p1 = paddedParticipants[i * 2]['user_id'];
      String? p2 = paddedParticipants[i * 2 + 1]['user_id'];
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
    if (playThird && totalPlayers >= 4) {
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

    if (playAll && totalPlayers >= 8) {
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
    bool needsAssigning = participants.any((p) => p['ladder_position'] == null);
    if (!needsAssigning) return;
    for (int i = 0; i < participants.length; i++) {
      await client
          .from('tournament_participants')
          .update({'ladder_position': i + 1})
          .eq('id', participants[i]['id']);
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

    if (tRes['stages_config'] != null) {
      stages = tRes['stages_config'] is List
          ? List.from(tRes['stages_config'])
          : [tRes['stages_config']];
      var currentStageConfig = stages.where((s) => s['id'] == stageId).toList();
      if (currentStageConfig.isNotEmpty) {
        var sConf = currentStageConfig.first;
        format = sConf['format'] ?? 'Round Robin (Grupės)';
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
    Set<String> activeUserIds = {};
    for (var m in matches) {
      if (m['player1_id'] != null) activeUserIds.add(m['player1_id']);
      if (m['player2_id'] != null) activeUserIds.add(m['player2_id']);
    }

    List<Map<String, dynamic>> qualified = [], eliminated = [];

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

    Map<String, Map<String, dynamic>> stats = {};
    for (var p in participants) {
      String? uid = p['user_id'];
      if (uid != null && activeUserIds.contains(uid)) {
        stats[uid] = {
          'user_id': uid,
          'name': p['team_name'] ?? 'Nežinomas',
          'group': 'A',
          'manual_rank': p['manual_rank'],
          'points': 0,
          'sets_won': 0,
          'sets_lost': 0,
          'h2h_points': 0,
          'h2h_sets_diff': 0,
        };
      }
    }

    for (var m in matches) {
      String gName = m['group_name'] ?? 'A';
      String? p1 = m['player1_id'], p2 = m['player2_id'];
      if (p1 != null && stats.containsKey(p1)) stats[p1]!['group'] = gName;
      if (p2 != null && stats.containsKey(p2)) stats[p2]!['group'] = gName;

      if (m['status'] == 'completed') {
        int s1 = int.tryParse(m['score_p1']?.toString() ?? '0') ?? 0;
        int s2 = int.tryParse(m['score_p2']?.toString() ?? '0') ?? 0;
        String? winner = m['winner_id'];

        if (p1 != null && stats.containsKey(p1)) {
          stats[p1]!['sets_won'] += s1;
          stats[p1]!['sets_lost'] += s2;
        }
        if (p2 != null && stats.containsKey(p2)) {
          stats[p2]!['sets_won'] += s2;
          stats[p2]!['sets_lost'] += s1;
        }

        if (winner == p1) {
          if (p1 != null && stats.containsKey(p1)) {
            stats[p1]!['points'] += winPts;
          }
          if (p2 != null && stats.containsKey(p2)) {
            stats[p2]!['points'] += lossPts;
          }
        } else if (winner == p2) {
          if (p2 != null && stats.containsKey(p2)) {
            stats[p2]!['points'] += winPts;
          }
          if (p1 != null && stats.containsKey(p1)) {
            stats[p1]!['points'] += lossPts;
          }
        } else {
          if (allowTies) {
            if (p1 != null && stats.containsKey(p1)) {
              stats[p1]!['points'] += tiePts;
            }
            if (p2 != null && stats.containsKey(p2)) {
              stats[p2]!['points'] += tiePts;
            }
          }
        }
      }
    }

    Map<String, List<Map<String, dynamic>>> groups = {};
    for (var p in stats.values) {
      String gName = p['group'];
      if (!groups.containsKey(gName)) groups[gName] = [];
      groups[gName]!.add(p);
    }

    groups.forEach((key, list) {
      Map<int, List<Map<String, dynamic>>> pointGroups = {};
      for (var p in list) {
        pointGroups.putIfAbsent(p['points'] as int, () => []).add(p);
      }

      for (var tiedPlayers in pointGroups.values) {
        if (tiedPlayers.length > 1) {
          List<String> tiedIds = tiedPlayers
              .map((p) => p['user_id'].toString())
              .toList();
          for (var m in matches) {
            if (m['status'] == 'completed') {
              String? p1 = m['player1_id'], p2 = m['player2_id'];
              if (p1 != null &&
                  p2 != null &&
                  tiedIds.contains(p1) &&
                  tiedIds.contains(p2)) {
                String? wId = m['winner_id'];
                int s1 = int.tryParse(m['score_p1']?.toString() ?? '0') ?? 0,
                    s2 = int.tryParse(m['score_p2']?.toString() ?? '0') ?? 0;
                stats[p1]!['h2h_sets_diff'] += (s1 - s2);
                stats[p2]!['h2h_sets_diff'] += (s2 - s1);
                if (wId == p1) {
                  stats[p1]!['h2h_points'] += winPts;
                } else if (wId == p2)
                  stats[p2]!['h2h_points'] += winPts;
                else if (allowTies) {
                  stats[p1]!['h2h_points'] += tiePts;
                  stats[p2]!['h2h_points'] += tiePts;
                }
              }
            }
          }
        }
      }

      list.sort((a, b) {
        if (a['manual_rank'] != null || b['manual_rank'] != null) {
          int mrA = a['manual_rank'] ?? 999, mrB = b['manual_rank'] ?? 999;
          if (mrA != mrB) return mrA.compareTo(mrB);
        }
        int ptA = a['points'] as int, ptB = b['points'] as int;
        if (ptB != ptA) return ptB.compareTo(ptA);
        int h2hA = a['h2h_points'] as int, h2hB = b['h2h_points'] as int;
        if (h2hA != h2hB) return h2hB.compareTo(h2hA);
        int h2hDiffA = a['h2h_sets_diff'] as int,
            h2hDiffB = b['h2h_sets_diff'] as int;
        if (h2hDiffA != h2hDiffB) return h2hDiffB.compareTo(h2hDiffA);
        int diffA = (a['sets_won'] as int) - (a['sets_lost'] as int),
            diffB = (b['sets_won'] as int) - (b['sets_lost'] as int);
        if (diffB != diffA) return diffB.compareTo(diffA);
        return (b['sets_won'] as int).compareTo(a['sets_won'] as int);
      });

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

  static Future<void> processInjuries(String tournamentId) async {
    // Sutrumpinta dėl vietos
  }

  static Future<void> revertLocalInjury(
    String tournamentId,
    String participantId,
    String userId,
  ) async {
    // Sutrumpinta dėl vietos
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

    final s1 = scoreP1 ?? int.tryParse(match['score_p1'].toString()) ?? 0;
    final s2 = scoreP2 ?? int.tryParse(match['score_p2'].toString()) ?? 0;
    final winnerId = _winnerFromScores(s1, s2, p1, p2);

    // GUARD 3: nugalėtojas
    if (winnerId == null || (winnerId != p1 && winnerId != p2)) {
      return {
        'success': false,
        'error': 'invalid_winner',
        'message': 'Nugalėtojas nėra šio mačo dalyvis / rezultatas netinkamas',
      };
    }

    // GUARD 4: ankstesnis etapas
    final stageCheck = await _validateStageOrder(match);
    if (stageCheck['valid'] != true) {
      return {
        'success': false,
        'error': 'previous_stage_incomplete',
        'message': stageCheck['message']?.toString() ??
            'Ankstesnis etapas dar nebaigtas',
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
      updatePayload['match_details'] = details;
    }

    await client.from('matches').update(updatePayload).eq('id', matchId);

    match['score_p1'] = s1;
    match['score_p2'] = s2;
    match['winner_id'] = winnerId;
    match['status'] = 'completed';

    await moveWinnerToNextRound(match, winnerId);

    final matchForPlaces = Map<String, dynamic>.from(match);
    if (updatePayload['match_details'] != null) {
      matchForPlaces['match_details'] = updatePayload['match_details'];
    }
    await _applyFinalPlacesFromMatch(client, matchForPlaces, winnerId);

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

  /// Ar mačo etapas gali būti žaidžiamas (ankstesni feed'inantys etapai baigti).
  static Future<Map<String, dynamic>> _validateStageOrder(
    Map<String, dynamic> match,
  ) async {
    final tournamentId = match['tournament_id']?.toString();
    final matchStage = match['stage']?.toString();
    if (tournamentId == null ||
        matchStage == null ||
        matchStage.isEmpty ||
        matchStage == 'null') {
      return {'valid': true};
    }

    final client = Supabase.instance.client;
    final tournament = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .maybeSingle();
    if (tournament == null) return {'valid': true};

    final stagesRaw = tournament['stages_config'];
    final stages = stagesRaw is List
        ? List<Map<String, dynamic>>.from(
            stagesRaw.map((e) => Map<String, dynamic>.from(e as Map)),
          )
        : <Map<String, dynamic>>[];
    if (stages.isEmpty) return {'valid': true};

    var currentStageIndex = -1;
    for (var i = 0; i < stages.length; i++) {
      if (stages[i]['id']?.toString() == matchStage) {
        currentStageIndex = i;
        break;
      }
    }
    if (currentStageIndex <= 0) return {'valid': true};

    for (var i = 0; i < currentStageIndex; i++) {
      final prevStage = stages[i];
      final prevId = prevStage['id']?.toString();
      if (prevId == null) continue;

      final advanceTo = prevStage['advance_to']?.toString();
      final dropTo = prevStage['drop_to']?.toString();
      final feedsIntoUs =
          advanceTo == matchStage || dropTo == matchStage;
      if (!feedsIntoUs) continue;

      final incomplete = await client
          .from('matches')
          .select('id')
          .eq('tournament_id', tournamentId)
          .eq('stage', prevId)
          .neq('status', 'completed')
          .limit(QueryLimits.tournamentMatches);
      final count = (incomplete as List).length;
      if (count > 0) {
        return {
          'valid': false,
          'message':
              'Ankstesnis etapas dar nebaigtas ($count mačų liko: ${prevStage['name'] ?? prevId})',
        };
      }
    }

    return {'valid': true};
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

  /// Priskiria final_place po finalo / placement mačo.
  static Future<void> _applyFinalPlacesFromMatch(
    SupabaseClient client,
    Map<String, dynamic> match,
    String winnerId,
  ) async {
    final tId = match['tournament_id']?.toString();
    final stageId = match['stage']?.toString();
    if (tId == null || stageId == null) return;

    final loserId = match['player1_id']?.toString() == winnerId
        ? match['player2_id']?.toString()
        : match['player1_id']?.toString();

    final r = int.tryParse(match['round']?.toString() ?? '') ?? 0;
    final rawDetails = match['match_details'];
    final details = rawDetails is Map
        ? Map<String, dynamic>.from(rawDetails)
        : <String, dynamic>{};

    int? winnerPlace;
    int? loserPlace;

    if (details['placement_match'] == true || r == 99 || r == 98 || r == 97) {
      final place = details['place'] is int
          ? details['place'] as int
          : (r == 99
              ? 3
              : r == 98
                  ? 5
                  : r == 97
                      ? 7
                      : int.tryParse(details['place']?.toString() ?? '') ?? 0);
      if (place > 0) {
        winnerPlace = place;
        loserPlace = place + 1;
      }
    } else if (r > 0 && r < 50) {
      final allMatches = await client
          .from('matches')
          .select('round')
          .eq('tournament_id', tId)
          .eq('stage', stageId);
      var maxRound = 1;
      for (final mx in allMatches) {
        final rnd = int.tryParse(mx['round'].toString()) ?? 1;
        if (rnd < 50 && rnd > maxRound) maxRound = rnd;
      }
      if (r == maxRound) {
        winnerPlace = 1;
        loserPlace = 2;
      }
    }

    if (winnerPlace == null) return;

    // Paguodos etapas → offset pagal playoff dydį
    final offset = await _consolationPlaceOffset(client, tId, stageId);
    final absWinner = winnerPlace + offset;
    final absLoser = loserPlace != null ? loserPlace + offset : null;

    await client
        .from('tournament_participants')
        .update({'final_place': absWinner})
        .eq('tournament_id', tId)
        .eq('user_id', winnerId);

    if (loserId != null && loserId.isNotEmpty && absLoser != null) {
      await client
          .from('tournament_participants')
          .update({'final_place': absLoser})
          .eq('tournament_id', tId)
          .eq('user_id', loserId);
    }
  }

  static Future<int> _consolationPlaceOffset(
    SupabaseClient client,
    String tournamentId,
    String stageId,
  ) async {
    final tRes = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .maybeSingle();
    if (tRes == null) return 0;

    final stages = <Map<String, dynamic>>[];
    final raw = tRes['stages_config'];
    if (raw is List) {
      for (final s in raw) {
        if (s is Map) stages.add(Map<String, dynamic>.from(s));
      }
    }
    Map<String, dynamic>? stage;
    for (final s in stages) {
      if (s['id']?.toString() == stageId) {
        stage = s;
        break;
      }
    }
    if (stage == null || !_isConsolationStage(stage)) return 0;

    final playoffIds = <String>{};
    for (final s in stages) {
      final id = s['id']?.toString();
      if (id == null) continue;
      if (_isPlayoffStage(s)) playoffIds.add(id);
    }
    if (playoffIds.isEmpty) return 0;

    final matches = await client
        .from('matches')
        .select('player1_id, player2_id, stage')
        .eq('tournament_id', tournamentId)
        .limit(QueryLimits.tournamentMatches);
    final players = <String>{};
    for (final m in matches) {
      if (!playoffIds.contains(m['stage']?.toString())) continue;
      final p1 = m['player1_id']?.toString();
      final p2 = m['player2_id']?.toString();
      if (p1 != null && p1.isNotEmpty) players.add(p1);
      if (p2 != null && p2.isNotEmpty) players.add(p2);
    }
    return players.isNotEmpty ? players.length : 0;
  }

  static Future<bool> _isTournamentComplete(
    SupabaseClient client,
    String tournamentId,
  ) async {
    final matches = await client
        .from('matches')
        .select('id, status, player1_id, player2_id')
        .eq('tournament_id', tournamentId)
        .limit(QueryLimits.tournamentMatches);

    var hasPlayable = false;
    for (final m in matches) {
      final p1 = m['player1_id']?.toString();
      final p2 = m['player2_id']?.toString();
      final both =
          p1 != null && p1.isNotEmpty && p2 != null && p2.isNotEmpty;
      if (!both) continue;
      hasPlayable = true;
      final status = m['status']?.toString() ?? '';
      if (status != 'completed' && status != 'cancelled') {
        return false;
      }
    }
    return hasPlayable;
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

  static bool _isConsolationStage(Map<String, dynamic> stage) {
    final hay =
        '${stage['format'] ?? ''} ${stage['name'] ?? ''}'.toLowerCase();
    return hay.contains('consolation') || hay.contains('paguod');
  }

  static bool _isPlayoffStage(Map<String, dynamic> stage) {
    if (_isConsolationStage(stage)) return false;
    final hay =
        '${stage['format'] ?? ''} ${stage['name'] ?? ''}'.toLowerCase();
    return hay.contains('elimination') ||
        hay.contains('atkrint') ||
        hay.contains('playoff') ||
        hay.contains('final');
  }

  /// Paguodos vietą perkelia į bendrą turnyro kontekstą.
  static int getOverallPlace({
    required int finalPlace,
    required String? stageId,
    required List<Map<String, dynamic>> stages,
    required int totalParticipants,
    required int playoffSize,
  }) {
    if (finalPlace <= 0) return totalParticipants;
    Map<String, dynamic>? stage;
    for (final s in stages) {
      if (s['id']?.toString() == stageId) {
        stage = s;
        break;
      }
    }
    if (stage == null || !_isConsolationStage(stage)) return finalPlace;
    final offset = playoffSize > 0
        ? playoffSize
        : (totalParticipants / 2).ceil();
    return offset + finalPlace;
  }

  static Future<void> distributePointsAndCloseTournament(
    String tournamentId,
  ) async {
    final client = Supabase.instance.client;

    try {
      final tRes = await client
          .from('tournaments')
          .select()
          .eq('id', tournamentId)
          .single();
      if (tRes['status'] == 'finished' || tRes['status'] == 'completed') {
        throw Exception("Šis turnyras jau yra baigtas ir taškai išdalinti.");
      }

      String sportName = tRes['sport'] ?? 'Tenisas';

      final matches = await client
          .from('matches')
          .select()
          .eq('tournament_id', tournamentId)
          .limit(QueryLimits.tournamentMatches);
      final participants = await client
          .from('tournament_participants')
          .select()
          .eq('tournament_id', tournamentId)
          .limit(QueryLimits.tournamentParticipants);

      if (participants.isEmpty) {
        throw Exception("Nėra dalyvių, kam dalinti taškus.");
      }

      final totalParticipants = participants.length;
      final storedRp =
          int.tryParse(tRes['rp_value']?.toString() ?? '0') ?? 0;
      final pool = RpCalculator.resolvePool(
        storedRpValue: storedRp,
        participantCount: totalParticipants,
      );

      final stagesRaw = tRes['stages_config'];
      final stages = <Map<String, dynamic>>[];
      if (stagesRaw is List) {
        for (final s in stagesRaw) {
          if (s is Map) stages.add(Map<String, dynamic>.from(s));
        }
      } else if (stagesRaw is Map) {
        stages.add(Map<String, dynamic>.from(stagesRaw));
      }

      final consolationIds = <String>{};
      final playoffIds = <String>{};
      for (final s in stages) {
        final id = s['id']?.toString();
        if (id == null) continue;
        if (_isConsolationStage(s)) {
          consolationIds.add(id);
        } else if (_isPlayoffStage(s)) {
          playoffIds.add(id);
        }
      }

      final playoffPlayers = <String>{};
      for (final m in matches) {
        final stageId = m['stage']?.toString();
        if (stageId == null || !playoffIds.contains(stageId)) continue;
        final p1 = m['player1_id']?.toString();
        final p2 = m['player2_id']?.toString();
        if (p1 != null && p1.isNotEmpty) playoffPlayers.add(p1);
        if (p2 != null && p2.isNotEmpty) playoffPlayers.add(p2);
      }
      final playoffSize = playoffPlayers.isNotEmpty
          ? playoffPlayers.length
          : (totalParticipants / 2).ceil();

      Map<String, Map<String, dynamic>> playerStats = {};
      for (var p in participants) {
        String uid = p['user_id'] ?? '';
        if (uid.isNotEmpty) {
          final existingPlace =
              int.tryParse(p['final_place']?.toString() ?? '') ?? 0;
          final locked = existingPlace > 0;
          playerStats[uid] = {
            'user_id': uid,
            'participant_id': p['id'],
            'matches_won': 0,
            'matches_played': 0,
            'highest_round': 0,
            'exact_place': locked ? existingPlace : 999,
            'place_locked': locked,
            'place_stage_id': null,
            'in_consolation': false,
          };
        }
      }

      int maxRoundPlayoff = 0;
      Map<String, dynamic>? finalMatch;
      Map<String, dynamic>? thirdPlaceMatch;
      int maxConsolRound = 0;
      Map<String, dynamic>? consolFinal;

      for (var m in matches) {
        if (m['status'] == 'completed') {
          String? wId = m['winner_id']?.toString();
          String? p1 = m['player1_id']?.toString();
          String? p2 = m['player2_id']?.toString();
          int r = int.tryParse(m['round'].toString()) ?? 1;
          final stageId = m['stage']?.toString();
          final isConsol =
              stageId != null && consolationIds.contains(stageId);

          if (p1 != null && playerStats.containsKey(p1) && isConsol) {
            playerStats[p1]!['in_consolation'] = true;
          }
          if (p2 != null && playerStats.containsKey(p2) && isConsol) {
            playerStats[p2]!['in_consolation'] = true;
          }

          bool isBye =
              m['match_details'] != null &&
              m['match_details'] is Map &&
              m['match_details']['score_str'] == 'BYE';

          if (!isBye) {
            if (p1 != null && playerStats.containsKey(p1)) {
              playerStats[p1]!['matches_played'] += 1;
            }
            if (p2 != null && playerStats.containsKey(p2)) {
              playerStats[p2]!['matches_played'] += 1;
            }
          }

          if (wId != null && playerStats.containsKey(wId)) {
            playerStats[wId]!['matches_won'] += 1;
          }

          if (isConsol) {
            if (r < 50 && r > maxConsolRound) {
              maxConsolRound = r;
              consolFinal = m;
            }
          } else {
            if (r < 50 && r > maxRoundPlayoff) {
              maxRoundPlayoff = r;
              finalMatch = m;
            }
            if (r == 99) thirdPlaceMatch = m;

            if (r < 50) {
              if (p1 != null &&
                  playerStats.containsKey(p1) &&
                  r > playerStats[p1]!['highest_round']) {
                playerStats[p1]!['highest_round'] = r;
              }
              if (p2 != null &&
                  playerStats.containsKey(p2) &&
                  r > playerStats[p2]!['highest_round']) {
                playerStats[p2]!['highest_round'] = r;
              }
            }
          }
        }
      }

      void setPlace(String? uid, int place, String? stageId) {
        if (uid == null || !playerStats.containsKey(uid)) return;
        if (playerStats[uid]!['place_locked'] == true) return;
        final current = playerStats[uid]!['exact_place'] as int;
        if (place < current) {
          playerStats[uid]!['exact_place'] = place;
          playerStats[uid]!['place_stage_id'] = stageId;
        }
      }

      if (finalMatch != null &&
          finalMatch['status'] == 'completed' &&
          finalMatch['winner_id'] != null) {
        String wId = finalMatch['winner_id'].toString();
        String? lId = finalMatch['player1_id']?.toString() == wId
            ? finalMatch['player2_id']?.toString()
            : finalMatch['player1_id']?.toString();
        final stageId = finalMatch['stage']?.toString();
        setPlace(wId, 1, stageId);
        setPlace(lId, 2, stageId);
      }

      if (thirdPlaceMatch != null &&
          thirdPlaceMatch['status'] == 'completed' &&
          thirdPlaceMatch['winner_id'] != null) {
        String wId = thirdPlaceMatch['winner_id'].toString();
        String? lId = thirdPlaceMatch['player1_id']?.toString() == wId
            ? thirdPlaceMatch['player2_id']?.toString()
            : thirdPlaceMatch['player1_id']?.toString();
        final stageId = thirdPlaceMatch['stage']?.toString();
        setPlace(wId, 3, stageId);
        setPlace(lId, 4, stageId);
      }

      // Paguodos finalas → vietos 1/2 paguodoje (vėliau + playoffSize)
      if (consolFinal != null &&
          consolFinal['winner_id'] != null) {
        String wId = consolFinal['winner_id'].toString();
        String? lId = consolFinal['player1_id']?.toString() == wId
            ? consolFinal['player2_id']?.toString()
            : consolFinal['player1_id']?.toString();
        final stageId = consolFinal['stage']?.toString();
        if (playerStats[wId]?['exact_place'] == 999) {
          setPlace(wId, 1, stageId);
          playerStats[wId]!['in_consolation'] = true;
        }
        if (lId != null && playerStats[lId]?['exact_place'] == 999) {
          setPlace(lId, 2, stageId);
          playerStats[lId]!['in_consolation'] = true;
        }
      }

      for (String uid in playerStats.keys) {
        int place = playerStats[uid]!['exact_place'] as int;
        int highestRound = playerStats[uid]!['highest_round'] as int;
        int matchesWon = playerStats[uid]!['matches_won'] as int;
        int matchesPlayed = playerStats[uid]!['matches_played'] as int;
        final inConsolation = playerStats[uid]!['in_consolation'] == true;
        final placeStageId =
            playerStats[uid]!['place_stage_id']?.toString();

        // Apytikslė vieta pagal pasiektą raundą (jei nėra exact)
        if (place >= 999) {
          if (highestRound > 0 && maxRoundPlayoff > 0) {
            final roundsFromFinal = maxRoundPlayoff - highestRound;
            place = (1 << (roundsFromFinal + 1)) + 1;
            if (place > totalParticipants) place = totalParticipants;
          } else if (inConsolation) {
            place = 1; // vėliau offset
          } else {
            place = totalParticipants;
          }
        }

        final overallPlace = playerStats[uid]!['place_locked'] == true
            ? place
            : getOverallPlace(
                finalPlace: place,
                stageId: placeStageId ??
                    (inConsolation && consolationIds.isNotEmpty
                        ? consolationIds.first
                        : null),
                stages: stages,
                totalParticipants: totalParticipants,
                playoffSize: playoffSize,
              );

        final earnedXp = (matchesWon * 25) +
            ((matchesPlayed - matchesWon).clamp(0, matchesPlayed) * 10);

        final earnedRp = RpCalculator.rpForPlace(overallPlace, pool);

        await client
            .from('tournament_participants')
            .update({
              'earned_rp': earnedRp,
              'earned_xp': earnedXp,
              'final_place': overallPlace,
            })
            .eq('id', playerStats[uid]!['participant_id']);

        await UserSportsService.awardRp(
          userId: uid,
          sportName: sportName,
          earnedRp: earnedRp,
          eventName: tRes['name']?.toString() ?? 'Turnyras',
        );
      }

      await client
          .from('tournaments')
          .update({
            'status': 'finished',
            'finished_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', tournamentId);
    } catch (e) {
      debugPrint("Klaida uždarant turnyrą: $e");
      rethrow;
    }
  }
}
