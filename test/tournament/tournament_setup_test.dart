import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/tournament_engine.dart';

void main() {
  test('grupėje bent du žaidėjai, kitaip grupių mažiau', () {
    for (var players = 2; players <= 40; players++) {
      for (final configured in [1, 2, 3, 4, 6, 8]) {
        final groups = TournamentEngine.groupCountFor(players, configured);
        expect(players ~/ groups, greaterThanOrEqualTo(2));
        if (players >= configured * 2) expect(groups, configured);
      }
    }
    expect(TournamentEngine.groupCountFor(5, 4), 2);
  });

  test('randa dalyvius, kurie divizionui nepriklauso', () {
    final people = [
      {'id': '1', 'division': 'Vyrai'},
      {'id': '2', 'division': null},
      {'id': '3', 'division': 'Senas pavadinimas'},
    ];
    List<Object?> ids(List<String> stageDivisions, List<String> divisions) => [
          for (final p in TournamentEngine.withoutDivision(
            people,
            stages: [
              for (final d in stageDivisions) {'division': d},
            ],
            divisions: divisions,
          ))
            p['id'],
        ];
    expect(ids(['Vyrai', 'Moterys'], ['Vyrai', 'Moterys']), ['2', '3']);
    // Etapai sukurti tik vienam iš dviejų divizionų.
    expect(ids(['Vyrai'], ['Vyrai', 'Moterys']), ['2', '3']);
    // Vienas divizionas — nenurodytas reiškia jį.
    expect(ids(['Vyrai'], ['Vyrai']), ['3']);
    expect(ids(['Visi'], ['Visi']), isEmpty);
  });
}
