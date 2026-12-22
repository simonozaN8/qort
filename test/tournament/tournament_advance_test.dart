import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/tournament_engine.dart';

void main() {
  Map<String, dynamic> match(
    int round,
    int num, {
    String? a,
    String? b,
    String? winner,
    String? group,
  }) =>
      {
        'id': '$round-$num',
        'tournament_id': 't',
        'stage': 's',
        'round': round,
        'match_num': num,
        'player1_id': a,
        'player2_id': b,
        'winner_id': winner,
        'group_name': group,
        'status': winner == null ? 'pending' : 'completed',
      };

  List<Object?> ids(List<Map<String, dynamic>> matches) =>
      [for (final m in TournamentEngine.matchesToAdvance(matches)) m['id']];

  test('perkelia tik tuos, kurių vieta kitame raunde dar tuščia', () {
    final semi1 = match(1, 1, a: '1', b: '2', winner: '1');
    final semi2 = match(1, 2, a: '3', b: '4', winner: '4');
    expect(ids([semi1, semi2, match(2, 1)]), ['1-1', '1-2']);
    expect(ids([semi1, semi2, match(2, 1, a: '1')]), ['1-2']);
    expect(ids([semi1, semi2, match(2, 1, a: '1', b: '4')]), isEmpty);
    // Užimtos vietos neperrašo.
    expect(ids([semi1, match(2, 1, a: '9')]), isEmpty);
  });

  test('pusfinalio pralaimėtojas laukia mačo dėl 3 vietos', () {
    final semi1 = match(1, 1, a: '1', b: '2', winner: '1');
    final semi2 = match(1, 2, a: '3', b: '4', winner: '4');
    final last = match(2, 1, a: '1', b: '4');
    expect(ids([semi1, semi2, last, match(99, 1, a: '2')]), ['1-2']);
    expect(ids([semi1, semi2, last, match(99, 1, a: '3', b: '2')]), isEmpty);
  });

  test('grupių mačai niekur neveda', () {
    expect(
      ids([
        match(1, 1, a: '1', b: '2', winner: '1', group: 'A'),
        match(2, 1, group: 'A'),
      ]),
      isEmpty,
    );
  });
}
