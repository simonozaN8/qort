import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/core/services/home_dashboard_service.dart';
import 'package:sporto_projektas/core/services/match_proposal_service.dart';
import 'package:sporto_projektas/core/utils/match_deadline.dart';
import 'package:sporto_projektas/features/home/match_invite_card.dart';
import 'package:sporto_projektas/features/home/match_invite_sheet.dart';

void main() {
  final now = DateTime(2026, 12, 23, 12);
  const stages = [
    {'id': 'g', 'format': 'Round Robin (Grupės)', 'end_date': '2026-12-30'},
    {'id': 'o', 'format': 'Swiss', 'scheduling_type': 'Organizatorius (Veda viską)'},
    {'id': 'l', 'format': 'Ladder (Piramidė)', 'end_date': '2027-01-15'},
  ];
  Map<String, dynamic> match([Map<String, dynamic> extra = const {}]) => {
        'stage': 'g',
        'status': 'pending',
        'player1_id': 'me',
        'player2_id': 'opp',
        'tournament_id': 't',
        'tournaments': {'stages_config': stages, 'status': 'in_progress'},
        ...extra,
      };

  test('terminas: etapo pabaiga, o be jos — turnyro', () {
    expect(matchDeadline({'stage': 'g'}, stages: stages), DateTime(2026, 12, 30));
    expect(matchDeadline({'stage': 'ladder'}, stages: stages),
        DateTime(2027, 1, 15));
    expect(
        matchDeadline({'stage': 'o'},
            stages: stages, tournamentEnd: '2027-02-01'),
        DateTime(2027, 2, 1));
    expect(matchDeadline({'stage': 'o'}, stages: stages), isNull);
    expect(deadlineLabel(DateTime(2026, 12, 23), now: now),
        'Sužaisti iki 12-23');
    expect(deadlineLabel(DateTime(2026, 12, 22), now: now),
        'Terminas baigėsi 12-22');
  });

  test('mačas patenka į teisingą pagrindinio ekrano dalį', () {
    HomeMatchPlace place([Map<String, dynamic> extra = const {}]) =>
        homeMatchPlace(match(extra), 'me', now: now);
    const later = '2026-12-24T16:00:00Z';
    const earlier = '2026-12-22T16:00:00Z';

    expect(place(), HomeMatchPlace.unscheduled);
    expect(place({'scheduled_time': later}), HomeMatchPlace.confirmed);
    expect(place({'status': 'played_waiting'}), HomeMatchPlace.confirmed);
    expect(place({'status': 'completed'}), HomeMatchPlace.hidden);
    expect(place({'player2_id': null}), HomeMatchPlace.hidden);
    expect(place({'stage': 'o'}), HomeMatchPlace.confirmed);
    expect(place({'match_details': {'lobby_id': 'x'}}), HomeMatchPlace.hidden);
    expect(
        place({
          'tournaments': {'stages_config': stages, 'status': 'finished'}
        }),
        HomeMatchPlace.hidden);

    Map<String, dynamic> invite(String by, String when) => {
          'is_proposal_active': true,
          'proposer_id': by,
          'proposed_date': when,
        };
    expect(place(invite('me', later)), HomeMatchPlace.unscheduled);
    expect(place(invite('opp', later)), HomeMatchPlace.hidden);
    // Praėjęs varžovo pasiūlymas mačo nebeslepia.
    expect(place(invite('opp', earlier)), HomeMatchPlace.unscheduled);

    expect(place({'stage': 'ladder'}), HomeMatchPlace.confirmed);
    expect(place({'stage': 'ladder', 'player1_id': 'opp', 'player2_id': 'me'}),
        HomeMatchPlace.challenge);
    expect(place({'stage': 'ladder', 'status': 'active'}),
        HomeMatchPlace.unscheduled);
  });

  test('siuntimo rezultatas paaiškina praleistus varžovus', () {
    final some = InviteResult.fromRpc({
      'sent': 2,
      'xp': 20,
      'skipped': [
        {'reason': 'busy'},
        {'reason': 'busy'},
      ],
    });
    expect(some.message,
        'Išsiųsta kvietimų: 2. +20 XP Tuo metu jau turite suderintą mačą.');
    expect(InviteResult.fromRpc({'sent': 0, 'skipped': []}).message,
        'Kvietimas neišsiųstas.');
  });

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
  }

  final invite = {
    'match_id': 'm1',
    'tournament_name': 'Žiemos taurė',
    'opponent_name': 'Ąžuolas',
    'proposed_date': '2026-12-24T16:00:00+00:00',
    'proposed_location': 'SEB arena, 3 kortas',
    'can_decide': true,
    'can_counter': true,
    'roster': 1,
    'yes': 0,
    'no': 0,
    'needed': 1,
    'my_vote': null,
  };

  testWidgets('kvietimą galima priimti arba atmesti', (tester) async {
    final calls = <String>[];
    var changed = 0;
    await pump(
      tester,
      MatchInviteCard(
        invite: invite,
        onChanged: () => changed++,
        answer: ({required matchId, required accept, required when}) async {
          calls.add('$matchId $accept $when');
          return accept
              ? (InviteAnswer.accepted, 20)
              : (InviteAnswer.rejected, 0);
        },
      ),
    );
    expect(find.text('Ąžuolas kviečia žaisti'), findsOneWidget);
    expect(find.text('SEB arena, 3 kortas'), findsOneWidget);
    expect(find.textContaining('reikalingų'), findsNothing);
    await tester.tap(find.text('Tinka'));
    await tester.pump();
    expect(find.text('Mačas suderintas! +20 XP'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.tap(find.text('Netinka'));
    await tester.pumpAndSettle();
    expect(find.text('Siūlyti kitą laiką'), findsOneWidget);
    expect(calls, [
      'm1 true 2026-12-24T16:00:00+00:00',
      'm1 false 2026-12-24T16:00:00+00:00',
    ]);
    expect(changed, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('komandos kvietimas rodo balsus', (tester) async {
    await pump(
      tester,
      MatchInviteCard(
        invite: {
          ...invite,
          'can_decide': false,
          'roster': 6,
          'needed': 3,
          'yes': 2,
          'no': 1,
          'my_vote': true,
        },
        onChanged: () {},
      ),
    );
    expect(
        find.text('Tinka: 2 iš 3 reikalingų, netinka: 1. '
            'Jūs atsakėte „tinka“.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('vienas kvietimas siunčiamas visiems pažymėtiems',
      (tester) async {
    List<String>? ids;
    DateTime? sentWhen;
    final today = DateTime.now();
    await pump(
      tester,
      MatchInviteSheet(
        matches: [
          for (var i = 1; i <= 9; i++)
            {
              'id': 'm$i',
              'opponent_name': 'Varžovas $i',
              'tournament_name': 'Žiemos taurė',
              'deadline': DateTime(today.year, today.month, today.day + 7),
              if (i == 9) 'waiting_since': '2026-12-24T16:00:00Z',
            },
        ],
        send: ({required matchIds, required when, required location}) async {
          ids = matchIds;
          sentWhen = when;
          return const InviteResult(sent: 0, reasons: ['Užimta.']);
        },
      ),
    );
    await tester.tap(find.text('Siųsti kvietimą'));
    await tester.pump();
    expect(find.text('Pažymėkite bent vieną varžovą.'), findsOneWidget);
    await tester.tap(find.text('Pažymėti visus'));
    await tester.pump();
    expect(find.text('Siųsti kvietimą (8)'), findsOneWidget);
    await tester.tap(find.text('Diena'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Laikas'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Siųsti kvietimą (8)'));
    await tester.pump();
    expect(find.text('Nurodykite aikštelę.'), findsOneWidget);
    expect(ids, isNull);
    await tester.enterText(find.byType(TextField), ' SEB arena ');
    await tester.tap(find.text('Siųsti kvietimą (8)'));
    await tester.pumpAndSettle();
    expect(ids, hasLength(8));
    expect(ids, isNot(contains('m9')));
    expect(sentWhen!.hour, 18);
    expect(find.text('Kvietimas neišsiųstas. Užimta.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
