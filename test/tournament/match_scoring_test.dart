import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/match_scoring.dart';

void main() {
  test('numatyta pagal sportą ir formatą', () {
    final volley = MatchScoring.of({'format': 'Round Robin'}, sport: 'Tinklinis');
    expect((volley.sets, volley.setsToWin, volley.setTo, volley.lastSetTo),
        (true, 3, 25, 15));
    expect(MatchScoring.of({}, sport: 'Futbolas').sets, isFalse);
    expect(
        MatchScoring.of({'format': 'Rotating Partners'}, sport: 'Tenisas').sets,
        isFalse);
  });

  test('įrašytos taisyklės perskaitomos atgal', () {
    for (final s in [
      const MatchScoring.sets(games: false, setsToWin: 3, setTo: 25, lastSetTo: 15),
      const MatchScoring.sets(setsToWin: 2, lastSetTo: 0),
      const MatchScoring.points(end: PointsEnd.total, pointsTo: 24),
      const MatchScoring.points(),
    ]) {
      final back = MatchScoring.of(s.toStage(), sport: 'Tinklinis');
      expect(back.toStage(), s.toStage());
      expect(back.rule, s.rule);
    }
  });

  test('teniso rezultatai', () {
    const s = MatchScoring.sets(setsToWin: 2, lastSetTo: 10);
    expect(s.oddity([(6, 4), (7, 6)]), isNull);
    expect(s.oddity([(7, 5), (4, 6), (12, 10)]), isNull);
    expect(s.oddity([(6, 5), (6, 0)]), contains('6 : 5'));
    expect(s.oddity([(8, 6), (6, 0)]), contains('8 : 6'));
    expect(s.oddity([(6, 4), (4, 6)]), contains('2 setų'));
    expect(s.oddity([(6, 4), (6, 4), (10, 2)]), contains('daugiau'));
    expect(s.total([(6, 4), (4, 6), (10, 8)]), (2, 1));
  });

  test('tinklinis ir badmintonas', () {
    final v = MatchScoring.ofSport('Tinklinis');
    expect(v.oddity([(25, 20), (24, 26), (25, 10), (20, 25), (15, 13)]), isNull);
    expect(v.oddity([(25, 24), (25, 1), (25, 1)]), contains('25 : 24'));
    final b = MatchScoring.ofSport('Badmintonas');
    expect(b.oddity([(30, 29), (22, 20)]), isNull);
  });

  test('taškais', () {
    const total = MatchScoring.points(end: PointsEnd.total, pointsTo: 24);
    expect(total.oddity([(16, 8)]), isNull);
    expect(total.oddity([(16, 9)]), contains('25'));
    const first = MatchScoring.points(end: PointsEnd.first, pointsTo: 21);
    expect(first.oddity([(21, 20)]), isNull);
    expect(first.oddity([(23, 21)]), isNull);
    expect(first.oddity([(18, 15)]), isNotNull);
    expect(const MatchScoring.points().oddity([(3, 3)]), isNull);
  });

  test('rodymas', () {
    expect(shownScore(1, 0, '6:4'), (a: '6', b: '4', detail: null));
    expect(shownScore(16, 8, '16:8'), (a: '16', b: '8', detail: null));
    expect(shownScore(2, 1, '6:4, 3:6, 10:7'),
        (a: '2', b: '1', detail: '6:4, 3:6, 10:7'));
    expect(shownScore(1, 0, '7:6 (5)'), (a: '1', b: '0', detail: '7:6 (5)'));
    expect(shownScore(0, 0, null), (a: '0', b: '0', detail: null));
  });
}
