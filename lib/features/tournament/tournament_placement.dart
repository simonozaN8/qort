// Galutinės turnyro vietos. Grynos funkcijos be tinklo.
//
// Mėgėjų turnyruose dalis mačų lieka nesužaista, todėl vietos nustatomos iš
// to, kas sužaista: nenusprendus tarpusavio eilės, dalyviai dalijasi vieta, o
// nė karto nežaidęs dalyvis vietos negauna.

import 'rotation/rotation.dart';

typedef _Row = Map<String, dynamic>;

/// `match_details.score_str`, kai varžovas neatvyko.
const walkoverScore = 'W/O';

/// Kiek mačų ir dalyvių bei siūlomos vietos prieš užbaigiant turnyrą.
class TournamentFinishPlan {
  const TournamentFinishPlan({
    required this.tournament,
    required this.matches,
    required this.placements,
    this.rotation = const [],
  });

  /// Besikeičiančių porų grupės ir asmeninė lentelė.
  final List<RotationStage> rotation;
  Iterable<RotationMeeting> get meetings => rotation.expand((s) => s.meetings);

  final Map<String, dynamic> tournament;
  final List<Map<String, dynamic>> matches;
  final List<TournamentPlacement> placements;

  /// Mačai be BYE — tokius, kuriuos reikėjo žaisti.
  List<Map<String, dynamic>> get realMatches =>
      matches.where((m) => !isByeMatch(m)).toList();

  List<Map<String, dynamic>> get unplayed =>
      realMatches.where((m) => m['status'] != 'completed').toList();

  /// Rezultatas įvestas, bet nepatvirtintas arba ginčijamas.
  List<Map<String, dynamic>> get unconfirmed => unplayed
      .where((m) =>
          m['status'] == 'played_waiting' || m['status'] == 'disputed')
      .toList();

  List<TournamentPlacement> get absent =>
      placements.where((p) => p.place == null).toList();
}

class TournamentPlacement {
  const TournamentPlacement({
    required this.participantId,
    required this.userId,
    required this.name,
    required this.group,
    required this.place,
    required this.earnedXp,
  });

  final String participantId;
  final String userId;
  final String name;

  /// Divizionas, jei vietos skirstomos kiekviename atskirai; kitaip ''.
  final String group;

  /// null — nežaidė nė karto. Vienoda vieta — dalijamasi.
  final int? place;
  final int earnedXp;

  TournamentPlacement withPlace(int place) => TournamentPlacement(
        participantId: participantId,
        userId: userId,
        name: name,
        group: group,
        place: place,
        earnedXp: earnedXp,
      );
}

/// „1–2“, kai vieta dalijamasi, kitaip „3“.
String placeLabel(int place, int tied) =>
    tied > 1 ? '$place–${place + tied - 1}' : '$place';

/// Organizatoriui pakeitus vietas sutvarko tarpus (1, 1, 4 → 1, 1, 3), kaip
/// tai daro ir serveris.
List<TournamentPlacement> normalizePlaces(List<TournamentPlacement> list) {
  final result = [
    for (final p in list)
      p.place == null
          ? p
          : p.withPlace(1 +
              list
                  .where((o) =>
                      o.group == p.group &&
                      o.place != null &&
                      o.place! < p.place!)
                  .length),
  ];
  int key(TournamentPlacement p) => p.place ?? 1 << 30;
  final order = {for (final (i, p) in result.indexed) p: i};
  result.sort((a, b) {
    final byGroup = a.group.compareTo(b.group);
    if (byGroup != 0) return byGroup;
    final byPlace = key(a).compareTo(key(b));
    return byPlace != 0 ? byPlace : order[a]!.compareTo(order[b]!);
  });
  return result;
}

/// Organizatorius perkelia dalyvį į [place]. Jei ta vieta patenka į jau
/// dalijamą (pvz. 3 iš 2–3), jis prisijungia prie besidalijančių.
List<TournamentPlacement> movePlace(
  List<TournamentPlacement> list,
  TournamentPlacement target,
  int place,
) {
  final others = list.where((p) =>
      !identical(p, target) && p.group == target.group && p.place != null);
  var to = place;
  for (final start in {for (final p in others) p.place!}) {
    final size = others.where((p) => p.place == start).length;
    if (start <= place && place < start + size) to = start;
  }
  return normalizePlaces([
    for (final p in list) identical(p, target) ? p.withPlace(to) : p,
  ]);
}

