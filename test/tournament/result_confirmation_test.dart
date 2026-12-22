import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sporto_projektas/core/constants/match_constants.dart';
import 'package:sporto_projektas/core/push/push_client.dart';
import 'package:sporto_projektas/core/push/push_enable_card.dart';
import 'package:sporto_projektas/features/tournament/schedule_tab.dart';
import 'package:sporto_projektas/features/tournament/stage_mode.dart';

void main() {
  final until = DateTime.now().add(const Duration(days: 1));
  Map<String, dynamic> match(String submitter) => {
        'id': 'm',
        'tournament_id': 't',
        'stage': 's1',
        'group_name': 'Grupė A',
        'player1_id': 'a',
        'player2_id': 'b',
        'status': 'played_waiting',
        'score_p1': '2',
        'score_p2': '0',
        'round': 1,
        'submitter_id': submitter,
        'match_details': {'confirm_until': until.toUtc().toIso8601String()},
      };

  test('terminas: serverio pažadėtas, kitaip pagal nutylėjimą', () {
    expect(MatchConstants.confirmUntil(match('a')), until);
    final entered = DateTime(2026, 12, 22, 21);
    final now = DateTime(2026, 12, 22, 21, 5);
    String label(String? tournament) => MatchConstants.confirmUntilLabel({
          'tournament_id': tournament,
          'submitted_at': entered.toUtc().toIso8601String(),
        }, now: now);
    expect(label('t'), 'iki 22:00');
    expect(label(null), 'iki 12-23 21:00');
    expect(StageMode.confirmTimeLabel({'confirm_minutes': 30}), '30 min.');
    expect(StageMode.confirmTimeLabel({}), '1 val.');
  });

  testWidgets('varžovas mato terminą ir mygtukus, įvedęs — tik terminą',
      (t) async {
    t.view.physicalSize = const Size(390, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final (submitter, mine) in [('b', false), ('a', true)]) {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ScheduleTab(
            key: ValueKey(submitter),
            matches: [match(submitter)],
            participants: const [
              {'user_id': 'a', 'team_name': 'Ąžuolas'},
              {'user_id': 'b', 'team_name': 'Beata'},
            ],
            stages: const [
              {'id': 's1', 'name': 'Grupės', 'format': 'Round Robin (Grupės)'},
            ],
            currentUserId: 'a',
            onEnterScore: (_) {},
            onConfirmScore: (_) {},
            onDisputeScore: (_) {},
          ),
        ),
      ));
      await t.pumpAndSettle();
      if (find.textContaining('Ąžuolas').evaluate().isNotEmpty) {
        await t.tap(find.textContaining('Ąžuolas').first);
        await t.pumpAndSettle();
      }
      expect(find.text('PATVIRTINTI'), mine ? findsNothing : findsOneWidget);
      expect(find.textContaining('apskųsti nebegalėsite'),
          mine ? findsNothing : findsOneWidget);
      expect(find.textContaining('Varžovas gavo pranešimą'),
          mine ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('pranešimų kvietimas dingsta įjungus ir atidėjus', (t) async {
    SharedPreferences.setMockInitialValues({});
    Future<void> show(PushState now, {bool dismissible = false}) =>
        t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: PushEnableCard(
              key: UniqueKey(),
              dismissible: dismissible,
              loadState: () async => now,
              enable: () async => PushState.on,
            ),
          ),
        ));
    await show(PushState.off);
    await t.pumpAndSettle();
    await t.tap(find.text('Įjungti'));
    await t.pumpAndSettle();
    expect(find.text('Pranešimai į telefoną'), findsNothing);
    expect(find.text('Pranešimai įjungti šiame įrenginyje.'), findsOneWidget);

    await show(PushState.install);
    await t.pumpAndSettle();
    expect(find.textContaining('pradžios ekraną'), findsOneWidget);
    expect(find.text('Įjungti'), findsNothing);

    await show(PushState.off, dismissible: true);
    await t.pumpAndSettle();
    await t.tap(find.text('Ne dabar'));
    await t.pumpAndSettle();
    await show(PushState.off, dismissible: true);
    await t.pumpAndSettle();
    expect(find.text('Pranešimai į telefoną'), findsNothing);
  });
}
