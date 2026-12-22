import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/admin/organizer_overview.dart';

final now = DateTime(2026, 12, 22, 12);

Map<String, dynamic> stage(
  String id, {
  String format = 'Round Robin (Grupės)',
  String to = 'none',
  String drop = 'none',
  String mode = 'Tik Žaidėjai (Patys tariasi)',
  String? end,
  Map? entrants,
}) =>
    {
      'id': id,
      'name': id,
      'division': 'Visi',
      'format': format,
      'advance_to': to,
      'drop_to': drop,
      'scheduling_type': mode,
      'end_date': end,
      'entrants': ?entrants,
    };

Map<String, dynamic> match(
  String stage,
  String? a,
  String? b, {
  String status = 'pending',
  String? time,
  bool bye = false,
}) =>
    {
      'stage': stage,
      'group_name': 'A',
      'round': 1,
      'player1_id': a,
      'player2_id': b,
      'status': status,
      'scheduled_time': time,
      'match_details': bye ? {'score_str': 'BYE'} : null,
    };

List<Map<String, dynamic>> people(int n, {bool ladder = false}) => [
      for (var i = 1; i <= n; i++)
        {
          'id': 'p$i',
          'user_id': '$i',
          'team_name': 'Žaidėjas $i',
          'payment_status': i == 1 ? 'pending' : 'paid_cash',
          'ladder_position': ladder ? i : null,
        },
    ];

OrganizerOverview look(
  List<Map<String, dynamic>> stages,
  List<Map<String, dynamic>> matches, {
  int n = 4,
  bool ladder = false,
  bool closed = false,
  bool fee = false,
}) =>
    OrganizerOverview.of(
      closed: closed,
      stages: stages,
      matches: matches,
      participants: people(n, ladder: ladder),
      divisions: const ['Visi'],
      hasFee: fee,
      now: now,
    );

