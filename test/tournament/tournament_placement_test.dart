import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/tournament_placement.dart';

Map<String, dynamic> stage(
  String id,
  String format, {
  String advanceTo = 'none',
  String dropTo = 'none',
  String division = 'Visi',
}) =>
    {
      'id': id,
      'name': id,
      'format': format,
      'division': division,
      'advance_to': advanceTo,
      'drop_to': dropTo,
      'points_for_win': 2,
      'points_for_loss': 1,
    };

const groups = 'Round Robin (Grupės)';
const knockout = 'Single Elimination (Atkrintamosios)';

List<Map<String, dynamic>> people(String ids, {String division = 'Visi'}) => [
      for (final id in ids.split(''))
        {'id': 'p-$id', 'user_id': id, 'team_name': id, 'division': division},
    ];

/// `win('ko', 1, 'ab')` — a nugalėjo b.
Map<String, dynamic> win(
  String stage,
  int round,
  String pair, {
  bool walkover = false,
  String? group,
}) =>
    {
      'stage': stage,
      'round': round,
      'group_name': group,
      'player1_id': pair[0],
      'player2_id': pair[1],
      'winner_id': pair[0],
      'status': 'completed',
      'score_p1': walkover ? 0 : 2,
      'score_p2': 0,
      'match_details': walkover
          ? {'walkover': true, 'score_str': walkoverScore}
          : <String, dynamic>{},
    };

Map<String, dynamic> open(String stage, int round, String pair,
        {String? group}) =>
    {
      'stage': stage,
      'round': round,
      'group_name': group,
      'player1_id': pair.isNotEmpty ? pair[0] : null,
      'player2_id': pair.length > 1 ? pair[1] : null,
      'status': 'pending',
    };

Map<String, String> places(List<TournamentPlacement> list) => {
      for (final p in list)
        p.userId: p.place == null
            ? '-'
            : placeLabel(
                p.place!,
                list
                    .where((o) => o.group == p.group && o.place == p.place)
                    .length,
              ),
    };

