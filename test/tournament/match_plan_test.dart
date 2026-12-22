import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/admin/match_plan_view.dart';
import 'package:sporto_projektas/features/admin/stage_handover_screen.dart';
import 'package:sporto_projektas/features/tournament/match_plan.dart';

void main() {
  const names = {'1': 'Ąžuolas', '2': 'Beata', '3': 'Cezaris', '4': 'Domas'};
  final people = [
    for (final e in names.entries)
      <String, dynamic>{
        'user_id': e.key,
        'team_name': e.value,
        'is_checked_in': e.key != '4',
        'is_injured': e.key == '2',
      },
  ];
  Map<String, dynamic> match(String? a, String? b,
          {String status = 'pending', String? group, int round = 1}) =>
      {
        'player1_id': a,
        'player2_id': b,
        'status': status,
        'round': round,
        'group_name': group,
        if (a != null && b == null) 'match_details': {'score_str': 'BYE'},
      };
  const groupStage = {
    'id': 'g',
    'name': 'Grupės',
    'format': 'Round Robin (Grupės)',
    'advance_to': 'f',
    'drop_to': 'c',
  };
  const stages = [
    groupStage,
    {'id': 'f', 'name': 'Finalai', 'format': 'Single Elimination'},
    {'id': 'c', 'name': 'Paguoda', 'format': 'Paguodos turnyras'},
  ];
  final bracket = StageDraw(stages[1], [
    match('1', null, status: 'completed'),
    match('2', '3'),
    match('1', null, round: 2)..remove('match_details'),
  ]);

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(360, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  MatchPlan plan({
    List<StageDraw>? draws,
    List<Map<String, dynamic>> replaced = const [],
    List<String> waiting = const [],
  }) =>
      MatchPlan(
        tournamentId: 't',
        draws: draws ?? [bracket],
        replaced: replaced,
        waiting: waiting,
        fingerprint: '',
      );

  Future<void> open(WidgetTester t, Widget screen, void Function(Object?) done) =>
      t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async => done(
              await Navigator.push(
                c,
                MaterialPageRoute(builder: (_) => screen),
              ),
            ),
            child: const Text('atidaryti'),
          ),
        ),
      ));

  test('mačų skaičiaus galūnės', () {
    expect([for (final n in [1, 2, 10, 11, 21, 112]) matchesToDraw(n)], [
      '1 mačą', '2 mačus', '10 mačų', '11 mačų', '21 mačą', '112 mačų', //
    ]);
  });

  testWidgets('mačų peržiūra rodo poras ir įrašo būtent rodytą planą',
      (t) async {
    phone(t);
    final plans = [
      plan(replaced: [
        match('1', '2', status: 'completed'),
        match('3', '4'),
      ]),
      plan(),
      plan(draws: [
        StageDraw(groupStage, [match('1', '2', group: 'Grupė A')]),
      ]),
    ];
    var loaded = 0;
    MatchPlan? saved;
    Object? result;
    await open(
      t,
      MatchPlanScreen(
        participants: people,
        load: () async => plans[loaded++],
        commit: (p) async {
          if (p == plans[1]) throw const MatchPlanOutdated();
          saved = p;
        },
      ),
      (r) => result = r,
    );
    await t.tap(find.text('atidaryti'));
    await t.pumpAndSettle();
    expect(find.textContaining('iš jų 1 jau su rezultatais'), findsOneWidget);
    expect(find.text('Ąžuolas – be varžovo, eina toliau'), findsOneWidget);
    expect(find.text('Beata – Cezaris'), findsOneWidget);
    expect(find.textContaining('Neatvyko, bet į mačus įtraukti (1): Domas'),
        findsOneWidget);

    await t.tap(find.text('Maišyti iš naujo'));
    await t.pumpAndSettle();
    expect(saved, isNull);
    // Duomenims pasikeitus rodomas naujas planas, o ne įrašomas senas.
    await t.tap(find.text('Sudaryti 2 mačus'));
    await t.pumpAndSettle();
    expect(find.textContaining('duomenys pasikeitė'), findsOneWidget);
    expect(find.text('Ąžuolas, Beata'), findsOneWidget);
    await t.tap(find.text('Sudaryti 1 mačą'));
    await t.pumpAndSettle();
    expect(saved, plans[2]);
    expect(result, plans[2]);
  });

  testWidgets('perduodant matoma, kas kur eina, ir galima perkelti', (t) async {
    phone(t);
    Map<String, dynamic> row(String id) =>
        {'user_id': id, 'name': names[id], 'group': 'Grupė A', 'points': 3};
    (List<dynamic>, List<dynamic>)? asked;
    MatchPlan? saved;
    Object? result;
    await open(
      t,
      StageHandoverScreen(
        stage: groupStage,
        stages: stages,
        load: () async => HandoverData(
          qualified: [row('1'), row('2')],
          eliminated: [row('3'), row('4')],
          matches: [
            match('1', '2', status: 'completed'),
            match('3', '4', status: 'played_waiting'),
          ],
          participants: people,
        ),
        plan: (a, d) async {
          asked = ([...a], [...d]);
          return plan();
        },
        commit: (p) async => saved = p,
      ),
      (r) => result = r,
    );
    await t.tap(find.text('atidaryti'));
    await t.pumpAndSettle();
    expect(find.text('Į etapą „Finalai“: 2'), findsOneWidget);
    expect(find.text('Į etapą „Paguoda“: 2'), findsOneWidget);
    expect(find.textContaining('nepatvirtinta: 1'), findsOneWidget);
    expect(find.textContaining('Cezaris – Domas (laukia patvirtinimo)'),
        findsOneWidget);
    expect(find.textContaining('Traumuoti: Beata'), findsOneWidget);

    // Domas nebežaidžia, Cezaris keliamas į finalus.
    await t.tap(find.text('Perkelti').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Toliau nežaidžia').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Perkelti').at(2));
    await t.pumpAndSettle();
    await t.tap(find.text('Į etapą „Finalai“').last);
    await t.pumpAndSettle();
    expect(find.text('Į etapą „Finalai“: 3'), findsOneWidget);
    expect(find.text('Toliau nežaidžia: 1'), findsOneWidget);

    await t.tap(find.text('Toliau: peržiūrėti poras'));
    await t.pumpAndSettle();
    expect([for (final p in asked!.$1) p['user_id']], ['1', '2', '3']);
    expect(asked!.$2, isEmpty);
    expect(saved, isNull);
    // „Atgal“ grąžina prie sąrašų, o ne uždaro.
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Į etapą „Finalai“: 3'), findsOneWidget);
    await t.tap(find.text('Toliau: peržiūrėti poras'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Perduoti ir sudaryti'));
    await t.pumpAndSettle();
    expect(saved, isNotNull);
    expect(result, saved);
  });
}