bool isByeMatch(Map<String, dynamic> m) => _details(m)['score_str'] == 'BYE';

_Row _details(_Row m) {
  final d = m['match_details'];
  return d is Map ? Map<String, dynamic>.from(d) : const {};
}

int _int(dynamic v, [int fallback = 0]) =>
    int.tryParse(v?.toString() ?? '') ?? fallback;

String? _id(dynamic v) {
  final s = v?.toString() ?? '';
  return s.isEmpty || s == 'none' ? null : s;
}

/// Galutinės vietos pagal etapų grandinę: patekę į tolesnį etapą aukščiau už
/// nepatekusius, paguodos etapas — iškart po jo.
List<TournamentPlacement> computePlacements({
  required List<Map<String, dynamic>> stages,
  required List<Map<String, dynamic>> participants,
  required List<Map<String, dynamic>> matches,
  List<RotationStage> rotation = const [],
}) {
  final divisions = {for (final s in stages) s['division']?.toString() ?? 'Visi'};
  final perDivision = divisions.length > 1 && !divisions.contains('Visi');

  final played = <String, int>{};
  final won = <String, int>{};
  for (final m in matches) {
    final p1 = _id(m['player1_id']), p2 = _id(m['player2_id']);
    if (m['status'] != 'completed' ||
        p1 == null ||
        p2 == null ||
        isByeMatch(m)) {
      continue;
    }
    final winner = _id(m['winner_id']);
    final walkover = _details(m)['walkover'] == true;
    for (final p in [p1, p2]) {
      if (walkover && p != winner) continue; // neatvyko
      played.update(p, (n) => n + 1, ifAbsent: () => 1);
      if (p == winner) won.update(p, (n) => n + 1, ifAbsent: () => 1);
    }
  }

  // Trys trumpi mačai su besikeičiančiu porininku prilygsta vienam mačui.
  final rotationXp = <String, int>{};
  for (final s in rotation) {
    for (final r in s.table) {
      played.update(r.userId, (n) => n, ifAbsent: () => 0);
      rotationXp[r.userId] = (rotationXp[r.userId] ?? 0) +
          (r.wins * 25 + (r.games - r.wins) * 10) ~/ 3;
    }
  }

  final result = <TournamentPlacement>[];
  for (final division in perDivision ? divisions : {''}) {
    final divStages = perDivision
        ? stages.where((s) => s['division']?.toString() == division).toList()
        : stages;
    final divParticipants = perDivision
        ? participants
            .where((p) => p['division']?.toString() == division)
            .toList()
        : participants;

    // Nė karto nežaidęs vietos negauna, nebent visas turnyras — piramidė be
    // mačų: tada lieka jos eilė.
    final ladderOnly = divStages.isNotEmpty &&
        divStages.every(_isLadder) &&
        !divParticipants.any((p) => played.containsKey(_id(p['user_id'])));

    final placeOf = <String, int>{};
    var next = 1;
    void place(Iterable<String> ids, {bool unplayed = false}) {
      final fresh = ids
          .where((id) =>
              (unplayed || played.containsKey(id)) && !placeOf.containsKey(id))
          .toSet();
      for (final id in fresh) {
        placeOf[id] = next;
      }
      next += fresh.length;
    }

    for (final bucket in _rankAll(
        divStages, divParticipants, matches, rotation)) {
      place(bucket, unplayed: ladderOnly);
    }
    place([for (final p in divParticipants) ?_id(p['user_id'])]);

    for (final p in divParticipants) {
      final uid = _id(p['user_id']) ?? '';
      final wins = won[uid] ?? 0;
      result.add(TournamentPlacement(
        participantId: p['id'].toString(),
        userId: uid,
        name: _id(p['team_name']) ?? 'Žaidėjas',
        group: division,
        place: placeOf[uid],
        earnedXp: wins * 25 +
            ((played[uid] ?? 0) - wins) * 10 +
            (rotationXp[uid] ?? 0),
      ));
    }
  }
  // Dalyviai, kurių divizionui nėra etapo.
  final seen = {for (final p in result) p.participantId};
  for (final p in participants) {
    if (seen.contains(p['id'].toString())) continue;
    result.add(TournamentPlacement(
      participantId: p['id'].toString(),
      userId: _id(p['user_id']) ?? '',
      name: _id(p['team_name']) ?? 'Žaidėjas',
      group: '',
      place: null,
      earnedXp: 0,
    ));
  }
  return normalizePlaces(result);
}

