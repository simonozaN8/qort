import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/datetime_utils.dart';
import 'match_plan.dart';
import 'rotation/rotation.dart';
import 'rotation/rotation_service.dart';
import 'tournament_draw.dart';
import 'tournament_placement.dart';
import 'tournament_swiss.dart';

class TournamentEngine {
  /// Sudaro pradinius mačus be peržiūros.
  static Future<void> generateTournamentMatches(String tournamentId) async =>
      commitPlan(await planMatches(tournamentId));

  /// Paruošia pradinių etapų mačus, nieko neįrašydama.
  static Future<MatchPlan> planMatches(String tournamentId) async {
    final tournament = await Supabase.instance.client
        .from('tournaments')
        .select()
        .eq('id', tournamentId)
        .single();
    final (participants, matches) = await (
      _fetchAll('tournament_participants', tournamentId),
      _fetchAll('matches', tournamentId),
    ).wait;
    final stages = _stageList(tournament['stages_config']);
    final rotation = await _rotation(tournamentId, stages);
    final fingerprint = _fingerprint(
      tournament['stages_config'],
      matches,
      participants,
      rotation,
    );
    if (stages.isEmpty || participants.length < 2) {
      return MatchPlan(
        tournamentId: tournamentId,
        draws: const [],
        fingerprint: fingerprint,
        tooSmall: [for (final s in stages) '${s['name'] ?? s['id']}'],
      );
    }

    // Etapai, kurie laukia dalyvių iš kitų, pradinių burtų neturi.
    final targets = {for (final s in stages) ..._targetsOf(s)};
    final oneDivision = hasOneDivision(stages, tournament['divisions']);
    final draws = <StageDraw>[];
    final tooSmall = <String>[];
    for (final stage in stages) {
      if (targets.contains(stage['id'])) continue;
      final division = stage['division'] ?? 'Visi';
      final own = [
        for (final p in participants)
          if (division == 'Visi' ||
              p['division'] == division ||
              (oneDivision && !_hasDivision(p)))
            p,
      ];
      final format = (stage['format'] ?? 'Round Robin (Grupės)').toString();
      if (own.length < 2) {
        tooSmall.add('${stage['name'] ?? stage['id']}');
      } else if (isLadderFormat(format)) {
        draws.add(StageDraw(stage, const [], ladder: _ladderOrder(own)));
      } else if (isRotatingFormat(format)) {
        final players = {
          for (final p in own)
            if (p['user_id'] != null && p['is_injured'] != true)
              p['user_id'].toString(),
        }.toList();
        players.length < 4
            ? tooSmall.add('${stage['name'] ?? stage['id']} (reikia bent 4)')
            : draws.add(StageDraw(stage, const [], rotating: players));
      } else if (isRoundRobinFormat(format) ||
          format.contains('Elimination') ||
          format.contains('Atkrintamosios') ||
          format.contains('Kvalifikacija') ||
          format.contains('Paguodos')) {
        draws.add(_drawStage(tournamentId, stage, [
          for (final p in own)
            if (p['user_id'] != null) p['user_id'].toString(),
        ]));
      }
    }
    return MatchPlan(
      tournamentId: tournamentId,
      draws: draws,
      replaced: matches,
      rotation: rotation,
      tooSmall: tooSmall,
      fingerprint: fingerprint,
      stagesConfig: stages.any((s) => s['entrants'] != null)
          ? [for (final s in stages) {...s}..remove('entrants')]
          : null,
    );
  }

  /// Įrašo planą. [MatchPlanOutdated] — nuo peržiūros kas nors pasikeitė,
  /// todėl nieko neįrašyta.
  static Future<void> commitPlan(MatchPlan plan) async {
    final client = Supabase.instance.client;
    final id = plan.tournamentId;
    final source = plan.sourceStageId;
    final tournament = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', id)
        .single();
    final config = tournament['stages_config'];
    final matches = await _fetchAll('matches', id);
    final current = source == null
        ? _fingerprint(
            config,
            matches,
            await _fetchAll('tournament_participants', id),
            await _rotation(id, _stageList(config)),
          )
        : _fingerprint(config, _handoverMatches(source, config, matches));
    if (current != plan.fingerprint) throw const MatchPlanOutdated();

    if (plan.stagesConfig != null) {
      final saved = await client
          .from('tournaments')
          .update({'stages_config': plan.stagesConfig})
          .eq('id', id)
          .select('id');
      if (saved.isEmpty) {
        throw Exception('mačus sudaryti gali tik organizatorius');
      }
    }
    if (source == null) {
      if (plan.draws.isEmpty && plan.tooSmall.isEmpty) return;
      if (plan.replaced.isNotEmpty) {
        await client.from('matches').delete().eq('tournament_id', id);
      }
    }
    for (final draw in plan.draws) {
      if (source != null) {
        await client
            .from('matches')
            .delete()
            .eq('tournament_id', id)
            .eq('stage', draw.stage['id'] as String);
      }
      if (draw.rows.isNotEmpty) {
        await client.from('matches').insert(draw.rows);
      }
      if (draw.rotating.isNotEmpty) {
        final stage = draw.stage['id'].toString();
        await const RotationService().start(
          id,
          stage,
          replace: plan.rotation.any((s) => s.id == stage),
        );
      }
      for (final p in draw.ladder.where((p) => p.isNew)) {
        await client
            .from('tournament_participants')
            .update({'ladder_position': p.position}).eq('id', p.participantId);
      }
    }
  }