void main() {
  test('atkrintamosios sužaistos iki galo', () {
    final r = computePlacements(
      stages: [stage('ko', knockout)],
      participants: people('abcd'),
      matches: [
        win('ko', 1, 'ab'),
        win('ko', 1, 'cd'),
        win('ko', 2, 'ac'),
        win('ko', 99, 'db'),
      ],
    );
    expect(places(r), {'a': '1', 'c': '2', 'd': '3', 'b': '4'});
  });

  test('nesužaistas finalas: finalininkai dalijasi 1–2 vieta', () {
    final r = computePlacements(
      stages: [stage('ko', knockout)],
      participants: people('abcd'),
      matches: [
        win('ko', 1, 'ab'),
        win('ko', 1, 'cd'),
        open('ko', 2, 'ac'),
        open('ko', 99, 'bd'),
      ],
    );
    expect(places(r), {'a': '1–2', 'c': '1–2', 'b': '3–4', 'd': '3–4'});
  });

  test('nesužaistas pusfinalis: finalininkas pirmas, iškritęs paskutinis', () {
    final r = computePlacements(
      stages: [stage('ko', knockout)],
      participants: people('abcdefgh'),
      matches: [
        win('ko', 1, 'ab'),
        win('ko', 1, 'cd'),
        win('ko', 1, 'ef'),
        win('ko', 1, 'gh'),
        win('ko', 2, 'ac'),
        open('ko', 2, 'eg'),
        open('ko', 3, 'a'),
      ],
    );
    final p = places(r);
    expect([p['a'], p['e'], p['g'], p['c']], ['1', '2–3', '2–3', '4']);
    expect({p['b'], p['d'], p['f'], p['h']}, {'5–8'});
  });

  test('grupė su nesužaistais mačais; nė karto nežaidęs be vietos', () {
    final r = computePlacements(
      stages: [stage('g', groups)],
      participants: people('abcd'),
      matches: [
        win('g', 1, 'ab'),
        win('g', 1, 'ac'),
        win('g', 1, 'bc'),
        open('g', 1, 'ad'),
        open('g', 1, 'bd'),
        open('g', 1, 'cd'),
      ],
    );
    expect(places(r), {'a': '1', 'b': '2', 'c': '3', 'd': '-'});
    expect(r.firstWhere((p) => p.userId == 'a').earnedXp, 50);
    expect(r.last.userId, 'd');
  });

  test('neatvykęs: be vietos ir be taškų už pralaimėjimą', () {
    final matches = [win('g', 1, 'ab', walkover: true), win('g', 1, 'ac')];
    final r = computePlacements(
      stages: [stage('g', groups)],
      participants: people('abc'),
      matches: matches,
    );
    expect(places(r), {'a': '1', 'c': '2', 'b': '-'});
    final table = groupStandings(
      matches: matches,
      participants: people('abc'),
      winPts: 2,
      tiePts: 1,
      lossPts: 1,
      allowTies: false,
    ).values.single;
    expect(table.map((p) => p['points']), [4, 1, 0]);
  });

  test('grupės → finalinis ir paguodos etapai', () {
    final r = computePlacements(
      stages: [
        stage('g', groups, advanceTo: 'ko', dropTo: 'pg'),
        stage('pg', 'Paguodos turnyras (Consolation)'),
        stage('ko', knockout),
      ],
      participants: people('abcdef'),
      matches: [
        win('g', 1, 'ab', group: 'A'),
        win('g', 1, 'bc', group: 'A'),
        win('g', 1, 'de', group: 'B'),
        win('g', 1, 'ef', group: 'B'),
        win('ko', 1, 'da'),
        win('pg', 1, 'eb'),
      ],
    );
    expect(places(r),
        {'d': '1', 'a': '2', 'e': '3', 'b': '4', 'c': '5–6', 'f': '5–6'});
  });

  test('piramidė: vieta pagal poziciją', () {
    final list = people('abc');
    list[0]['ladder_position'] = 3;
    list[1]['ladder_position'] = 1;
    list[2]['ladder_position'] = 2;
    final r = computePlacements(
      stages: [stage('l', 'Ladder (Piramidė)')],
      participants: list,
      matches: [win('ladder', 0, 'ba'), win('ladder', 0, 'ca')],
    );
    expect(places(r), {'b': '1', 'c': '2', 'a': '3'});
  });

  test('piramidė be mačų: vietos pagal eilę, kol nieko nesužaista', () {
    final list = people('abc');
    for (final (i, p) in list.indexed) {
      p['ladder_position'] = 3 - i;
    }
    TournamentPlacement of(List<TournamentPlacement> r, String id) =>
        r.firstWhere((p) => p.userId == id);
    final ladder = stage('l', 'Ladder (Piramidė)');

    final none =
        computePlacements(stages: [ladder], participants: list, matches: []);
    expect(places(none), {'c': '1', 'b': '2', 'a': '3'});

    final some = computePlacements(
      stages: [ladder],
      participants: list,
      matches: [win('ladder', 0, 'ba')],
    );
    expect(of(some, 'c').place, isNull);

    final other = computePlacements(
      stages: [stage('g', groups)],
      participants: list,
      matches: [],
    );
    expect(other.every((p) => p.place == null), isTrue);
  });

  test('divizionai skirstomi atskirai', () {
    final r = computePlacements(
      stages: [
        stage('v', knockout, division: 'Vyrai'),
        stage('m', knockout, division: 'Moterys'),
      ],
      participants: [
        ...people('ab', division: 'Vyrai'),
        ...people('cd', division: 'Moterys'),
      ],
      matches: [win('v', 1, 'ab'), win('m', 1, 'cd')],
    );
    expect(places(r), {'a': '1', 'b': '2', 'c': '1', 'd': '2'});
  });

  test('BYE nelaikomas žaidimu', () {
    final r = computePlacements(
      stages: [stage('ko', knockout)],
      participants: people('abc'),
      matches: [
        win('ko', 1, 'ab'),
        {
          ...open('ko', 1, 'c'),
          'status': 'completed',
          'winner_id': 'c',
          'match_details': {'score_str': 'BYE'},
        },
        open('ko', 2, 'ac'),
      ],
    );
    expect(places(r), {'a': '1', 'b': '2', 'c': '-'});
  });

  test('organizatorius keičia vietas', () {
    var list = computePlacements(
      stages: [stage('ko', knockout)],
      participants: people('abcd'),
      matches: [win('ko', 1, 'ab'), win('ko', 1, 'cd'), win('ko', 2, 'ac')],
    );
    void move(String id, int place) => list =
        movePlace(list, list.firstWhere((p) => p.userId == id), place);

    expect(places(list), {'a': '1', 'c': '2', 'b': '3–4', 'd': '3–4'});
    move('d', 4); // išskiria besidalijančius
    expect(places(list), {'a': '1', 'c': '2', 'b': '3', 'd': '4'});
    move('c', 1);
    expect(places(list), {'a': '1–2', 'c': '1–2', 'b': '3', 'd': '4'});
    move('b', 2); // 2 yra dalijamos 1–2 dalis — prisijungia
    expect(places(list), {'a': '1–3', 'c': '1–3', 'b': '1–3', 'd': '4'});
    move('a', 3);
    expect(places(list), {'b': '1–2', 'c': '1–2', 'a': '3', 'd': '4'});
  });
}