/// Dalyviai nuo stipriausio; viename sąraše — tie, kurių eilė nenuspręsta.
/// Tas pats žaidėjas gali kartotis: galioja pirmas (aukščiausias) kartas.
Iterable<List<String>> _rankAll(
  List<_Row> stages,
  List<_Row> participants,
  List<_Row> matches,
  List<RotationStage> rotation,
) sync* {
  final byId = {for (final s in stages) s['id']?.toString(): s};
  final targets = {
    for (final s in stages) ...[_id(s['advance_to']), _id(s['drop_to'])],
  };
  // Pradiniai etapai; keli lygiagretūs su tuo pačiu tęsiniu — vienas lygis.
  final roots = <String, List<_Row>>{};
  for (final s in stages) {
    if (targets.contains(s['id']?.toString())) continue;
    final key = '${_id(s['advance_to'])}|${_id(s['drop_to'])}';
    roots.putIfAbsent(key, () => []).add(s);
  }

  final visited = <_Row>{};
  Iterable<List<String>> walk(List<_Row> level) sync* {
    if (level.isEmpty || !level.every(visited.add)) return;
    for (final link in ['advance_to', 'drop_to']) {
      final target = byId[_id(level.first[link])];
      if (target != null) yield* walk([target]);
    }
    final standings = [
      for (final s in level) _stageStandings(s, participants, matches, rotation),
    ];
    for (var i = 0; standings.any((l) => i < l.length); i++) {
      yield [
        for (final l in standings)
          if (i < l.length) ...l[i],
      ];
    }
  }

  // Paguodos etapas be nuorodos į jį — po pagrindinių.
  final levels = roots.values.toList();
  for (final consolation in [false, true]) {
    for (final level in levels) {
      if (_isConsolation(level.first) == consolation) yield* walk(level);
    }
  }
}

bool _isLadder(_Row stage) {
  final format = stage['format']?.toString() ?? '';
  return format.contains('Ladder') || format.contains('Piramidė');
}

bool _isConsolation(_Row stage) {
  final hay = '${stage['format'] ?? ''} ${stage['name'] ?? ''}'.toLowerCase();
  return hay.contains('consolation') || hay.contains('paguod');
}

List<List<String>> _stageStandings(
  _Row stage,
  List<_Row> participants,
  List<_Row> matches,
  List<RotationStage> rotation,
) {
  final format = stage['format']?.toString() ?? 'Round Robin (Grupės)';
  if (isRotatingFormat(format)) {
    final table = rotation
            .where((s) => s.id == stage['id']?.toString())
            .firstOrNull
            ?.table ??
        const <RotationRow>[];
    return [
      for (final place in {for (final r in table) r.place})
        [for (final r in table) if (r.place == place) r.userId],
    ];
  }
  if (_isLadder(stage)) {
    return _ladderStandings(participants);
  }
  final own = matches
      .where((m) => m['stage']?.toString() == stage['id']?.toString())
      .toList();
  if (format.contains('Grupės') ||
      format.contains('Round Robin') ||
      format.contains('Swiss')) {
    return _groupStageStandings(stage, participants, own);
  }
  return _bracketStandings(own);
}

List<List<String>> _ladderStandings(List<_Row> participants) {
  final ranked = participants
      .where((p) => _int(p['ladder_position']) > 0 && _id(p['user_id']) != null)
      .toList()
    ..sort((a, b) =>
        _int(a['ladder_position']).compareTo(_int(b['ladder_position'])));
  return [
    for (final p in ranked) [_id(p['user_id'])!],
  ];
}