  static Future<List<RotationStage>> _rotation(
    String tournamentId,
    List<Map> stages,
  ) async =>
      hasRotation(stages)
          ? await const RotationService().state(tournamentId)
          : const [];

  static List<Map> _stageList(dynamic config) => [
        for (final s in config is List ? config : [?config])
          if (s is Map) s,
      ];

  static String _fingerprint(
    dynamic config,
    List<Map<String, dynamic>> matches, [
    List<Map<String, dynamic>> participants = const [],
    List<RotationStage> rotation = const [],
  ]) =>
      jsonEncode([
        config,
        for (final s in rotation)
          for (final m in s.meetings) [m.id, m.status, m.json['games']],
        for (final m in matches)
          [
            for (final key in const [
              'id', 'stage', 'status', 'player1_id', 'player2_id', //
              'winner_id', 'score_p1', 'score_p2',
            ])
              '${m[key]}',
          ],
        for (final p in participants)
          [
            p['id'], p['user_id'], p['division'], p['ladder_position'], //
            p['is_injured'],
          ],
      ]);

  /// Mačai, nuo kurių priklauso [sourceStageId] dalyvių perdavimas.
  static List<Map<String, dynamic>> _handoverMatches(
    String sourceStageId,
    dynamic config,
    List<Map<String, dynamic>> matches,
  ) {
    final stages = _stageList(config);
    final related = <dynamic>{sourceStageId};
    for (final s in stages) {
      if (s['id'] != sourceStageId) continue;
      for (final target in _targetsOf(s)) {
        related.add(target);
        related.addAll(_feedersOf(target, stages).map((f) => f['id']));
      }
    }
    return [
      for (final m in matches)
        if (related.contains(m['stage'])) m,
    ];
  }

  static bool _hasDivision(dynamic p) =>
      (p['division']?.toString() ?? '').isNotEmpty;

  /// Kai divizionas vienas, jam priklauso ir dalyviai be nurodyto diviziono.
  static bool hasOneDivision(List stages, dynamic divisions) =>
      (divisions is! List || divisions.length < 2) &&
      {for (final s in stages) s['division'] ?? 'Visi'}.length < 2;

  /// Dalyviai, kurie mačų negautų, nes jų divizionas nenurodytas arba tokio
  /// turnyre nėra.
  static List<Map<String, dynamic>> withoutDivision(
    List<Map<String, dynamic>> participants, {
    required List stages,
    required List<String> divisions,
  }) {
    if (stages.any((s) => (s['division'] ?? 'Visi') == 'Visi')) return const [];
    final one = hasOneDivision(stages, divisions);
    return [
      for (final p in participants)
        if (_hasDivision(p) ? !divisions.contains(p['division']) : !one) p,
    ];
  }

  /// Kiek grupių sudaroma: kiekvienoje turi būti bent du žaidėjai.
  static int groupCountFor(int players, int configured) =>
      configured.clamp(1, players < 4 ? 1 : players ~/ 2);

  /// Etapo mačai pagal jo formatą, nieko neįrašant.
  static StageDraw _drawStage(
    String tournamentId,
    Map stage,
    List<String> players, {
    List<DrawSeed>? seeds,
    Set<String> played = const {},
  }) {
    final format = stage['format']?.toString();
    // Be formato — grupės.
    if (format == null || isRoundRobinFormat(format)) {
      return StageDraw(
        stage,
        _groupRows(
          tournamentId,
          stage['id'].toString(),
          players,
          groupCountFor(
            players.length,
            int.tryParse('${stage['group_count']}') ?? 2,
          ),
          swiss: isSwissFormat(format),
        ),
      );
    }
    return StageDraw(
      stage,
      _eliminationRows(
        tournamentId,
        stage,
        seeds ?? [for (final id in players) DrawSeed(id)],
        played: played,
      ),
    );
  }

  static List<Map<String, dynamic>> _groupRows(
    String tournamentId,
    String stageId,
    List<String> players,
    int totalGroups, {
    required bool swiss,
  }) {
    final shuffled = [...players]..shuffle();
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    final rows = <Map<String, dynamic>>[];
    for (var g = 0; g < totalGroups; g++) {
      final groupName = 'Grupė ${alphabet[g]}';
      final group = [
        for (var i = g; i < shuffled.length; i += totalGroups) shuffled[i],
      ];
      if (swiss) {
        rows.addAll(_swissRoundRows(
          tournamentId: tournamentId,
          stageId: stageId,
          groupName: groupName,
          round: 1,
          pairs: swissPairs(group, played: const {}, hadBye: const {}),
        ));
        continue;
      }
      for (var i = 0; i < group.length; i++) {
        for (var j = i + 1; j < group.length; j++) {
          rows.add({
            'tournament_id': tournamentId,
            'stage': stageId,
            'group_name': groupName,
            'round': 1,
            'player1_id': group[i],
            'player2_id': group[j],
            'status': 'pending',
            'score_p1': 0,
            'score_p2': 0,
            'created_at': DateTime.now().toIso8601String(),
          });
        }
      }
    }
    return rows;
  }

  static bool isLadderFormat(String? format) =>
      (format ?? '').contains('Ladder') || (format ?? '').contains('Piramidė');

