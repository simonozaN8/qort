import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/home/match_invite_card.dart';
import 'package:sporto_projektas/features/home/match_invite_sheet.dart';
import 'package:sporto_projektas/features/home/match_time_actions.dart';

void main() {
  final now = DateTime(2026, 12, 23, 12);
  Map<String, dynamic> match([Map<String, dynamic> extra = const {}]) => {
        'id': 'm1',
        'tournament_id': 't',
        'status': 'active',
        'player1_id': 'me',
        'player2_id': 'opp',
        'scheduled_time': '2026-12-29T17:00:00+00:00',
        'agreed_time': '2026-12-29T17:00:00Z',
        'location': 'SEB 4',
        ...extra,
      };

  Future<void> pump(
    WidgetTester tester,
    Map<String, dynamic> m, {
    CancelMatchTime? cancel,
    VoidCallback? onChanged,
    bool canReportMissed = false,
  }) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MatchTimeActions(
          match: m,
          userId: 'me',
          opponentName: 'Tadulė',
          deadline: DateTime(2026, 12, 30),
          now: now,
          canReportMissed: canReportMissed,
          onChanged: onChanged ?? () {},
          cancel: cancel ??
              ({required matchId, required reason, required when}) async =>
                  true,
        ),
      ),
    ));
  }

  test('kada veiksmai rodomi ir kas nustatė laiką', () {
    expect(MatchTimeActions.applies(match(), 'me'), isTrue);
    expect(MatchTimeActions.applies(match(), 'kitas'), isFalse);
    expect(MatchTimeActions.applies(match(), null), isFalse);
    expect(
        MatchTimeActions.applies(match({'status': 'completed'}), 'me'), isFalse);
    expect(
        MatchTimeActions.applies(match({'scheduled_time': null}), 'me'), isFalse);
    expect(
        MatchTimeActions.applies(
            match({'match_details': {'lobby_id': 'x'}}), 'me'),
        isFalse);
    expect(MatchTimeActions.isFlexible(match()), isTrue);
    // Organizatorius laiką pakeitė arba paskyrė pats.
    expect(
        MatchTimeActions.isFlexible(
            match({'scheduled_time': '2026-12-29T18:00:00Z'})),
        isFalse);
    expect(MatchTimeActions.isFlexible(match({'agreed_time': null})), isFalse);
    expect(
        MatchTimeActions.isFlexible(
            match({'tournament_id': null, 'agreed_time': null})),
        isTrue);
  });

  testWidgets('atšaukiant būtina priežastis', (tester) async {
    final calls = <String>[];
    var changed = 0;
    await pump(
      tester,
      match(),
      onChanged: () => changed++,
      cancel: ({required matchId, required reason, required when}) async {
        calls.add('$matchId $reason $when');
        return true;
      },
    );
    expect(find.text('Perkelti'), findsOneWidget);
    await tester.tap(find.text('Negaliu žaisti'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sužaisti iki 12-30.'), findsOneWidget);
    expect(find.textContaining('organizatorius'), findsNothing);
    await tester.tap(find.text('Atšaukti laiką'));
    await tester.pumpAndSettle();
    expect(find.text('Pasirinkite priežastį.'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text('Liga'));
    await tester.tap(find.text('Atšaukti laiką'));
    await tester.pumpAndSettle();
    expect(calls, ['m1 illness 2026-12-29T17:00:00+00:00']);
    expect(changed, 1);
    expect(find.text('Siūlyti kitą laiką'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('organizatoriaus laiko perkelti negalima, tik pranešti',
      (tester) async {
    await pump(
      tester,
      match({'agreed_time': null}),
      cancel: ({required matchId, required reason, required when}) async =>
          false,
    );
    expect(find.text('Perkelti'), findsNothing);
    await tester.tap(find.text('Negaliu žaisti'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kelionė'));
    await tester.tap(find.text('Pranešti organizatoriui'));
    await tester.pumpAndSettle();
    expect(find.text('Organizatoriui pranešta.'), findsOneWidget);
    expect(find.text('Siūlyti kitą laiką'), findsNothing);
  });

  testWidgets('praėjus laikui galima pranešti, kad mačas neįvyko',
      (tester) async {
    final past = match({
      'scheduled_time': '2026-12-22T17:00:00Z',
      'agreed_time': '2026-12-22T17:00:00Z',
    });
    await pump(tester, past);
    expect(find.byType(TextButton), findsNothing);
    String? sent;
    await pump(
      tester,
      past,
      canReportMissed: true,
      cancel: ({required matchId, required reason, required when}) async {
        sent = reason;
        return true;
      },
    );
    expect(find.text('Perkelti'), findsNothing);
    await tester.tap(find.text('Mačas neįvyko'));
    await tester.pumpAndSettle();
    expect(find.text('Liga'), findsNothing);
    await tester.tap(find.text('Grąžinti derinti'));
    await tester.pumpAndSettle();
    expect(sent, 'not_played');
    expect(find.textContaining('Mačas grįžo'), findsOneWidget);
  });

  testWidgets('perkeliant matomas galiojantis laikas', (tester) async {
    await pump(
      tester,
      match({
        'is_proposal_active': true,
        'proposer_id': 'me',
        'proposed_date': '2026-12-30T16:00:00Z',
      }),
    );
    expect(find.textContaining('Laukiama atsakymo.'), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: MatchInviteSheet(matches: [
          {
            'id': 'm1',
            'opponent_name': 'Tadulė',
            'current_time': '2026-12-29T17:00:00Z',
            'current_location': 'SEB 4',
          },
        ]),
      ),
    ));
    expect(find.text('Perkelti mačą'), findsOneWidget);
    expect(find.text('SEB 4'), findsOneWidget);
    expect(find.textContaining('galioja sutartas laikas'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MatchInviteCard(
          onChanged: () {},
          invite: const {
            'match_id': 'm1',
            'tournament_id': 't',
            'opponent_name': 'Tadulė',
            'proposed_date': '2026-12-30T16:00:00Z',
            'proposed_location': 'SEB 5',
            'current_time': '2026-12-29T17:00:00Z',
          },
        ),
      ),
    ));
    expect(find.text('Tadulė siūlo perkelti mačą'), findsOneWidget);
    expect(find.textContaining('Dabar sutarta:'), findsOneWidget);
    expect(find.text('+20 XP'), findsNothing);
  });
}
