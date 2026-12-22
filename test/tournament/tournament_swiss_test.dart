import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/tournament_swiss.dart';

void main() {
  test('ratų skaičius', () {
    expect([for (final n in [1, 2, 3, 4, 5, 8, 9, 16, 33]) swissRounds(n, null)],
        [0, 1, 2, 2, 3, 3, 4, 4, 6]);
    expect(swissRounds(16, 5), 5);
    expect(swissRounds(4, 7), 3, reason: 'daugiau ratų nei varžovų');
    expect(swissRounds(5, 7), 5, reason: 'nelyginis: kas ratą vienas laisvas');
  });

  test('be pasikartojimų iki pat paskutinio galimo rato', () {
    for (var n = 2; n <= 24; n++) {
      final players = [for (var i = 0; i < n; i++) 'p${100 + i}'];
      final played = <String>{}, hadBye = <String>{};
      final wins = {for (final p in players) p: 0};
      for (var round = 0; round < swissRounds(n, null); round++) {
        final ranked = [...players]
          ..sort((a, b) => wins[b]!.compareTo(wins[a]!));
        final pairs = swissPairs(ranked, played: played, hadBye: hadBye);
        expect({for (final (a, b) in pairs) ...[a, ?b]}, players.toSet());
        for (final (a, b) in pairs) {
          wins.update(a, (w) => w + 1);
          expect(b == null ? hadBye.add(a) : played.add(swissPairKey(a, b)),
              isTrue,
              reason: 'n=$n, ratas ${round + 1}: $a–$b kartojasi');
        }
      }
    }
  });

  test('stipriausi susitinka su stipriausiais, laisvas — paskutinis', () {
    expect(
      swissPairs(['a', 'b', 'c', 'd', 'e'],
          played: {swissPairKey('a', 'b')}, hadBye: {'e'}),
      [('a', 'c'), ('b', 'e'), ('d', null)],
    );
  });

  test('nenugalėtieji susitinka, net jei laisvas ne pats paskutinis', () {
    expect(
      swissPairs(['a', 'b', 'c', 'd', 'e'], played: {
        for (final (x, y) in [('c', 'd'), ('b', 'e'), ('b', 'c'), ('a', 'e')])
          swissPairKey(x, y),
      }, hadBye: {'a', 'd'}),
      [('a', 'b'), ('d', 'e'), ('c', null)],
    );
  });

  test('kai naujų porų nebėra, vis tiek sudaro ratą', () {
    expect(swissPairs(['a', 'b'], played: {'a|b'}, hadBye: {}), [('a', 'b')]);
  });
}