  static bool isSwissFormat(String? format) =>
      (format ?? '').contains('Swiss');

  static List<Map<String, dynamic>> _swissRoundRows({
    required String tournamentId,
    required String stageId,
    required String groupName,
    required int round,
    required List<(String, String?)> pairs,
  }) =>
      [
        for (final (i, (p1, p2)) in pairs.indexed)
          {
            // Tas pats ratas visada gauna tuos pačius id, todėl dviem
            // įrenginiams sudarant jį vienu metu antrasis atmetamas.
            'id': const Uuid().v5(
              Namespace.url.value,
              'qort-swiss/$tournamentId/$stageId/$groupName/$round/$i',
            ),
            'tournament_id': tournamentId,
            'stage': stageId,
            'group_name': groupName,
            'round': round,
            'match_num': i + 1,
            'player1_id': p1,
            'player2_id': p2,
            'status': p2 == null ? 'completed' : 'pending',
            'winner_id': p2 == null ? p1 : null,
            'score_p1': 0,
            'score_p2': 0,
            'match_details': p2 == null ? {'score_str': 'BYE'} : null,
            'created_at': DateTime.now().toIso8601String(),
          },
      ];

  /// Šveicariško etapo grupės, kuriose dar liko ratų.
  static List<SwissGroup> swissGroupsWithRoundsLeft(
    Map stage,
    List<Map<String, dynamic>> matches,
    List<Map<String, dynamic>> participants,
  ) {
    if (!isSwissFormat(stage['format']?.toString())) return const [];
    final byGroup = <String, List<Map<String, dynamic>>>{};
    for (final m in matches) {
      if (m['stage'] != stage['id'] || m['group_name'] == null) continue;
      byGroup.putIfAbsent(m['group_name'].toString(), () => []).add(m);
    }
    final out = {
      for (final p in participants)
        if (p['is_injured'] == true) p['user_id'],
    };
    final result = <SwissGroup>[];
    byGroup.forEach((name, own) {
      final ranked = [
        for (final p in groupStandings(
          matches: own,
          participants: participants,
          winPts: int.tryParse('${stage['points_for_win']}') ?? 3,
          tiePts: int.tryParse('${stage['points_for_tie']}') ?? 1,
          lossPts: int.tryParse('${stage['points_for_loss']}') ?? 0,
          allowTies: stage['allow_ties'] == true,
        ).values.expand((list) => list))
          if (!out.contains(p['user_id'])) p['user_id'].toString(),
      ];
      final everyone = {
        for (final m in own) ...[?m['player1_id'], ?m['player2_id']],
      };
      final group = SwissGroup(
        name: name,
        round: own.map(_round).reduce((a, b) => a > b ? a : b),
        total: swissRounds(everyone.length, stage['swiss_rounds']),
        ranked: ranked,
        matches: own,
      );
      if (group.round < group.total && ranked.length >= 2) result.add(group);
    });
    return result;
  }

  /// Sudaro kitą šveicariškos sistemos ratą grupėse, kurių dabartinis ratas
  /// baigtas. [forceStageId] — organizatorius nelaukia nesužaistų mačų.
  ///
  /// Mačus kurti gali tik organizatorius: žaidėjui užbaigus rato paskutinį
  /// mačą kitas ratas susidaro organizatoriui atidarius turnyrą.
  static Future<bool> advanceSwissRounds(
    String tournamentId, {
    String? forceStageId,
  }) async {
    final client = Supabase.instance.client;
    final tournament = await client
        .from('tournaments')
        .select()
        .eq('id', tournamentId)
        .maybeSingle();
    final config = tournament?['stages_config'];
    final stages = config is List ? config.whereType<Map>().toList() : <Map>[];
    final swiss = stages.where((s) =>
        isSwissFormat(s['format']?.toString()) &&
        (forceStageId == null || s['id'] == forceStageId));
    if (tournament == null ||
        tournament['finished_at'] != null ||
        tournament['status'] == 'cancelled' ||
        swiss.isEmpty) {
      return false;
    }

    final matches = await _fetchAll('matches', tournamentId);
    final participants =
        await _fetchAll('tournament_participants', tournamentId);
    final rows = <Map<String, dynamic>>[];
    for (final stage in swiss) {
      final forced = forceStageId != null;
      if (!forced && alreadyPassedOn(stage, stages, matches)) continue;
      final groups = swissGroupsWithRoundsLeft(stage, matches, participants);
      if (groups.isEmpty) continue;
      final first =
          groups.map((g) => g.round).reduce((a, b) => a < b ? a : b);
      for (final group in groups) {
        // Spaudžiant mygtuką atsilikusios grupės pasiveja kitas.
        if (forced ? group.round != first : group.unfinished > 0) continue;
        rows.addAll(_swissRoundRows(
          tournamentId: tournamentId,
          stageId: stage['id'].toString(),
          groupName: group.name,
          round: group.round + 1,
          pairs: swissPairs(
            group.ranked,
            played: {
              for (final m in group.matches)
                if (m['player1_id'] != null && m['player2_id'] != null)
                  swissPairKey(
                    m['player1_id'].toString(),
                    m['player2_id'].toString(),
                  ),
            },
            hadBye: {
              for (final m in group.matches)
                if (isByeMatch(m)) m['player1_id'].toString(),
            },
          ),
        ));
      }
    }
    if (rows.isEmpty) return false;
    try {
      await client.from('matches').insert(rows);
      return true;
    } on PostgrestException catch (e) {
      // 42501 — žaidėjas, ne organizatorius; 23505 — ratas jau sudarytas.
      if (e.code == '42501' || e.code == '23505') return false;
      rethrow;
    }
  }

