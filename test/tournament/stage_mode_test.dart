import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/schedule_tab.dart';
import 'package:sporto_projektas/features/tournament/stage_mode.dart';

void main() {
  Map<String, dynamic> stage(String id, String? type, [String format = 'RR']) =>
      {'id': id, 'name': id, 'format': format, 'scheduling_type': type};

  Map<String, dynamic> match(String stage, String status) => {
        'id': '$stage-$status',
        'stage': stage,
        'status': status,
        'player1_id': 'me',
        'player2_id': 'other',
      };

  test('atpažįsta režimus, taip pat senąjį „Mišrus“', () {
    expect(StageMode.of(null), StageMode.players);
    expect(StageMode.of(stage('a', null)), StageMode.players);
    expect(
      StageMode.of(stage('a', 'Mišrus (Org. nuo Atkrintamųjų)')),
      StageMode.mixed,
    );
    for (final mode in StageMode.values) {
      expect(StageMode.of(stage('a', mode.label)), mode);
    }
  });

  test('kiekvienas etapas turi savo režimą, piramidė — taip pat', () {
    final stages = [
      stage('g', StageMode.players.label),
      stage('f', StageMode.organizer.label),
      stage('l', StageMode.mixed.label, 'Ladder (Piramidė)'),
    ];
    StageMode of(String s) => StageMode.ofMatch(match(s, 'pending'), stages);
    expect([of('g'), of('f'), of('ladder')],
        [StageMode.players, StageMode.organizer, StageMode.mixed]);
  });

  Future<void> show(
    WidgetTester t,
    StageMode mode,
    String status, {
    bool organizer = false,
    void Function(Map<String, dynamic>)? onEnter,
  }) =>
      t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ScheduleTab(
            key: UniqueKey(),
            matches: [match('s', status)],
            participants: const [],
            stages: [stage('s', mode.label)],
            currentUserId: organizer ? 'org' : 'me',
            isAdmin: organizer,
            onEnterScore: onEnter ?? (_) {},
            onConfirmScore: (_) {},
            onDisputeScore: (_) {},
          ),
        ),
      ));

  testWidgets('kas gali įvesti rezultatą', (t) async {
    t.view.physicalSize = const Size(500, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final player = find.text('ĮVESTI REZULTATĄ');
    for (final (mode, status, can) in [
      (StageMode.players, 'pending', false),
      (StageMode.players, 'active', true),
      (StageMode.mixed, 'pending', true),
      (StageMode.mixed, 'active', true),
      (StageMode.organizer, 'pending', false),
      (StageMode.organizer, 'active', false),
    ]) {
      await show(t, mode, status);
      await t.pump();
      expect(player, can ? findsOneWidget : findsNothing,
          reason: '$mode $status');
      await show(t, mode, status, organizer: true);
      await t.pump();
      expect(find.text('Įvesti Rezultatą'), findsOneWidget);
    }

    var entered = 0;
    await show(t, StageMode.mixed, 'pending', onEnter: (_) => entered++);
    await t.pump();
    await t.tap(player);
    expect(entered, 1);
  });
}