void main() {
  const cup = 'Vieno minuso (Single Elimination)';
  const ladder = 'Piramidė (Ladder)';

  test('nuo registracijos iki pirmo mačo', () {
    expect(look([], []).step, OrganizerStep.addStages);
    expect(look([stage('g')], [], n: 1).step, OrganizerStep.waitParticipants);
    expect(look([stage('g')], []).step, OrganizerStep.createMatches);
    expect(look([stage('g')], [], closed: true).step, OrganizerStep.closed);
  });

  test('laukia mačų, tada perduoda, tada užbaigia', () {
    final stages = [stage('g', to: 'f'), stage('f', format: cup)];
    var o = look(stages, [
      match('g', '1', '2', status: 'completed'),
      match('g', '3', '4'),
    ]);
    expect(o.step, OrganizerStep.playMatches);
    expect(o.openMatches, 1);
    // Nelaukti galima, bet tai ne pagrindinis žingsnis.
    expect(o.stages.first.step, OrganizerStep.passOn);

    o = look(stages, [match('g', '1', '2', status: 'completed')]);
    expect(o.step, OrganizerStep.passOn);
    expect(o.stage!.id, 'g');

    final all = [
      match('g', '1', '2', status: 'completed'),
      match('f', '1', '2', status: 'completed'),
      match('f', '3', null, status: 'completed', bye: true),
    ];
    o = look(stages, all);
    expect(o.step, OrganizerStep.finish);
    expect(o.stages.first.step, isNull);
    expect(o.stages.last.total, 1);
  });

  test('perduoto etapo nesužaisti mačai užbaigti netrukdo', () {
    final o = look([
      stage('g', to: 'f', mode: 'Organizatorius (Veda viską)'),
      stage('f', format: cup),
    ], [
      match('g', '1', '2', status: 'completed'),
      match('g', '3', '4'),
      match('g', '1', '4', time: '2026-12-20T10:00:00Z'),
      match('f', '1', '2', status: 'completed'),
    ]);
    expect(o.step, OrganizerStep.finish);
    expect(o.openMatches, 0);
    expect(o.overdue, isEmpty);
    expect(o.unscheduled, isEmpty);
  });

  test('atšaukti mačai laukti neverčia', () {
    final o = look([stage('g')], [
      match('g', '1', '2', status: 'completed'),
      match('g', '3', '4', status: 'cancelled'),
    ]);
    expect(o.step, OrganizerStep.finish);
  });

  test('etapas be mačų, kurio laukia kitas, perduodamas', () {
    final o = look([
      stage('a', to: 'f'),
      stage('b', to: 'f'),
      stage('f', format: cup, entrants: {'a': ['1', '2']}),
    ], [
      match('a', '1', '2', status: 'completed'),
    ]);
    expect(o.step, OrganizerStep.passOn);
    expect(o.stage!.id, 'b');
  });

  test('nenuspręsta, kur eina etapo dalyviai', () {
    final o = look(
      [stage('g', to: 'later')],
      [match('g', '1', '2', status: 'completed')],
    );
    expect(o.step, OrganizerStep.chooseRouting);
  });

  test('šveicariškoje sistemoje po rato siūlomas kitas ratas', () {
    final o = look([
      stage('s', format: 'Šveicariška sistema (Swiss)'),
    ], [
      match('s', '1', '2', status: 'completed'),
      match('s', '3', '4', status: 'completed'),
    ]);
    expect(o.step, OrganizerStep.nextRound);
    expect(o.stage!.swissRound, 1);
    expect(o.stage!.swissRounds, greaterThan(1));
  });

  test('piramidė vyksta iki etapo pabaigos', () {
    OrganizerStep step(String? end, {String to = 'none'}) => look(
          [
            stage('l', format: ladder, end: end, to: to),
            if (to != 'none') stage(to, format: cup),
          ],
          [match('ladder', '1', '2', status: 'completed')],
          ladder: true,
        ).step;
    expect(step(null), OrganizerStep.playMatches);
    expect(step('2026-12-22'), OrganizerStep.playMatches);
    expect(step('2026-12-21'), OrganizerStep.finish);
    expect(step('2026-12-31', to: 'f'), OrganizerStep.playMatches);
    expect(step('2026-12-21', to: 'f'), OrganizerStep.passOn);
  });

  test('piramidę perdavus lemia kitas etapas', () {
    final o = look(
      [stage('l', format: ladder, to: 'f'), stage('f', format: cup)],
      [match('f', '1', '2', status: 'completed')],
      ladder: true,
    );
    expect(o.step, OrganizerStep.finish);
  });

  test('dėmesio sąrašas', () {
    final matches = [
      match('g', '1', '2', status: 'disputed', time: '2026-12-20T10:00:00Z'),
      match('g', '1', '3', status: 'played_waiting'),
      match('g', '2', '3', time: '2026-12-21T10:00:00Z'),
      match('g', '2', '4', time: '2026-12-25T10:00:00Z'),
      match('g', '3', '4'),
    ];
    var o = look([stage('g')], matches, fee: true);
    expect(o.disputed.length, 1);
    expect(o.unconfirmed.length, 1);
    expect(o.overdue.length, 1);
    expect(o.unpaid.length, 1);
    // Kai tariasi patys, mačas be laiko rūpi tik artėjant etapo pabaigai.
    expect(o.unscheduled, isEmpty);
    o = look([stage('g', end: '2026-12-26')], matches);
    expect(o.unscheduled.length, 1);
    expect(o.unpaid, isEmpty);
    o = look([stage('g', mode: 'Organizatorius (Veda viską)')], matches);
    expect(o.unscheduled.length, 1);
  });

  test('atpažįsta ir naujas, ir senas mokėjimo būsenas', () {
    bool paid(String? s) => isPaidToOrganizer({'payment_status': s});
    bool unpaid(String? s) => isUnpaidParticipant({'payment_status': s});
    expect([paid('paid'), paid('paid_cash')], [true, true]);
    expect([unpaid('unpaid'), unpaid('pending')], [true, true]);
    for (final s in ['not_required', 'paid_online', null]) {
      expect([paid(s), unpaid(s)], [false, false]);
    }
  });

  test('nežaidę rodomi tik įpusėjus', () {
    final early = [
      match('g', '1', '2', status: 'completed'),
      match('g', '3', '4'),
      match('g', '1', '3'),
    ];
    expect(look([stage('g')], early).notPlayed, isEmpty);
    final late = [
      match('g', '1', '2', status: 'completed'),
      match('g', '1', '3', status: 'completed'),
      match('g', '3', '4'),
    ];
    expect(
      look([stage('g')], late).notPlayed.map((p) => p['user_id']),
      ['4'],
    );
  });
}
