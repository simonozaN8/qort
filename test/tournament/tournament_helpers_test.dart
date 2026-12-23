import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/admin/organizer_matches_view.dart';
import 'package:sporto_projektas/features/admin/organizer_overview.dart';
import 'package:sporto_projektas/features/admin/organizer_overview_view.dart';
import 'package:sporto_projektas/features/admin/organizer_participants_view.dart';
import 'package:sporto_projektas/features/admin/user_permission_screen.dart';

void main() {
  final now = DateTime(2026, 12, 22, 12);
  final stages = <Map<String, dynamic>>[
    {
      'id': 'g',
      'name': 'Grupės',
      'division': 'Visi',
      'format': 'Round Robin (Grupės)',
      'advance_to': 'f',
      'drop_to': 'none',
      'scheduling_type': 'Organizatorius',
    },
    {
      'id': 'f',
      'name': 'Finalai',
      'division': 'Visi',
      'format': 'Vieno minuso',
      'advance_to': 'none',
      'drop_to': 'none',
    },
  ];
  Map<String, dynamic> match(String id, String a, String b, String status) => {
        'id': id,
        'stage': 'g',
        'group_name': 'A',
        'round': 1,
        'player1_id': a,
        'player2_id': b,
        'status': status,
      };
  final participants = [
    for (final i in ['1', '2', '3'])
      <String, dynamic>{
        'id': 'p$i',
        'user_id': i,
        'team_name': 'Žaidėjas $i',
        'payment_status': i == '1' ? 'paid' : 'unpaid',
      },
  ];
  OrganizerOverview overview(List<Map<String, dynamic>> matches) =>
      OrganizerOverview.of(
        closed: false,
        stages: stages,
        matches: matches,
        participants: participants,
        divisions: ['Visi'],
        hasFee: true,
        now: now,
      );

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(375, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  Widget screen(List<Map<String, dynamic>> matches, List<Object?> log) =>
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OrganizerOverviewView(
              key: UniqueKey(),
              tournamentName: 'Taurė',
              overview: overview(matches),
              now: now,
              cancelled: false,
              onStep: (step, _) => log.add(step),
              onAlert: log.add,
              onSchedule: () => log.add('laikai'),
              onBroadcast: () => log.add('pranešimas'),
              onFinish: () => log.add('pabaiga'),
              onHelpers: () => log.add('padėjėjai'),
              helper: true,
            ),
          ),
        ),
      );

  testWidgets('padėjėjo langas „Dabar“ turi tik mačų vedimą', (t) async {
    phone(t);
    final log = <Object?>[];
    await t.pumpWidget(screen([
      match('a', '1', '2', 'completed'),
      match('b', '1', '3', 'disputed'),
      match('c', '2', '3', 'pending'),
    ], log));
    await t.tap(find.text('Atidaryti mačus'));
    await t.tap(find.text('Spręsti'));
    await t.tap(find.text('Skirti'));
    await t.tap(find.text('Mačų laikai ir aikštelės'));
    expect(log, [
      OrganizerStep.playMatches,
      OrganizerAlert.disputed,
      OrganizerAlert.unscheduled,
      'laikai',
    ]);
    for (final hidden in [
      'Nesumokėjo: 2',
      'Nelaukti',
      'Pranešimas visiems dalyviams',
      'Padėjėjai',
      'Užbaigti arba atšaukti turnyrą',
    ]) {
      expect(find.text(hidden), findsNothing, reason: hidden);
    }
  });

  testWidgets('etapui pasibaigus padėjėjas perduoti negali', (t) async {
    phone(t);
    final done = [match('a', '1', '2', 'completed')];
    expect(overview(done).step, OrganizerStep.passOn);
    await t.pumpWidget(screen(done, []));
    expect(find.text('Laukiama organizatoriaus'), findsOneWidget);
    expect(find.byType(ElevatedButton), findsNothing);

    await t.pumpWidget(screen(const [], []));
    expect(find.text('Mačai dar nesudaryti'), findsOneWidget);
    expect(find.byType(ElevatedButton), findsNothing);
    expect(find.text('Kiti veiksmai'), findsNothing);
  });

  testWidgets('savo mačo rezultato padėjėjas pulte neveda', (t) async {
    phone(t);
    final matches = [
      match('own', '1', '2', 'pending'),
      match('ownDispute', '1', '3', 'disputed'),
      match('other', '2', '3', 'pending'),
    ];
    final log = <String>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: OrganizerMatchesView(
          overview: overview(matches),
          matches: matches,
          stages: stages,
          nameOf: (id) => 'Žaidėjas $id',
          venueType: 'Kortas',
          now: now,
          closed: false,
          filter: MatchFilter.all,
          onFilter: (_) {},
          onResult: (m) => log.add('${m['id']}'),
          onSchedule: (_) {},
          onDispute: (_) {},
          onRemind: (_) {},
          ownId: '1',
        ),
      ),
    ));
    expect(find.textContaining('Jūsų mačas'), findsNWidgets(2));
    expect(find.text('Spręsti ginčą'), findsNothing);
    await t.tap(find.text('Įvesti rezultatą'));
    expect(log, ['other']);
  });

  testWidgets('dalyvius padėjėjas tik peržiūri', (t) async {
    phone(t);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: OrganizerParticipantsView(
          overview: overview([match('a', '1', '2', 'completed')]),
          participants: participants,
          matches: const [],
          divisions: const ['Visi'],
          injuredIds: const {},
          hasFee: true,
          closed: false,
          filter: ParticipantFilter.all,
          onFilter: (_) {},
          onAction: (_, _) {},
          onRemindPayment: (_) {},
          onDivisions: () {},
          helper: true,
        ),
      ),
    ));
    expect(find.text('Žaidėjas 1'), findsOneWidget);
    expect(find.textContaining('umokėjo'), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
  });

  testWidgets('padėjėjas randamas, įjungiamas ir pašalinamas', (t) async {
    phone(t);
    final helpers = <String>{};
    await t.pumpWidget(MaterialApp(
      home: UserPermissionScreen(
        title: 'Padėjėjai',
        allowedKey: 'is_helper',
        load: (query) async => [
          if (query.isNotEmpty || helpers.contains('u1'))
            {
              'user_id': 'u1',
              'display_name': 'Ona',
              'is_helper': helpers.contains('u1'),
            },
        ],
        setAllowed: (id, on) async =>
            on ? helpers.add(id) : helpers.remove(id),
        emptyText: 'Padėjėjų dar nėra.',
        revokeTitle: 'Pašalinti padėjėją?',
        revokeText: (name) => '$name nebegalės vesti.',
        revokeAction: 'Pašalinti',
      ),
    ));
    await t.pump();
    expect(find.text('Padėjėjų dar nėra.'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'on');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(helpers, {'u1'});

    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(find.text('Ona nebegalės vesti.'), findsOneWidget);
    await t.tap(find.text('Pašalinti'));
    await t.pumpAndSettle();
    expect(helpers, isEmpty);
  });
}