  static Iterable<String> _targetsOf(Map stage) => {
        for (final link in ['advance_to', 'drop_to'])
          if (!const {null, '', 'none', 'later'}.contains(stage[link]))
            stage[link].toString(),
      };

  static List<Map> _feedersOf(String stageId, List stages) => [
        for (final s in stages)
          if (s is Map && _targetsOf(s).contains(stageId)) s,
      ];

  /// Ar etapo dalyviai jau perduoti toliau. Kai į tą patį etapą veda keli,
  /// žiūrima, ar savo dalyvius perdavė būtent [stage].
  static bool alreadyPassedOn(
    Map stage,
    List stages,
    List<Map<String, dynamic>> matches,
  ) =>
      _targetsOf(stage).any((id) {
        if (_feedersOf(id, stages).length < 2) {
          return matches.any((m) => m['stage'] == id);
        }
        final target = stages.whereType<Map>().where((s) => s['id'] == id);
        final entrants = target.isEmpty ? null : target.first['entrants'];
        return entrants is Map && entrants.containsKey(stage['id']);
      });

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
    final alreadyIn = opponents.remove(userId);

    if (opponents.isEmpty) {
      throw Exception(
        'Grupėje nėra kitų žaidėjų — negalima sugeneruoti mačų.',
      );
    }

