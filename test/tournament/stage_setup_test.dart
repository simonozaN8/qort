import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/core/utils/tournament_stage_order.dart';
import 'package:sporto_projektas/features/admin/stage_settings_card.dart';
import 'package:sporto_projektas/features/admin/stage_template_screen.dart';
import 'package:sporto_projektas/features/tournament/stage_mode.dart';
import 'package:sporto_projektas/features/tournament/stage_setup.dart';

void main() {
  List<Map<String, dynamic>> build(StageTemplate t, [int players = 16]) =>
      StagePreset.suggested(t, players).build('Visi', 's');

  Map<String, dynamic> stage(StageKind kind, [Map<String, dynamic>? more]) => {
        ...newStage(id: 'a', name: 'A', division: 'Visi', kind: kind),
        ...?more,
      };

  group('formatas', () {
    test('įrašytas formatas atpažįstamas atgal', () {
      for (final k in StageKind.values) {
        expect(StageKind.of({'format': k.format}), k);
      }
    });

    test('senieji formatai', () {
      expect(StageKind.of({}), StageKind.groups);
      expect(StageKind.of({'format': 'Paguodos turnyras (Consolation)'}),
          StageKind.knockout);
      for (final f in [
        'Double Elimination (Dvigubo minuso)',
        'Americano',
        'Mexicano',
      ]) {
        expect(StageKind.of({'format': f}), isNull);
      }
    });
  });

  group('skaičiai', () {
    test('grupės', () {
      final f = StageFlow.of(stage(StageKind.groups, {'group_count': 4}), 16);
      expect((f.groups, f.advance, f.rest, f.matches), (4, 8, 8, 24));
    });

    test('nelygios grupės ir per daug grupių', () {
      final f = StageFlow.of(stage(StageKind.groups, {'group_count': 3}), 11);
      expect((f.advance, f.rest, f.matches), (6, 5, 15));
      final few = StageFlow.of(stage(StageKind.groups, {'group_count': 8}), 6);
      expect(few.groups, 3);
      expect(few.rest, 0);
    });

    test('atkrintamosios su vietų mačais kaip variklyje', () {
      int count(int n, String places) => StageFlow.of(
            stage(StageKind.knockout, {'playoff_places': places}),
            n,
          ).matches!;
      expect(count(7, 'Dėl 3 vietos'), 7);
      expect(count(9, 'Visas vietas (5, 7, 9...)'), 11);
      expect(count(7, 'Visas vietas (5, 7, 9...)'), 7);
      expect(count(3, 'Dėl 3 vietos'), 2);
      expect(count(16, 'Tik nugalėtoją'), 15);
    });

    test('atranka su nelyginiu skaičiumi', () {
      final f = StageFlow.of(stage(StageKind.qualifier), 9);
      expect((f.advance, f.rest, f.matches), (5, 4, 4));
    });

    test('dalyviai keliauja per etapus', () {
      final stages = build(StageTemplate.groupsFinal);
      final flows = stageFlows(stages, 16);
      expect([for (final s in stages) flows[s['id']]!.players], [16, 8, 8]);
      expect(stageProblems(stages, flows), isEmpty);
    });

    test('etapai, vedantys ratu, neužstringa', () {
      final a = {...stage(StageKind.groups), 'id': 'a', 'advance_to': 'b'};
      final b = {...stage(StageKind.groups), 'id': 'b', 'advance_to': 'a'};
      expect(stageFlows([a, b], 8), hasLength(2));
    });
  });

  group('šablonai', () {
    test('visi susieti, tinkami bet kokiam dalyvių skaičiui', () {
      for (final t in StageTemplate.values) {
        for (var n = 2; n <= 70; n++) {
          final stages = build(t, n);
          final ids = {for (final s in stages) s['id']};
          expect(ids, hasLength(stages.length));
          for (final s in stages) {
            for (final link in ['advance_to', 'drop_to']) {
              expect(ids.union({'none'}), contains(s[link]));
            }
          }
          final flows = stageFlows(stages, n);
          if (n >= 4) {
            expect(stageProblems(stages, flows), isEmpty, reason: '$t $n');
          }
          for (final s in stages) {
            for (final line in describeStage(s, stages, flows[s['id']]!)) {
              expect(line, endsWith('.'));
            }
          }
        }
      }
    });

    test('pirmi 16 į finalą, kiti 16 į paguodą', () {
      final stages = build(StageTemplate.ladderFinal, 32);
      final flow = stageFlows(stages, 32)[stages.first['id']]!;
      expect((flow.advance, flow.rest), (16, 16));
    });

    test('tvarka ekrane: grupės, paguoda, finalas', () {
      final sorted =
          TournamentStageOrder.sortedForDisplay(build(StageTemplate.groupsFinal));
      expect([for (final s in sorted) s['name']],
          ['Grupės', 'Paguodos turnyras', 'Finalas']);
    });
  });

  group('aprašymas', () {
    List<String> of(List<Map<String, dynamic>> stages, int n) =>
        describeStage(stages.first, stages,
            stageFlows(stages, n)[stages.first['id']]!);

    test('grupės su finalu ir paguoda', () {
      expect(of(build(StageTemplate.groupsFinal), 16), [
        '16 dalyvių, 4 grupės po 4: iš viso 24 mačai.',
        'Į etapą „Finalas“ eina po 2 geriausius iš grupės (iš viso 8), '
            'į etapą „Paguodos turnyras“ – kiti (8).',
      ]);
    });

    test('kol dalyvių nėra, skaičių nespėjama', () {
      final text = of(build(StageTemplate.groupsFinal), 0).join(' ');
      expect(text, startsWith('4 grupės, jose'));
      expect(text, isNot(contains('0')));
    });

    test('piramidė ir atranka', () {
      expect(of(build(StageTemplate.ladderFinal), 16).last,
          startsWith('Į etapą „Finalas“ eina 8 pirmi, '));
      expect(of(build(StageTemplate.knockoutConsolation), 16), [
        '16 dalyvių, 8 mačai.',
        'Į etapą „Finalas“ eina laimėję (8), '
            'į etapą „Paguodos turnyras“ – pralaimėję (8).',
      ]);
      expect(of(build(StageTemplate.swiss), 16).first,
          '16 dalyvių, 4 ratai: iš viso 32 mačai.');
    });
  });

  Future<void> size(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('šablono pasirinkimas grąžina nustatymus', (tester) async {
    await size(tester);
    ({StagePreset preset, bool allDivisions})? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await StageTemplateScreen.open(
            context,
            division: 'Vyrai',
            players: 16,
            existing: 1,
            otherDivisions: ['Moterys'],
          ),
          child: const Text('atidaryti'),
        ),
      ),
    ));
    await tester.tap(find.text('atidaryti'));
    await tester.pumpAndSettle();
    expect(find.text('Dabartiniai etapai bus pakeisti naujais.'),
        findsOneWidget);

    await tester.tap(find.byTooltip('Daugiau').at(1)); // grupės: 5
    await tester.tap(find.text('Kitiems – paguodos turnyras'));
    await tester.tap(find.textContaining('Moterys'));
    await tester.pump();
    await tester.tap(find.text('Naudoti: Grupės, tada finalai'));
    await tester.pumpAndSettle();
    expect(result!.allDivisions, isTrue);
    final stages = result!.preset.build('Vyrai', 'x');
    expect(stages, hasLength(2));
    expect(stages.first['group_count'], 5);
    expect(stages.first['drop_to'], 'none');
    expect(tester.takeException(), isNull);
  });

  Future<Map<String, dynamic>> card(
    WidgetTester tester,
    StageKind kind, {
    bool started = false,
    bool closed = false,
    void Function(String)? onCreate,
  }) async {
    await size(tester);
    final s = stage(kind);
    final next = {...stage(StageKind.knockout), 'id': 'b', 'name': 'B'};
    s['advance_to'] = 'b';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: StatefulBuilder(
            builder: (context, setState) => StageSettingsCard(
              stage: s,
              stages: [s, next],
              flow: StageFlow.of(s, 16),
              started: started,
              closed: closed,
              onChanged: () => setState(() {}),
              onDelete: () {},
              onPickDate: (_) {},
              onCreateTarget: onCreate ?? (_) {},
            ),
          ),
        ),
      ),
    ));
    return s;
  }

  testWidgets('kortelė: piramidėje matyti, kiek eina toliau', (tester) async {
    final s = await card(tester, StageKind.ladder);
    expect(find.text('Kiek geriausių eina toliau?'), findsNothing);
    await tester.tap(find.text('Keisti'));
    await tester.pump();
    expect(find.text('Kiek geriausių eina toliau?'), findsOneWidget);
    await tester.tap(find.byTooltip('Daugiau'));
    await tester.pump();
    expect(s['advancing_players'], 3);
    expect(find.textContaining('eina 3 pirmi'), findsOneWidget);
  });

  testWidgets('kortelė: sudarius mačus formos keisti negalima',
      (tester) async {
    final s = await card(tester, StageKind.groups, started: true);
    await tester.tap(find.text('Keisti'));
    await tester.pump();
    await tester.tap(find.byTooltip('Daugiau').first); // grupių skaičius
    await tester.pump();
    expect(s['group_count'], 2);
    expect(find.text('Ištrinti etapą'), findsNothing);
    await tester.tap(find.byTooltip('Daugiau').last); // kiek eina toliau
    expect(s['advancing_players'], 3);
  });

  testWidgets('kortelė: papildomi nustatymai ir naujas etapas',
      (tester) async {
    String? created;
    final s =
        await card(tester, StageKind.groups, onCreate: (l) => created = l);
    await tester.tap(find.text('Keisti'));
    await tester.pump();
    expect(find.text('Galimos lygiosios'), findsNothing);
    await tester.tap(find.text('Daugiau nustatymų'));
    await tester.pump();
    await tester.tap(find.text('Galimos lygiosios'));
    await tester.pump();
    expect(s['allow_ties'], isTrue);
    expect(find.text('Taškai už lygiąsias'), findsOneWidget);

    await tester.tap(find.text('Toliau nežaidžia'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Į naują etapą: paguoda').last);
    await tester.pumpAndSettle();
    expect(created, 'drop_to');

    await tester.tap(find.text('Patys dalyviai'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tik organizatorius').last);
    await tester.pumpAndSettle();
    expect(StageMode.of(s), StageMode.organizer);
    expect(tester.takeException(), isNull);
  });

  testWidgets('kortelė: baigtame turnyre tik peržiūra', (tester) async {
    await card(tester, StageKind.groups, closed: true);
    expect(find.text('Keisti'), findsNothing);
  });
}
