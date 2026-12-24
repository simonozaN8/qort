import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/core/services/match_proposal_service.dart';
import 'package:sporto_projektas/core/services/home_dashboard_service.dart';
import 'package:sporto_projektas/core/utils/tournament_format_utils.dart';
import 'package:sporto_projektas/features/admin/match_plan_view.dart';
import 'package:sporto_projektas/features/admin/organizer_overview.dart';
import 'package:sporto_projektas/features/admin/stage_settings_card.dart';
import 'package:sporto_projektas/features/tournament/match_plan.dart';
import 'package:sporto_projektas/features/tournament/match_scoring.dart';
import 'package:sporto_projektas/features/tournament/rotation/rotation.dart';
import 'package:sporto_projektas/features/tournament/rotation/rotation_card.dart';
import 'package:sporto_projektas/features/tournament/rotation/rotation_service.dart';
import 'package:sporto_projektas/features/tournament/rotation/rotation_view.dart';
import 'package:sporto_projektas/features/tournament/stage_setup.dart';
import 'package:sporto_projektas/features/tournament/tournament_placement.dart';

final _now = DateTime(2026, 12, 20, 12);
String _iso(DateTime t) => t.toUtc().toIso8601String();

Map<String, dynamic> _meeting([Map<String, dynamic>? more]) => {
      'id': 'm1',
      'tournament_id': 't',
      'stage': 'r',
      'round': 1,
      'num': 1,
      'is_final': false,
      'deadline': '2026-12-27',
      'status': 'open',
      'agreed': false,
      'games': [
        {'a': ['a', 'b'], 'b': ['c', 'd'], 's': null},
        {'a': ['a', 'c'], 'b': ['b', 'd'], 's': null},
        {'a': ['a', 'd'], 'b': ['b', 'c'], 's': null},
      ],
      'players': [
        for (final (id, name) in [
          ('a', 'Austėja'),
          ('b', 'Benas'),
          ('c', 'Cezaris'),
          ('d', 'Daiva'),
        ])
          {'id': id, 'name': name, 'accepts': null, 'confirmed': false},
      ],
      ...?more,
    };

Map<String, dynamic> _row(String id, int place, int games, int wins) => {
      'user_id': id,
      'name': id.toUpperCase(),
      'games': games,
      'wins': wins,
      'points': games * 10,
      'against': 0,
      'average': 10.5,
      'enough': games >= 3,
      'place': place,
    };

RotationStage _stage({
  List<Map<String, dynamic>>? meetings,
  List<Map<String, dynamic>> table = const [],
  int round = 1,
}) =>
    RotationStage({
      'stage': 'r',
      'round': round,
      'rounds': 3,
      'min_games': 3,
      'stage_mode': 'Tik Žaidėjai (Patys tariasi)',
      'meetings': meetings ?? [_meeting()],
      'table': table,
    });

class _Fake extends RotationService {
  _Fake([this.stages = const []]);

  final List<RotationStage> stages;
  final log = <String>[];

  @override
  Future<List<RotationStage>> state(String tournamentId) async => stages;
  @override
  Future<bool> submit(
    String id,
    List<List<ScorePair>?> scores, {
    required bool sets,
  }) async {
    log.add('submit $sets $scores');
    return false;
  }

  @override
  Future<(InviteAnswer, int)> answer(String id, bool accept, String when) async {
    log.add('answer $accept $when');
    return (InviteAnswer.accepted, 20);
  }

  @override
  Future<void> confirm(String id) async => log.add('confirm');
  @override
  Future<bool> nextRound(String tournamentId, String stage) async {
    log.add('next');
    return true;
  }

  @override
  Future<void> replace(String id, String oldPlayer, String newPlayer) async =>
      log.add('replace $oldPlayer $newPlayer');
}

final _config = newStage(
  id: 'r',
  name: 'Poros',
  division: 'Visi',
  kind: StageKind.rotating,
);