    final tournament = await client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .single();
    final config = tournament['stages_config'];
    final stage = (config is List ? config : const [])
        .whereType<Map>()
        .where((s) => s['id'] == stageId)
        .firstOrNull;
    if (stage != null && isSwissFormat(stage['format']?.toString())) {
      if (alreadyIn) return 0;
      return _addToSwissGroup(client, stage, existing, opponents.length, userId);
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

  /// Vėluojantis gauna laisvą varžovą, o jei tokio nėra — žaidžia nuo kito
  /// rato (į grupę įtraukiamas neįvykusiu maču be varžovo).
  static Future<int> _addToSwissGroup(
    SupabaseClient client,
    Map stage,
    List<Map<String, dynamic>> existing,
    int others,
    String userId,
  ) async {
    final round = existing.map(_round).reduce((a, b) => a > b ? a : b);
    final current = existing.where((m) => _round(m) == round);
    final bye = current.where(isByeMatch).firstOrNull;
    if (bye != null) {
      await client.from('matches').update({
        'player2_id': userId,
        'status': 'pending',
        'winner_id': null,
        'match_details': null,
      }).eq('id', bye['id'] as String);
      return 1;
    }
    if (round >= swissRounds(others + 1, stage['swiss_rounds'])) {
      throw Exception('jau vyksta paskutinis ratas, prisijungti nebegalima');
    }
    await client.from('matches').insert({
      'tournament_id': existing.first['tournament_id'],
      'stage': stage['id'],
      'group_name': existing.first['group_name'],
      'round': round,
      'match_num': current.length + 1,
      'player1_id': userId,
      'status': 'cancelled',
      'score_p1': 0,
      'score_p2': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
    return 0;
  }

  static List<Map<String, dynamic>> _eliminationRows(
    String tournamentId,
    Map stage,
    List<DrawSeed> participants, {
    Set<String> played = const {},
  }) {
    if (participants.isEmpty) return const [];
    final created = DateTime.now().toIso8601String();
    Map<String, dynamic> row(
      int round,
      int matchNum, {
      String? p1,
      String? p2,
      Map<String, dynamic>? details,
    }) {
      final bye = p1 != null && p2 == null && round == 1;
      return {
        'tournament_id': tournamentId,
        'stage': stage['id'],
        'round': round,
        'match_num': matchNum,
        'player1_id': p1,
        'player2_id': p2,
        'status': bye ? 'completed' : 'pending',
        'winner_id': bye ? p1 : null,
        'created_at': created,
        'match_details': bye ? {'score_str': 'BYE'} : details,
      };
    }

    if ('${stage['format']}'.contains('Kvalifikacija')) {
      final pairs = drawPairs(
        participants,
        (participants.length + 1) ~/ 2,
        played: played,
      );
      return [
        for (final (i, (p1, p2)) in pairs.indexed)
          row(1, i + 1, p1: p1, p2: p2),
      ];
    }

    // Kiekvienoje poroje bent vienas žaidėjas: dviejų laisvų (BYE) pora
    // neturėtų laimėtojo, ir medis užstrigtų.
    var size = 2;
    while (size < participants.length) {
      size *= 2;
    }
    final pairs = drawPairs(participants, size ~/ 2, played: played);
    final rows = [
      for (final (i, (p1, p2)) in pairs.indexed) row(1, i + 1, p1: p1, p2: p2),
    ];
    var round = 2;
    for (var count = pairs.length ~/ 2; count > 0; count ~/= 2) {
      for (var i = 0; i < count; i++) {
        // Gavę laisvą ratą iškart stovi antrame.
        String? free(int pair) => round == 2 && pairs[pair].$2 == null
            ? pairs[pair].$1
            : null;
        rows.add(row(round, i + 1, p1: free(2 * i), p2: free(2 * i + 1)));
      }
      round++;
    }

    // Vietų mačai: 99 = 3v, 98 = 5v, 97 = 7v (pralaimėtojai užpildomi vėliau).
    // Skaičiuojami tikri dalyviai: su BYE vietų mačui pritrūktų varžovo.
    final places = stage['playoff_places']?.toString() ?? '';
    final playAll = places.contains('Visas');
    for (final (number, place, players) in [
      if (playAll || places == 'Dėl 3 vietos') (99, 3, 4),
      if (playAll) ...[(98, 5, 8), (97, 7, 8)],
    ]) {
      if (participants.length < players) continue;
      rows.add(row(number, 1, details: {
        'placement_match': true,
        'place': place,
        'label': 'Dėl $place vietos',
      }));
    }
    return rows;
  }

  /// Jau užimtos vietos nekeičiamos, vėliau prisijungę stoja į galą.
  static List<
      ({
        String participantId,
        String userId,
        int position,
        bool isNew
      })> _ladderOrder(List<Map<String, dynamic>> participants) {
    int? own(Map p) => int.tryParse('${p['ladder_position']}');
    var last = participants.fold(0, (n, p) => max(n, own(p) ?? 0));
    return [
      for (final p in participants)
        (
          participantId: p['id'].toString(),
          userId: p['user_id'].toString(),
          position: own(p) ?? ++last,
          isNew: own(p) == null,
        ),
    ]..sort((a, b) => a.position.compareTo(b.position));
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

    final matches = (await _fetchAll('matches', tournamentId))
        .where((m) => m['stage'] == stageId)
        .toList();
    final participants =
        await _fetchAll('tournament_participants', tournamentId);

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
      // Iškrito bent kartą pralaimėję. Vietų mačai (50+) to nekeičia.
      final won = <dynamic>{}, lost = <dynamic>{};
      for (final m in matches) {
        final winner = m['winner_id'];
        if (m['status'] != 'completed' || winner == null || _round(m) >= 50) {
          continue;
        }
        won.add(winner);
        lost.add(winner == m['player1_id'] ? m['player2_id'] : m['player1_id']);
      }
      for (final id in {...won, ...lost}) {
        final p = participants.where((p) => p['user_id'] == id).firstOrNull;
        if (p == null) continue;
        (lost.contains(id) ? eliminated : qualified).add({
          'user_id': id,
          'name': p['team_name'] ?? 'Nežinomas',
        });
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

  static Future<HandoverData> loadHandover(
    String tournamentId,
    String stageId,
  ) async {
    final (result, matches, participants) = await (
      calculatePlayoffQualifiers(tournamentId, stageId),
      _fetchAll('matches', tournamentId),
      _fetchAll('tournament_participants', tournamentId),
    ).wait;
    List<Map<String, dynamic>> list(String key) =>
        [for (final p in result[key] as List) {...p as Map<String, dynamic>}];
    return HandoverData(
      qualified: list('qualified'),
      eliminated: list('eliminated'),
      matches: [
        for (final m in matches)
          if (m['stage'] == stageId) m,
      ],
      participants: participants,
    );
  }

  /// Perduoda etapo dalyvius toliau be peržiūros. Grąžina etapų, kurių dar
  /// laukiama, pavadinimus.
  static Future<List<String>> transitionToPlayoffs(
    String tournamentId,
    String sourceStageId,
    List<dynamic> finalQualifiers,
    List<dynamic> finalEliminated,
  ) async {
    final plan = await planTransition(
      tournamentId,
      sourceStageId,
      finalQualifiers,
      finalEliminated,
    );
    await commitPlan(plan);
    return plan.waiting;
  }

  /// Paruošia etapo dalyvių perdavimą, nieko neįrašydama. Kai į tą patį etapą
  /// veda keli, poros sudaromos tik visiems perdavus — iki tol dalyviai laikomi
  /// etapo `entrants`.
  static Future<MatchPlan> planTransition(
    String tournamentId,
    String sourceStageId,
    List<dynamic> finalQualifiers,
    List<dynamic> finalEliminated,
  ) async {
    final tRes = await Supabase.instance.client
        .from('tournaments')
        .select('stages_config')
        .eq('id', tournamentId)
        .single();
    final matches = await _fetchAll('matches', tournamentId);
    final fingerprint = _fingerprint(
      tRes['stages_config'],
      _handoverMatches(sourceStageId, tRes['stages_config'], matches),
    );
    final stages = _stageList(tRes['stages_config']);
    Map? byId(String? id) => stages.where((s) => s['id'] == id).firstOrNull;
    final source = byId(sourceStageId);
    if (source == null) throw Exception('etapas nerastas');

    final incoming = <String, List<dynamic>>{};
    for (final (link, list) in [
      ('advance_to', finalQualifiers),
      ('drop_to', finalEliminated),
    ]) {
      final id = source[link]?.toString();
      if (id != null && byId(id) != null) {
        incoming.putIfAbsent(id, () => []).addAll(list);
      }
    }
    // Vienintelis šaltinis be dalyvių nieko nekeičia; vienas iš kelių —
    // praneša, kad iš jo laukti nebereikia.
    incoming.removeWhere((id, list) =>
        list.isEmpty && _feedersOf(id, stages).length < 2);

    for (final id in incoming.keys) {
      _ensureStageNotStarted(byId(id)!, matches);
    }

    final waiting = <String>{};
    // Tikslas ir jo dalyviai pagal etapą, iš kurio atėjo.
    final draws = <(Map, Map<String, List<dynamic>>)>[];
    var configChanged = false;
    incoming.forEach((id, list) {
      final target = byId(id)!;
      final feeders = _feedersOf(id, stages);
      if (feeders.length < 2) {
        draws.add((
          target,
          {
            sourceStageId: [for (final p in list) p['user_id']],
          },
        ));
        return;
      }
      final entrants = {
        ...?(target['entrants'] as Map?),
        sourceStageId: [for (final p in list) p['user_id']],
      };
      target['entrants'] = entrants;
      configChanged = true;
      final missing = feeders.where((f) => !entrants.containsKey(f['id']));
      if (missing.isNotEmpty) {
        waiting.addAll(missing.map((f) => '${f['name'] ?? f['id']}'));
        return;
      }
      draws.add((
        target,
        {
          for (final f in feeders)
            f['id'].toString(): entrants[f['id']] as List,
        },
      ));
    });

    final plans = <StageDraw>[];
    final tooSmall = <String>[];
    for (final (target, sources) in draws) {
      final seeds = _drawSeeds(sources, stages, matches);
      if (seeds.length < 2) tooSmall.add('${target['name'] ?? target['id']}');
      plans.add(_drawStage(
        tournamentId,
        target,
        [for (final s in seeds) s.id],
        seeds: seeds,
        played: {
          for (final m in matches)
            if (m['stage'] != target['id'] &&
                m['status'] == 'completed' &&
                m['player1_id'] != null &&
                m['player2_id'] != null)
              swissPairKey('${m['player1_id']}', '${m['player2_id']}'),
        },
      ));
    }
    final targets = {for (final d in plans) d.stage['id']};
    return MatchPlan(
      tournamentId: tournamentId,
      sourceStageId: sourceStageId,
      draws: plans,
      replaced: [
        for (final m in matches)
          if (targets.contains(m['stage'])) m,
      ],
      tooSmall: tooSmall,
      waiting: waiting.toList(),
      stagesConfig: configChanged ? stages : null,
      fingerprint: fingerprint,
    );
  }

  /// Kaip dalyviai pasirodė etapuose, iš kurių ateina: [sources] — etapo id ir
  /// jo perduoti dalyviai nuo geriausio (grupių — kiekvienoje atskirai).
  static List<DrawSeed> _drawSeeds(
    Map<String, List<dynamic>> sources,
    List<Map> stages,
    List<Map<String, dynamic>> matches,
  ) {
    final groups = <String, Set<String>>{};
    final results = <(String, String), List<double>>{};
    for (final m in matches) {
      final stageId = m['stage']?.toString();
      if (!sources.containsKey(stageId)) continue;
      final ids = [?m['player1_id'], ?m['player2_id']];
      for (final id in ids.cast<String>()) {
        if (m['group_name'] != null) {
          (groups[id] ??= {}).add('$stageId|${m['group_name']}');
        }
        if (m['status'] == 'completed' && ids.length == 2) {
          final winner = m['winner_id'];
          (results[(stageId!, id)] ??= [])
              .add(winner == null ? 0.5 : (winner == id ? 1 : 0));
        }
      }
    }

    final seeds = <String, DrawSeed>{};
    sources.forEach((stageId, ids) {
      final stage = stages.firstWhere((s) => s['id'] == stageId);
      final ladder = isLadderFormat(stage['format']?.toString());
      // Papildomas etapas, į kurį pateko neprasimušę iš kito šaltinio.
      final tier = stages
          .where((s) =>
              s['id'] != stageId &&
              sources.containsKey(s['id']) &&
              (s['advance_to'] == stageId || s['drop_to'] == stageId))
          .length;
      final taken = <String, int>{};
      for (final id in ids.map((id) => id.toString())) {
        final group = ladder
            ? ''
            : (groups[id] ?? const <String>{})
                .where((g) => g.startsWith('$stageId|'))
                .firstOrNull;
        // Atkrintamosios vietų nenustato — visi perduotieji lygūs.
        final position = group == null ? 0 : taken[group] ?? 0;
        if (group != null) taken[group] = position + 1;
        final won = results[(stageId, id)] ?? const <double>[];
        seeds.putIfAbsent(
          id,
          () => DrawSeed(
            id,
            tier: tier,
            position: position,
            winShare: won.isEmpty
                ? 0
                : won.reduce((a, b) => a + b) / won.length,
            groups: groups[id] ?? const {},
          ),
        );
      }
    });
    return seeds.values.toList();
  }

  /// Pakartotinai perduodant etapo poros sudaromos iš naujo, todėl jau
  /// sužaisti ar įvesti rezultatai dingtų.
  static void _ensureStageNotStarted(
    Map stage,
    List<Map<String, dynamic>> matches,
  ) {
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
      if (next.any((slot) => !_openStatuses.contains(slot.$1['status']))) {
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

  /// Mačas dar neturi rezultato.
  static const _openStatuses = {
    null, 'pending', 'scheduled', 'active', 'ready', //
  };

  /// Lygiosios galimos tik grupėje, kurios etapas jas leidžia, ir tik įvedus
  /// rezultatą — tuščia forma nėra 0:0.
  static Future<bool> _tieAllowed(
    Map<String, dynamic> match, {
    required bool hasScore,
    String? scoreStr,
  }) async {
    if (match['tournament_id'] == null || match['group_name'] == null) {
      return false;
    }
    final details = match['match_details'];
    if (details is Map && details['is_no_score'] == true && scoreStr == null) {
      return false;
    }
    final text = scoreStr ?? (details is Map ? details['score_str'] : null);
    if (!hasScore && '${text ?? ''}'.trim().isEmpty) return false;
    final tournament = await Supabase.instance.client
        .from('tournaments')
        .select('stages_config')
        .eq('id', match['tournament_id'] as String)
        .single();
    final config = tournament['stages_config'];
    return config is List &&
        config.any((s) =>
            s is Map && s['id'] == match['stage'] && s['allow_ties'] == true);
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

    // GUARD 3: nugalėtojas (arba lygiosios, jei etapas jas leidžia)
    final isTie = winnerId == null &&
        s1 == s2 &&
        await _tieAllowed(match, hasScore: s1 > 0, scoreStr: scoreStr);
    if (!isTie && winnerId != p1 && winnerId != p2) {
      return {
        'success': false,
        'error': 'invalid_winner',
        'message': s1 == s2
            ? 'Rezultatas neįvestas arba šiame etape lygiosios negalimos'
            : 'Nugalėtojas nėra šio mačo dalyvis / rezultatas netinkamas',
      };
    }

    // Taisomas jau baigto mačo rezultatas: senasis laimėtojas ir
    // pralaimėtojas išimami iš tolesnių mačų.
    final corrected = status == 'completed' &&
        match['tournament_id'] != null &&
        match['winner_id'] != winnerId;
    if (corrected && match['winner_id'] != null) {
      final slots = _slotsFilledBy(
        match,
        await _fetchAll('matches', match['tournament_id'].toString()),
      );
      if (slots.any((s) => !_openStatuses.contains(s.$1['status']))) {
        return {
          'success': false,
          'error': 'next_match_started',
          'message': 'Laimėtojo pakeisti negalima: kitas mačas, į kurį pateko '
              'šio mačo dalyvis, jau turi rezultatą',
        };
      }
      for (final (next, column) in slots) {
        // Sutartas laikas galiojo ankstesnei porai.
        await client.from('matches').update({
          column: null,
          'status': 'pending',
          'scheduled_time': null,
        }).eq('id', next['id'] as String);
      }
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

    if (match['group_name'] != null) {
      await advanceSwissRounds(tournamentIdStr);
    } else if (winnerId != null) {
      await moveWinnerToNextRound(match, winnerId);
    }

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
      // Kitas etapas sudarytas pagal seną rezultatą.
      if (corrected && transitionInfo['passed_on'] == true)
        'next_stage_outdated': true,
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

    final matches = await _fetchAll('matches', tournamentId);
    if (matches.any((m) =>
        m['stage'] == stageId &&
        m['status'] != 'completed' &&
        m['status'] != 'cancelled')) {
      return {'stage_completed': false};
    }
    final passedOn = alreadyPassedOn(stage, stages, matches);
    if (!passedOn && isSwissFormat(stage['format']?.toString())) {
      final participants =
          await _fetchAll('tournament_participants', tournamentId);
      if (swissGroupsWithRoundsLeft(stage, matches, participants).isNotEmpty) {
        return {'stage_completed': false};
      }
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

    if (passedOn) {
      return {
        'stage_completed': true,
        'needs_transition': false,
        'passed_on': true,
      };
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

  /// Kur medyje turi atsidurti užbaigto mačo žaidėjai. [stageMatches] — visi to
  /// etapo mačai (užtenka `round`). Be `matchNum` — vietų mačas (50 ir daugiau),
  /// kuriame tinka bet kuri laisva vieta.
  static List<({int round, int? matchNum, bool isP1, String playerId})>
      _bracketMoves(
    Map<String, dynamic> match,
    String winnerId,
    Iterable<Map<String, dynamic>> stageMatches,
  ) {
    // Grupių ir šveicariškos sistemos mačai į kitą raundą neveda.
    if (match['group_name'] != null) return const [];
    final r = int.tryParse(match['round'].toString()) ?? 1;
    final m = int.tryParse(match['match_num'].toString()) ?? 1;
    final loserId = match['player1_id'] == winnerId
        ? match['player2_id']?.toString()
        : match['player1_id']?.toString();

    ({int round, int? matchNum, bool isP1, String playerId}) placement(
      int round,
      String playerId,
    ) =>
        (round: round, matchNum: null, isP1: false, playerId: playerId);

    // Placement mačų grandinė (legacy 50→51/52)
    if (r == 50 && loserId != null) {
      return [placement(51, winnerId), placement(52, loserId)];
    }
    if (r >= 50) return const []; // 97/98/99 — galutiniai placement, ne advance

    var maxRound = 1;
    var hasThirdPlace = false;
    var hasAllPlaces = false;
    for (final mx in stageMatches) {
      final rnd = int.tryParse(mx['round'].toString()) ?? 1;
      if (rnd < 50 && rnd > maxRound) maxRound = rnd;
      if (rnd == 99) hasThirdPlace = true;
      if (rnd == 98 || rnd == 97 || rnd == 50) hasAllPlaces = true;
    }

    return [
      if (r < maxRound)
        (
          round: r + 1,
          matchNum: (m + 1) ~/ 2,
          isP1: m.isOdd,
          playerId: winnerId,
        ),
      if (loserId != null && loserId.isNotEmpty) ...[
        // SF pralaimėtojas → 3 vietos (99)
        if (r == maxRound - 1 && hasThirdPlace) placement(99, loserId),
        // QF pralaimėtojai → 5v (98) ir 7v (97)
        if (r == maxRound - 2 && hasAllPlaces)
          placement(m.isOdd ? 98 : 97, loserId),
      ],
    ];
  }

  /// Perkelia laimėtoją/pralaimėtoją į kitą raundą (single elimination).
  static Future<void> moveWinnerToNextRound(
    Map<String, dynamic> match,
    String winnerId,
  ) async {
    if (match['group_name'] != null) return;
    final client = Supabase.instance.client;
    final tId = match['tournament_id'].toString();
    final stage = match['stage'].toString();

    final stageMatches = await client
        .from('matches')
        .select('round')
        .eq('tournament_id', tId)
        .eq('stage', stage);

    for (final move in _bracketMoves(match, winnerId, stageMatches)) {
      final matchNum = move.matchNum;
      if (matchNum == null) {
        await _fillPlacementSlot(client, tId, stage, move.round, move.playerId);
        continue;
      }
      final nextMatches = await client
          .from('matches')
          .select('id')
          .eq('tournament_id', tId)
          .eq('stage', stage)
          .eq('round', move.round)
          .eq('match_num', matchNum);
      if (nextMatches.isNotEmpty) {
        await _assignPlayerToSlotIfNeeded(
          client,
          nextMatches.first['id'].toString(),
          move.isP1,
          move.playerId,
        );
      }
    }
  }

  /// Užbaigti mačai, kurių žaidėjai dar neperkelti į jiems skirtą laisvą vietą.
  static List<Map<String, dynamic>> matchesToAdvance(
    List<Map<String, dynamic>> matches,
  ) {
    bool empty(dynamic id) => id == null || id.toString().isEmpty;
    final byStage = <String, List<Map<String, dynamic>>>{};
    for (final m in matches) {
      byStage.putIfAbsent(m['stage'].toString(), () => []).add(m);
    }
    return [
      for (final m in matches)
        if (m['status'] == 'completed' && m['winner_id'] != null)
          if (_bracketMoves(
            m,
            m['winner_id'].toString(),
            byStage[m['stage'].toString()]!,
          ).any((move) {
            final targets = byStage[m['stage'].toString()]!.where((t) =>
                t['round'].toString() == '${move.round}' &&
                (move.matchNum == null ||
                    t['match_num'].toString() == '${move.matchNum}'));
            if (move.matchNum != null) {
              return targets.any(
                  (t) => empty(t[move.isP1 ? 'player1_id' : 'player2_id']));
            }
            return !targets.any((t) =>
                    t['player1_id'] == move.playerId ||
                    t['player2_id'] == move.playerId) &&
                targets.any(
                    (t) => empty(t['player1_id']) || empty(t['player2_id']));
          }))
            m,
    ];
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
    if (stages.any((s) =>
        isSwissFormat(s['format']?.toString()) &&
        !alreadyPassedOn(s, stages.toList(), matches))) {
      final participants =
          await _fetchAll('tournament_participants', tournamentId);
      if (stages.any((s) =>
          !alreadyPassedOn(s, stages.toList(), matches) &&
          swissGroupsWithRoundsLeft(s, matches, participants).isNotEmpty)) {
        return false;
      }
    }
    final ids = {for (final s in stages) s['id']};
    final started = {for (final m in matches) m['stage']};
    return !stages.any((s) =>
        ids.contains(s['advance_to']) && !started.contains(s['advance_to']));
  }

  /// Užtikrina bracket perkėlimą po serverio auto-complete (be Flutter).
  static Future<void> reconcileBracketAdvances(String tournamentId) async {
    // Beveik visada perkelti nėra ko, todėl tikrinama iš vieno skaitymo.
    final matches = await _fetchAll('matches', tournamentId);
    for (final match in matchesToAdvance(matches)) {
      await moveWinnerToNextRound(match, match['winner_id'].toString());
    }
    await advanceSwissRounds(tournamentId);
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
    final rotation = await _rotation(tournamentId, _stageList(raw));
    return TournamentFinishPlan(
      tournament: Map<String, dynamic>.from(tournament),
      matches: matches,
      rotation: rotation,
      placements: computePlacements(
        stages: [
          for (final s in raw is List ? raw : [?raw])
            if (s is Map) Map<String, dynamic>.from(s),
        ],
        participants: participants,
        matches: matches,
        rotation: rotation,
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

/// Šveicariško etapo grupės būsena.
class SwissGroup {
  const SwissGroup({
    required this.name,
    required this.round,
    required this.total,
    required this.ranked,
    required this.matches,
  });

  final String name;

  /// Dabartinis ratas ir kiek jų iš viso.
  final int round;
  final int total;

  /// Tebežaidžiantys (ne traumuoti) nuo pirmos vietos.
  final List<String> ranked;
  final List<Map<String, dynamic>> matches;

  /// Dabartinio rato mačai be rezultato.
  int get unfinished => matches
      .where((m) =>
          m['round'].toString() == '$round' &&
          m['status'] != 'completed' &&
          m['status'] != 'cancelled')
      .length;
}
