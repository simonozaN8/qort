import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sporto_projektas/features/admin/dispute_resolution_dialog.dart';
import 'package:sporto_projektas/features/admin/match_schedule_dialog.dart';
import 'package:sporto_projektas/features/admin/organizer_matches_view.dart';
import 'package:sporto_projektas/features/admin/organizer_overview.dart';
import 'package:sporto_projektas/features/admin/organizer_participants_view.dart';
import 'package:sporto_projektas/features/tournament/match_score_dialog.dart';
import 'package:sporto_projektas/features/tournament/match_scoring.dart';

void main() {
  setUpAll(() => initializeDateFormatting());
  final now = DateTime(2026, 12, 22, 12);
  const names = {'1': 'Ąžuolas', '2': 'Beata', '3': 'Cezaris', '4': 'Domas'};
  String nameOf(dynamic id) => names[id] ?? '?';

  Map<String, dynamic> stage(String id, String mode) => {
        'id': id,
        'name': 'Etapas $id',
        'division': 'Visi',
        'format': 'Round Robin (Grupės)',
        'advance_to': 'none',
        'drop_to': 'none',
        'scheduling_type': mode,
      };
  final stages = [stage('g', 'Tik Žaidėjai'), stage('f', 'Organizatorius')];

  Map<String, dynamic> match(
    String id,
    String a,
    String? b,
    String status, {
    DateTime? time,
    String stage = 'g',
    String? venue,
  }) =>
      {
        'id': id,
        'stage': stage,
        'player1_id': a,
        'player2_id': b,
        'status': status,
        'scheduled_time': time?.toUtc().toIso8601String(),
        'venue_name': venue,
        'round': 1,
      };

  final matches = [
    match('done', '1', '2', 'completed'),
    match('late', '1', '3', 'pending',
        time: now.subtract(const Duration(hours: 5)), venue: '1'),
    match('soon', '2', '3', 'pending',
        time: now.add(const Duration(hours: 2)), venue: '2'),
    match('free', '1', '4', 'pending'),
    match('wait', '2', '4', 'played_waiting'),
    match('fight', '3', '4', 'disputed'),
    match('orgFree', '1', '2', 'pending', stage: 'f'),
    match('unknown', '1', null, 'pending', stage: 'f'),
  ];
  final participants = [
    for (final e in names.entries)
      <String, dynamic>{
        'id': 'p${e.key}',
        'user_id': e.key,
        'team_name': e.value,
        'payment_status': e.key == '1' ? 'paid' : 'unpaid',
        'is_checked_in': e.key == '1',
      },
  ];
  OrganizerOverview overview({bool closed = false}) => OrganizerOverview.of(
        closed: closed,
        stages: stages,
        matches: matches,
        participants: participants,
        divisions: ['Visi'],
        hasFee: true,
        now: now,
      );

  List<Object?> ids(Iterable<Map> rows) => [for (final r in rows) r['id']];

  test('filtrai atrenka tinkamus mačus', () {
    List<Object?> of(MatchFilter f) => ids(f.of(overview(), matches, now));
    expect(of(MatchFilter.open),
        ['late', 'soon', 'free', 'wait', 'fight', 'orgFree']);
    expect(of(MatchFilter.today), ['late', 'soon']);
    expect(of(MatchFilter.overdue), ['late']);
    expect(of(MatchFilter.unscheduled), ['free', 'orgFree']);
    expect(of(MatchFilter.unconfirmed), ['wait']);
    expect(of(MatchFilter.disputed), ['fight']);
    expect(of(MatchFilter.done), ['done']);
  });

  test('primenama tik tada, kai žaidėjas gali ką nors padaryti', () {
    expect(ids(matches.where((m) => canRemindMatch(m, stages, now))),
        ['late', 'soon', 'free', 'wait']);
  });

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(390, 3200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  testWidgets('mačų langas: paieška, aikštelė, veiksmai', (t) async {
    phone(t);
    final log = <String>[];
    var filter = MatchFilter.open;
    Widget app({bool closed = false}) => MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, set) => OrganizerMatchesView(
                overview: overview(closed: closed),
                matches: matches,
                stages: stages,
                nameOf: nameOf,
                venueType: 'Kortas',
                now: now,
                closed: closed,
                filter: filter,
                onFilter: (f) => set(() => filter = f),
                onResult: (m) => log.add('result ${m['id']}'),
                onSchedule: (m) => log.add('time ${m['id']}'),
                onDispute: (m) => log.add('dispute ${m['id']}'),
                onRemind: (l) => log.add('remind ${ids(l)}'),
              ),
            ),
          ),
        );
    await t.pumpWidget(app());
    // Anksčiausias mačas viršuje.
    await t.tap(find.text('Įvesti rezultatą').first);
    await t.tap(find.text('Spręsti ginčą'));
    await t.tap(find.text('Skirti laiką').first);
    expect(log, ['result late', 'dispute fight', 'time free']);

    log.clear();
    await t.tap(find.text('Laukia patvirtinimo 1'));
    await t.pump();
    await t.tap(find.text('Priminti'));
    expect(log, ['remind [wait]']);

    await t.tap(find.text('Visi 8'));
    await t.pump();
    await t.enterText(find.byType(TextField), 'ąžuol');
    await t.pump();
    expect(find.text('Ąžuolas'), findsNWidgets(5));
    await t.enterText(find.byType(TextField), '');
    await t.tap(find.text('Kortas: visi'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kortas 2').last);
    await t.pumpAndSettle();
    expect(find.text('Beata'), findsOneWidget);
    expect(find.text('Ąžuolas'), findsNothing);

    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(app(closed: true));
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('dalyvių langas: atvykimas, mokėjimas, priminimas', (t) async {
    phone(t);
    final log = <String>[];
    var filter = ParticipantFilter.all;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, set) => OrganizerParticipantsView(
            overview: overview(),
            participants: participants,
            matches: matches,
            divisions: const ['Visi'],
            injuredIds: const {'2'},
            hasFee: true,
            closed: false,
            filter: filter,
            onFilter: (f) => set(() => filter = f),
            onAction: (a, x) => log.add('$a ${x['id']}'),
            onRemindPayment: (l) => log.add('remind ${ids(l)}'),
            onDivisions: () {},
          ),
        ),
      ),
    ));
    expect(find.text('Sužaista 1 iš 5 · Sumokėjo'), findsOneWidget);
    expect(find.text('Traumuoti 1'), findsOneWidget);
    await t.tap(find.text('Nesumokėjo 3'));
    await t.pump();
    expect(find.text('Ąžuolas'), findsNothing);
    await t.tap(find.text('Žymėti, kad atvyko').first);
    await t.tap(find.text('Gauta grynais').first);
    await t.tap(find.text('Priminti').first);
    await t.tap(find.text('Priminti apie mokestį visiems: 3'));
    expect(log, [
      'toggle_checkin p2',
      'toggle_payment p2',
      'remind [p2]',
      'remind [p2, p3, p4]',
    ]);
  });

  testWidgets('ginčo lange matomas įvestas rezultatas', (t) async {
    phone(t);
    DisputeChoice? choice;
    Future<void> open(Map<String, dynamic> m) async {
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async => choice = await showDisputeResolutionDialog(
              c,
              match: m,
              nameOf: nameOf,
            ),
            child: const Text('atidaryti'),
          ),
        ),
      ));
      await t.tap(find.text('atidaryti'));
      await t.pumpAndSettle();
    }

    await open({
      ...matches[5],
      'score_p1': '2',
      'score_p2': '1',
      'match_details': {'score_str': '6:4, 3:6, 7:5', 'entered_by': '3'},
      'dispute_by_user_id': '4',
      'dispute_reason': 'Trečias setas buvo mano',
    });
    expect(find.text('Rezultatą įvedė Cezaris'), findsOneWidget);
    expect(find.text('2:1 (6:4, 3:6, 7:5)'), findsOneWidget);
    expect(find.text('Skundžia Domas'), findsOneWidget);
    await t.tap(find.text('Palikti 2:1'));
    await t.pumpAndSettle();
    expect(choice, DisputeChoice.keep);

    await open(matches[5]);
    expect(find.text('Rezultato nėra'), findsOneWidget);
    expect(find.textContaining('Palikti'), findsNothing);
  });

  testWidgets('tuščias rezultatas neišsaugomas kaip 0:0', (t) async {
    phone(t);
    MatchScore? score;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () async => score = await showMatchScoreDialog(
            c,
            p1Name: 'A',
            p2Name: 'B',
            scoring: MatchScoring.ofSport('Tenisas'),
            finalSay: true,
          ),
          child: const Text('atidaryti'),
        ),
      ),
    ));
    await t.tap(find.text('atidaryti'));
    await t.pumpAndSettle();
    final save = find.text('Išsaugoti rezultatą');
    await t.tap(save);
    await t.pumpAndSettle();
    expect(find.text('Įveskite rezultatą.'), findsOneWidget);
    // Laukai eina eilutėmis: A pusės setai, tada B.
    Future<void> set(int i, String a, String b) async {
      final n = find.byType(TextField).evaluate().length ~/ 2;
      await t.enterText(find.byType(TextField).at(i), a);
      await t.enterText(find.byType(TextField).at(n + i), b);
      await t.pump();
    }

    await set(0, '6', '4');
    await set(1, '3', '6');
    expect(find.byType(TextField), findsNWidgets(6));
    await t.tap(save);
    await t.pump();
    expect(find.text('Šiame mače turi būti laimėtojas.'), findsOneWidget);
    // Neįprastas setas perklausiamas, bet įrašomas.
    await set(2, '5', '2');
    await t.tap(save);
    await t.pump();
    expect(find.textContaining('neįprastas seto rezultatas'), findsOneWidget);
    await t.tap(find.text('Siųsti vis tiek'));
    await t.pumpAndSettle();
    expect(score, (p1: 2, p2: 1, sets: '6:4, 3:6, 5:2'));
  });

  testWidgets('data be laiko neišsaugoma tylomis', (t) async {
    phone(t);
    Map<String, dynamic>? changes;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () async => changes = await showMatchScheduleDialog(
            c,
            match: matches[3],
            nameOf: nameOf,
            venueType: 'Kortas',
          ),
          child: const Text('atidaryti'),
        ),
      ),
    ));
    await t.tap(find.text('atidaryti'));
    await t.pumpAndSettle();
    await t.tap(find.text('Data'));
    await t.pumpAndSettle();
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    await t.tap(find.text('IŠSAUGOTI'));
    await t.pumpAndSettle();
    expect(find.text('Pasirinkite ir datą, ir laiką.'), findsOneWidget);
    await t.tap(find.text('Laikas'));
    await t.pumpAndSettle();
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    await t.tap(find.text('IŠSAUGOTI'));
    await t.pumpAndSettle();
    expect(changes?['scheduled_time'], isNotNull);
  });
}