List<List<String>> _groupStageStandings(
  _Row stage,
  List<_Row> participants,
  List<_Row> matches,
) {
  final groups = groupStandings(
    matches: matches,
    participants: participants,
    winPts: _int(stage['points_for_win'], 3),
    tiePts: _int(stage['points_for_tie'], 1),
    lossPts: _int(stage['points_for_loss']),
    allowTies: stage['allow_ties'] == true,
  ).values;

  // Kelių grupių tos pačios vietos tarpusavyje nežaidė — jos dalijamos.
  final buckets = <List<String>>[];
  for (final group in groups) {
    var rank = 0;
    for (var i = 0; i < group.length; i++) {
      if (i > 0 && compareStandings(group[i - 1], group[i]) != 0) rank = i;
      while (buckets.length <= rank) {
        buckets.add([]);
      }
      buckets[rank].add(group[i]['user_id'].toString());
    }
  }
  return buckets;
}

/// Atkrintamosios: kuo toliau pateko, tuo aukščiau; to paties raundo —
/// pirma dar neiškritę, tada iškritę pagal mačus dėl vietų.
List<List<String>> _bracketStandings(List<_Row> matches) {
  final reached = <String, int>{};
  final lost = <String>{};
  final placement = <String, double>{};

  for (final m in matches) {
    final round = _int(m['round'], 1);
    final players = [?_id(m['player1_id']), ?_id(m['player2_id'])];
    final winner = m['status'] == 'completed' ? _id(m['winner_id']) : null;

    if (round >= 50) {
      final place = _int(
        _details(m)['place'],
        switch (round) { 99 => 3, 98 => 5, 97 => 7, _ => 0 },
      );
      if (place == 0) continue;
      for (final p in players) {
        placement[p] = winner == null
            ? place + 0.5
            : (p == winner ? place : place + 1).toDouble();
      }
      continue;
    }
    for (final p in players) {
      final level = p == winner ? round + 1 : round;
      if (level > (reached[p] ?? 0)) reached[p] = level;
      if (winner != null && p != winner) lost.add(p);
    }
  }

  double key(String p) => !lost.contains(p) ? 0 : placement[p] ?? 1000;
  int compare(String a, String b) {
    final byLevel = reached[b]!.compareTo(reached[a]!);
    return byLevel != 0 ? byLevel : key(a).compareTo(key(b));
  }

  final buckets = <List<String>>[];
  for (final p in reached.keys.toList()..sort(compare)) {
    if (buckets.isEmpty || compare(buckets.last.first, p) != 0) {
      buckets.add([]);
    }
    buckets.last.add(p);
  }
  return buckets;
}

/// Grupių lentelės: grupės pavadinimas → žaidėjai nuo pirmos vietos.
Map<String, List<Map<String, dynamic>>> groupStandings({
  required List<Map<String, dynamic>> matches,
  required List<Map<String, dynamic>> participants,
  required int winPts,
  required int tiePts,
  required int lossPts,
  required bool allowTies,
}) {
  final activeUserIds = <String>{
    for (final m in matches) ...[?m['player1_id'], ?m['player2_id']],
  };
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
      // Neatvykusiajam „taškai už pralaimėjimą“ neskiriami.
      final lossPoints = _details(m)['walkover'] == true ? 0 : lossPts;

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
          stats[p2]!['points'] += lossPoints;
        }
      } else if (winner == p2) {
        if (p2 != null && stats.containsKey(p2)) {
          stats[p2]!['points'] += winPts;
        }
        if (p1 != null && stats.containsKey(p1)) {
          stats[p1]!['points'] += lossPoints;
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
              } else if (wId == p2) {
                stats[p2]!['h2h_points'] += winPts;
              } else if (allowTies) {
                stats[p1]!['h2h_points'] += tiePts;
                stats[p2]!['h2h_points'] += tiePts;
              }
            }
          }
        }
      }
    }

    list.sort(compareStandings);
  });

  return groups;
}

/// 0 — eilė nenuspręsta.
int compareStandings(Map<String, dynamic> a, Map<String, dynamic> b) {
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
}
