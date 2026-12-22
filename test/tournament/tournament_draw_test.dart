import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/features/tournament/tournament_draw.dart';

/// [groups] grupių po [advancing] dalyvių: „A0“ — A grupės nugalėtojas.
List<DrawSeed> field(int groups, int advancing) => [
      for (var g = 0; g < groups; g++)
        for (var i = 0; i < advancing; i++)
          DrawSeed('${String.fromCharCode(65 + g)}$i',
              position: i, groups: {'$g'}),
    ];

int bracket(int n) => n <= 2 ? 1 : 1 << ((n - 1).bitLength - 1);

void main() {
  test('po grupių: be savų varžovų, laisvas ratas — geriausiems', () {
    for (var groups = 2; groups <= 8; groups++) {
      for (var advancing = 1; advancing <= 8; advancing++) {
        final n = groups * advancing;
        final half = bracket(n);
        for (var seed = 0; seed < 20; seed++) {
          final pairs =
              drawPairs(field(groups, advancing), half, random: Random(seed));
          final reason = '$groups×$advancing: $pairs';

          expect(pairs, hasLength(half), reason: reason);
          expect({for (final (a, b) in pairs) ...[a, ?b]}, hasLength(n),
              reason: reason);
          expect(pairs.where((p) => p.$2 != null && p.$1[0] == p.$2![0]),
              isEmpty, reason: reason);
          final byes = [
            for (final (a, b) in pairs)
              if (b == null) int.parse(a.substring(1)),
          ]..sort();
          final best = [
            for (var i = 0; i < n; i++) i ~/ groups,
          ].take(byes.length);
          expect(byes, best, reason: reason);

          // Stipriausios poros skirtingose medžio dalyse: du nugalėtojai —
          // skirtingose pusėse, keturi — skirtinguose ketvirčiuose.
          final winners = [
            for (final (i, (a, b)) in pairs.indexed)
              if (a[1] == '0' || b?[1] == '0') i,
          ];
          for (final parts in [2, 4, 8]) {
            if (parts > half || winners.length < groups) continue;
            final used = {for (final i in winners) i * parts ~/ half};
            expect(used, hasLength(min(parts, groups)), reason: reason);
          }
        }
      }
    }
  });

  test('laisvas ratas — tiesiai patekusiam nugalėtojui, ne iš antros progos',
      () {
    for (var seed = 0; seed < 50; seed++) {
      final pairs = drawPairs(const [
        DrawSeed('K1', groups: {'a'}),
        DrawSeed('K2', position: 1, groups: {'a'}),
        DrawSeed('K3', tier: 1, winShare: 1, groups: {'a', 'c'}),
      ], 2, random: Random(seed));
      expect(pairs, contains(('K1', null)));
    }
  });

  test('vienoda vieta: laisvas ratas daugiau laimėjusiam', () {
    for (var seed = 0; seed < 50; seed++) {
      final pairs = drawPairs(const [
        DrawSeed('A', winShare: 0.5, groups: {'a'}),
        DrawSeed('B', winShare: 1, groups: {'b'}),
        DrawSeed('C', winShare: 0.9, groups: {'c'}),
      ], 2, random: Random(seed));
      expect(pairs, contains(('B', null)));
    }
  });

  test('viena grupė: vengia jau žaidusių tarpusavyje', () {
    for (var seed = 0; seed < 50; seed++) {
      final pairs = drawPairs([
        for (final (i, id) in ['a', 'b', 'c', 'd'].indexed)
          DrawSeed(id, position: i, groups: const {'g'}),
      ], 2, played: {'a|c'}, random: Random(seed));
      expect(pairs.toSet(), {('a', 'd'), ('b', 'c')});
    }
  });

  test('be ankstesnio etapo burtai atsitiktiniai', () {
    final byes = {
      for (var seed = 0; seed < 100; seed++)
        for (final (a, b) in drawPairs(
            const [DrawSeed('a'), DrawSeed('b'), DrawSeed('c')], 2,
            random: Random(seed)))
          if (b == null) a,
    };
    expect(byes, {'a', 'b', 'c'});
  });
}
