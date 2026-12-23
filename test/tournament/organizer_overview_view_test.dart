import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/admin/organizer_overview.dart';
import 'package:sporto_projektas/features/admin/organizer_overview_view.dart';

void main() {
  final now = DateTime(2026, 12, 22, 12);

  Map<String, dynamic> match(String stage, String a, String b, String status) =>
      {
        'stage': stage,
        'group_name': 'A',
        'player1_id': a,
        'player2_id': b,
        'status': status,
      };

  testWidgets('rodo žingsnį, dėmesio sąrašą ir leidžia nelaukti', (t) async {
    t.view.physicalSize = const Size(375, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final overview = OrganizerOverview.of(
      closed: false,
      stages: [
        {
          'id': 'g',
          'name': 'Grupės',
          'division': 'Vyrai',
          'format': 'Round Robin (Grupės)',
          'advance_to': 'f',
          'drop_to': 'none',
        },
        {
          'id': 'f',
          'name': 'Finalai',
          'division': 'Vyrai',
          'format': 'Vieno minuso',
          'advance_to': 'none',
          'drop_to': 'none',
        },
      ],
      matches: [
        match('g', '1', '2', 'completed'),
        match('g', '1', '3', 'disputed'),
        match('g', '2', '3', 'pending'),
      ],
      participants: [
        for (final i in ['1', '2', '3'])
          {'id': i, 'user_id': i, 'payment_status': 'pending'},
      ],
      divisions: ['Vyrai'],
      hasFee: true,
      now: now,
    );
    final log = <Object?>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: OrganizerOverviewView(
            tournamentName: 'Taurė',
            overview: overview,
            now: now,
            cancelled: false,
            onStep: (step, stage) => log.add((step, stage?.id)),
            onAlert: log.add,
            onSchedule: () => log.add('laikai'),
            onBroadcast: () => log.add('pranešimas'),
            onFinish: () => log.add('pabaiga'),
          ),
        ),
      ),
    ));

    expect(find.text('3 dalyviai'), findsOneWidget);
    expect(find.text('Laukiama mačų: 2'), findsOneWidget);
    expect(find.text('Sužaista 1 iš 3'), findsOneWidget);
    expect(find.text('Neprasidėjo'), findsOneWidget);

    await t.tap(find.text('Atidaryti mačus'));
    await t.tap(find.text('Spręsti'));
    await t.tap(find.text('Nelaukti'));
    await t.tap(find.text('Užbaigti arba atšaukti turnyrą'));
    expect(log, [
      (OrganizerStep.playMatches, null),
      OrganizerAlert.disputed,
      (OrganizerStep.passOn, 'g'),
      'pabaiga',
    ]);
  });

  testWidgets('Besikeičiančių porų etape skaičiuojamos grupės', (t) async {
    final overview = OrganizerOverview.of(
      closed: false,
      stages: [
        {
          'id': 'r',
          'name': 'Poros',
          'format': 'Rotating Partners (Besikeičiančios poros)',
          'division': 'Visi',
          'advance_to': 'none',
        },
      ],
      matches: [
        {
          'id': 'm',
          'stage': 'r',
          'status': 'pending',
          'player1_id': '1',
          'player2_id': '2',
          'players': ['1', '2', '3', '4'],
        },
      ],
      participants: [
        for (final i in ['1', '2', '3', '4']) {'id': i, 'user_id': i},
      ],
      divisions: ['Visi'],
      hasFee: false,
      now: DateTime(2026, 12, 23),
    );
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: OrganizerOverviewView(
            tournamentName: 'Taurė',
            overview: overview,
            now: DateTime(2026, 12, 23),
            cancelled: false,
            onStep: (_, __) {},
            onAlert: (_) {},
            onSchedule: () {},
            onBroadcast: () {},
            onFinish: () {},
          ),
        ),
      ),
    ));
    expect(find.text('Laukiama grupių: 1'), findsOneWidget);
    expect(find.text('Sužaista grupių: 0 iš 1'), findsOneWidget);
  });

  testWidgets('baigus be RP apie RP nerašoma', (t) async {
    for (final noRp in [true, false]) {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OrganizerOverviewView(
              tournamentName: 'Taurė',
              overview: OrganizerOverview.of(
                closed: true,
                stages: const [],
                matches: const [],
                participants: const [],
                divisions: const ['Visi'],
                hasFee: false,
                now: now,
              ),
              now: now,
              cancelled: false,
              noRp: noRp,
              onStep: (_, _) {},
              onAlert: (_) {},
              onSchedule: () {},
              onBroadcast: () {},
              onFinish: () {},
            ),
          ),
        ),
      ));
      expect(find.text('Vietos patvirtintos.'),
          noRp ? findsOneWidget : findsNothing);
    }
  });
}