void main() {
  Future<void> show(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(360, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    await tester.pumpAndSettle();
  }

  Future<_Fake> card(
    WidgetTester tester,
    Map<String, dynamic> meeting, {
    String user = 'a',
    bool organizer = false,
  }) async {
    final fake = _Fake();
    await show(
      tester,
      SingleChildScrollView(
        child: RotationCard(
          meeting: RotationMeeting(meeting),
          userId: user,
          organizer: organizer,
          substitutes: const {'a': 'Austėja', 'z': 'Zita'},
          service: fake,
          now: _now,
          onChanged: () => fake.log.add('changed'),
        ),
      ),
    );
    return fake;
  }

  group('skaičiai', () {
    test('grupių dydžiai', () {
      expect(rotationGroupSizes(4), [4]);
      expect(rotationGroupSizes(6), [6]);
      expect(rotationGroupSizes(7), [7]);
      expect(rotationGroupSizes(11), [6, 5]);
      expect(rotationGroupSizes(13), [5, 4, 4]);
      for (var n = 4; n < 200; n++) {
        final sizes = rotationGroupSizes(n);
        expect(sizes.fold(0, (a, b) => a + b), n);
        expect(sizes.every((s) => s >= 4 && s <= 7), isTrue);
      }
    });

    test('visi mačai su finaliniu ratu', () {
      expect(rotationTotalGames({}, 12), 27);
      expect(rotationTotalGames({}, 6), 18);
      expect(rotationTotalGames({}, 3), 0);
    });

    test('registruojamasi po vieną net 2v2 turnyre', () {
      final t = {'format_code': '2v2'};
      expect(TournamentFormatUtils.requiresTeamRegistration(t), isTrue);
      expect(
        TournamentFormatUtils.requiresTeamRegistration({
          ...t,
          'stages_config': [_config],
        }),
        isFalse,
      );
    });

    test('per mažai dalyvių', () {
      expect(
        stageProblems([_config], {'r': StageFlow.of(_config, 3)})['r'],
        ['Besikeičiančioms poroms reikia bent 4 dalyvių.'],
      );
    });
  });

  test('ko laukiama iš žaidėjo', () {
    bool needs(Map<String, dynamic> more, [String user = 'a']) =>
        RotationMeeting(_meeting(more)).needsAction(user, _now);
    final later = _iso(_now.add(const Duration(days: 1)));
    expect(needs({}), isTrue);
    expect(needs({'stage_mode': 'Organizatorius (Veda viską)'}), isFalse);
    expect(needs({'scheduled_time': later, 'agreed': true}), isFalse);
    final proposal = {
      'proposed_time': later,
      'proposed_location': 'SEB',
      'proposed_by': 'a',
    };
    expect(needs(proposal), isFalse);
    expect(needs(proposal, 'b'), isTrue);
    expect(
      needs({'scheduled_time': _iso(_now.subtract(const Duration(hours: 3)))}),
      isTrue,
    );
    expect(needs({'status': 'waiting', 'submitted_by': 'b'}), isTrue);
  });

  test('vietos ir XP iš asmeninės lentelės', () {
    final list = computePlacements(
      stages: [_config],
      participants: [
        for (final id in ['a', 'b', 'c', 'x'])
          {'id': 'p$id', 'user_id': id, 'team_name': id},
      ],
      matches: const [],
      rotation: [
        _stage(table: [_row('b', 1, 3, 3), _row('a', 2, 3, 0), _row('c', 2, 3, 0)]),
      ],
    );
    expect(
      {for (final p in list) p.userId: (p.place, p.earnedXp)},
      {'b': (1, 25), 'a': (2, 10), 'c': (2, 10), 'x': (null, 0)},
    );
  });

  test('organizatoriaus apžvalga', () {
    OrganizerOverview of(String status) => OrganizerOverview.of(
          closed: false,
          stages: [_config],
          matches: rotationAsMatches([
            _stage(meetings: [_meeting({'status': status})]),
          ]),
          participants: [
            for (final id in ['a', 'b', 'c', 'd']) {'user_id': id},
          ],
          divisions: const ['Visi'],
          hasFee: false,
          now: _now,
        );
    expect(of('open').step, OrganizerStep.playMatches);
    expect(of('disputed').disputed, hasLength(1));
    expect(of('completed').step, OrganizerStep.finish);
    expect(of('completed').notPlayed, isEmpty);
  });

  testWidgets('peržiūra prieš sudarant', (tester) async {
    await show(
      tester,
      MatchPlanView(
        plan: MatchPlan(
          tournamentId: 't',
          fingerprint: '',
          draws: [
            StageDraw(_config, const [],
                rotating: [for (var i = 0; i < 9; i++) 'p$i']),
          ],
          rotation: [
            _stage(meetings: [
              _meeting({
                'status': 'completed',
                'games': [
                  {'a': ['a', 'b'], 'b': ['c', 'd'], 's': [16, 8]},
                ],
              }),
            ]),
          ],
        ),
        nameOf: (id) => '$id',
      ),
    );
    expect(find.text('Pirmas ratas: 2 grupės po 4–5'), findsOneWidget);
    expect(find.text('9 dalyviai, 8 mačai'), findsOneWidget);
    expect(find.textContaining('iš jų 1 jau su'), findsOneWidget);
  });

  testWidgets('siūlomas laikas: atsakymas', (tester) async {
    final when = _iso(_now.add(const Duration(days: 1)));
    final fake = await card(tester, _meeting({
      'proposed_time': when,
      'proposed_location': 'SEB 2',
      'proposed_by': 'b',
    }));
    expect(find.textContaining('SEB 2'), findsOneWidget);
    expect(find.textContaining('Laukiama atsakymo: jūsų'), findsOneWidget);
    await tester.tap(find.text('Tinka'));
    await tester.pumpAndSettle();
    expect(fake.log, ['answer true $when', 'changed']);
    expect(find.textContaining('+20 XP'), findsOneWidget);
  });

  testWidgets('rezultatų įvedimas', (tester) async {
    final fake = await card(tester, _meeting());
    await tester.tap(find.text('Įvesti rezultatus'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(6));
    final send = find.text('Siųsti kitiems patvirtinti');
    await tester.tap(send);
    await tester.pump();
    expect(find.text('Įveskite bent vieno mačo rezultatą.'), findsOneWidget);
    await tester.enterText(fields.at(0), '16');
    await tester.tap(send);
    await tester.pump();
    expect(find.textContaining('1 mačas. Įveskite abiejų'), findsOneWidget);
    await tester.enterText(fields.at(1), '8');
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(fake.log, ['submit false [[(16, 8)], null, null]', 'changed']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('setais: atsiranda trečias setas, siunčiami visi', (tester) async {
    final fake = await card(tester, _meeting({
      'scoring': const MatchScoring.sets(setsToWin: 2, lastSetTo: 10).toStage(),
      'games': [
        {'a': ['a', 'b'], 'b': ['c', 'd'], 's': null},
      ],
    }));
    expect(find.textContaining('Iki 2 laimėtų setų'), findsOneWidget);
    await tester.tap(find.text('Įvesti rezultatus'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(4));
    for (final (i, v) in ['6', '3', '4', '6'].indexed) {
      await tester.enterText(fields.at(i), v);
      await tester.pump();
    }
    expect(fields, findsNWidgets(6));
    await tester.enterText(fields.at(2), '10');
    await tester.enterText(fields.at(5), '7');
    await tester.tap(find.text('Siųsti kitiems patvirtinti'));
    await tester.pumpAndSettle();
    expect(fake.log.first, 'submit true [[(6, 4), (3, 6), (10, 7)]]');
    expect(tester.takeException(), isNull);
  });

  testWidgets('baigtas mačas setais, mano pora viršuje', (tester) async {
    await card(tester, _meeting({
      'status': 'completed',
      'games': [
        {'a': ['a', 'b'], 'b': ['c', 'd'], 's': [1, 2], 'sets': [[6, 4], [3, 6], [7, 10]]},
      ],
    }), user: 'd');
    final top = tester.getTopLeft(find.text('Cezaris ir Daiva')).dy;
    expect(top, lessThan(tester.getTopLeft(find.text('Austėja ir Benas')).dy));
    expect(find.text('10'), findsOneWidget);
  });

  testWidgets('tvirtina kiti, ne įvedęs', (tester) async {
    Map<String, dynamic> waiting(String by) => _meeting({
          'status': 'waiting',
          'submitted_by': by,
          'confirm_until': _iso(_now.add(const Duration(hours: 1))),
          'players': [
            for (final id in ['a', 'b', 'c', 'd'])
              {'id': id, 'name': id, 'confirmed': id == by},
          ],
        });
    await card(tester, waiting('a'));
    expect(find.text('Patvirtinti'), findsNothing);
    expect(find.text('Įvesti rezultatus'), findsNothing);
    final fake = await card(tester, waiting('b'));
    await tester.tap(find.text('Patvirtinti'));
    await tester.pumpAndSettle();
    expect(fake.log.first, 'confirm');
  });

  testWidgets('svetimoje grupėje veiksmų nėra', (tester) async {
    await card(tester, _meeting(), user: 'x');
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('organizatorius pakeičia žaidėją', (tester) async {
    final fake = await card(tester, _meeting(), user: 'org', organizer: true);
    expect(find.text('Skirti laiką'), findsOneWidget);
    await tester.tap(find.text('Pakeisti žaidėją'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Benas').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zita').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pakeisti'));
    await tester.pumpAndSettle();
    expect(fake.log.first, 'replace b z');
  });

  testWidgets('organizatorius ar padėjėjas savo grupėje tvirtina', (tester) async {
    await card(tester, _meeting({'status': 'waiting', 'submitted_by': 'b'}),
        organizer: true);
    expect(find.text('Įvesti rezultatus'), findsNothing);
    expect(find.text('Patvirtinti'), findsOneWidget);
  });

  testWidgets('organizatorius savo grupėje – žaidėjas', (tester) async {
    final fake = await card(tester, _meeting(), organizer: true);
    expect(find.text('Skirti laiką'), findsOneWidget);
    await tester.tap(find.text('Įvesti rezultatus'));
    await tester.pumpAndSettle();
    expect(find.text('Siųsti kitiems patvirtinti'), findsOneWidget);
    expect(find.text('Išsaugoti rezultatus'), findsNothing);
    expect(fake.log, isEmpty);

    Future<int> buttons(String status, String user) async {
      await tester.pumpWidget(const SizedBox());
      await card(
        tester,
        _meeting({
          'status': status,
          'games': [
            {'a': ['a', 'b'], 'b': ['c', 'd'], 's': [16, 8]},
          ],
        }),
        user: user,
        organizer: true,
      );
      return find.text('Taisyti rezultatus').evaluate().length;
    }

    expect(await buttons('completed', 'a'), 0);
    expect(await buttons('waiting', 'a'), 0);
    expect(await buttons('disputed', 'a'), 1);
    expect(await buttons('completed', 'org'), 1);
  });

  test('pradžios lange rodomi baigti ratai', () {
    Map<String, dynamic> shown(Map<String, ({int done, int rounds})> r) {
      final row = <String, dynamic>{
        'tournament_id': 't',
        'tournaments': {'stages_config': [_config]},
      };
      HomeDashboardData.enrichTournamentProgress(
          myTournaments: [row], allMatches: const [], rotation: r);
      return row;
    }

    final half = shown({'t': (done: 1, rounds: 2)});
    expect(half['calculated_progress'], 0.5);
    expect(half['status_text'], 'Baigta ratų: 1 iš 2');
    expect(shown(const {})['calculated_progress'], 0.0);
  });

  testWidgets('ratai, mano grupė ir kitas ratas', (tester) async {
    final stage = _stage(round: 2, meetings: [
      _meeting({'id': 'm3', 'round': 2, 'num': 1, 'players': const []}),
      _meeting({'id': 'm2', 'round': 2, 'num': 2}),
      _meeting({'id': 'm1'}),
    ]);
    Widget view(_Fake fake, {required bool organizer}) => RotationView(
          key: UniqueKey(),
          tournamentId: 't',
          stages: [_config],
          userId: 'a',
          organizer: organizer,
          service: fake,
        );
    await show(tester, view(_Fake([stage]), organizer: false));
    // Ir nesužaista pirmo rato grupė.
    expect(find.text('Mano grupės'), findsOneWidget);
    expect(find.byType(RotationCard), findsNWidgets(3));
    expect(find.text('Pradėti kitą ratą dabar'), findsNothing);

    final fake = _Fake([stage]);
    await show(tester, view(fake, organizer: true));
    await tester.tap(find.text('Pradėti kitą ratą dabar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('nebaigusių grupių: 2'), findsOneWidget);
    await tester.tap(find.text('Pradėti'));
    await tester.pumpAndSettle();
    expect(fake.log, ['next']);
  });

  testWidgets('asmeninė lentelė', (tester) async {
    await show(
      tester,
      RotationView(
        tournamentId: 't',
        stages: [_config],
        userId: 'a',
        show: RotationShow.table,
        service: _Fake([
          _stage(table: [_row('a', 1, 3, 2), _row('b', 2, 1, 0)]),
        ]),
      ),
    );
    expect(find.text('10,5'), findsNWidgets(2));
    expect(find.textContaining('mažiau nei 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('lentelė po finalo: vietas lemia finalas', (tester) async {
    RotationStage stage(String status) => RotationStage({
          'stage': 'r',
          'round': 2,
          'rounds': 2,
          'min_games': 3,
          'scoring': {
            'scoring': 'sets',
            'sets_to_win': 2,
            'set_to': 6,
            'last_set_to': 10,
            'set_unit': 'games',
          },
          'meetings': [
            _meeting({
              'round': 2,
              'is_final': true,
              'status': status,
              'games': [
                {'a': ['a', 'b'], 'b': ['c', 'd'], 's': [2, 0], 'sets': [[6, 4], [7, 6]]},
                {'a': ['a', 'c'], 'b': ['b', 'd'], 's': [0, 2], 'sets': [[3, 6], [2, 6]]},
                {'a': ['a', 'd'], 'b': ['b', 'c'], 's': [1, 2], 'sets': [[5, 7], [6, 2], [8, 10]]},
              ],
            }),
          ],
          'table': [
            _row('b', 1, 6, 6),
            _row('d', 2, 6, 2),
            _row('a', 3, 6, 4),
            _row('c', 4, 6, 2),
            _row('e', 5, 6, 4),
          ],
        });
    // Lemiamas setas iki 10 – kaip 1:0.
    expect(stage('completed').finalResults, {
      'a': (games: 3, wins: 1, points: 29, against: 32),
      'b': (games: 3, wins: 3, points: 35, against: 26),
      'c': (games: 3, wins: 1, points: 25, against: 36),
      'd': (games: 3, wins: 1, points: 33, against: 28),
    });
    Future<void> table(String status) => show(
          tester,
          RotationView(
            key: ValueKey(status),
            tournamentId: 't',
            stages: [_config],
            userId: 'e',
            show: RotationShow.table,
            service: _Fake([stage(status)]),
          ),
        );
    await table('open');
    expect(find.text('Pirmas vietas lems finalas.'), findsOneWidget);
    expect(find.text('Kitos vietos'), findsNothing);
    await table('completed');
    expect(find.text('Finalas'), findsOneWidget);
    expect(find.text('Kitos vietos'), findsOneWidget);
    expect(find.text('3 iš 3'), findsOneWidget);
    expect(find.text('laimėta finale'), findsNWidgets(4));
    expect(find.text('Geimai 33:28 (+5)'), findsOneWidget);
    expect(find.text('Visame turnyre 4 iš 6'), findsOneWidget);
    expect(find.textContaining('tik finalo mačai'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('etapo nustatymai', (tester) async {
    final stage = {..._config};
    await show(
      tester,
      SingleChildScrollView(
        child: StatefulBuilder(
          builder: (context, setState) => StageSettingsCard(
            stage: stage,
            stages: [stage],
            flow: StageFlow.of(stage, 12),
            sport: 'Tenisas',
            started: false,
            closed: false,
            initiallyOpen: true,
            onChanged: () => setState(() {}),
            onDelete: () {},
            onPickDate: (_) {},
            onCreateTarget: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Kur eina geriausi?'), findsNothing);
    await tester.tap(find.byTooltip('Daugiau').first);
    await tester.tap(find.text('Paskutinis ratas – finalas'));
    await tester.pump();
    expect((stage['rotation_rounds'], stage['rotation_final']), (4, false));
    expect(find.textContaining('4 ratai po 7 dienas'), findsOneWidget);
    // Iš pradžių taškais; perjungus – vienas seto dydžio mačas.
    expect(MatchScoring.of(stage, sport: 'Tenisas').sets, isFalse);
    await tester.tap(find.text('Taškais, pvz. 16 : 8'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Setais, pagal sporto taisykles').last);
    await tester.pumpAndSettle();
    expect((stage['scoring'], stage['sets_to_win'], stage['set_to']),
        ('sets', 1, 6));
    expect(find.text('Vienas setas iki 6 geimų.'), findsOneWidget);
    expect(find.textContaining('laimėtų mačų dalis'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
