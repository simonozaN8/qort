import 'dart:math';

import 'tournament_swiss.dart' show swissPairKey;

// Atkrintamųjų pirmo raundo burtai. Grynos funkcijos be tinklo.

/// Dalyvis burtuose. Be ankstesnio etapo visi lygūs — burtai atsitiktiniai.
class DrawSeed {
  const DrawSeed(
    this.id, {
    this.tier = 0,
    this.position = 0,
    this.winShare = 0,
    this.groups = const {},
  });

  final String id;

  /// 0 — pateko tiesiai, daugiau — per papildomą etapą (antrą progą).
  final int tier;

  /// Vieta tarp perduotų iš tos pačios grupės, nuo 0.
  final int position;

  /// Laimėtų mačų dalis ankstesniame etape (0–1).
  final double winShare;

  /// Ankstesnių etapų grupės, kuriose žaidė.
  final Set<String> groups;

  bool sameRank(DrawSeed other) =>
      tier == other.tier && position == other.position;

  int compareTo(DrawSeed other) {
    if (tier != other.tier) return tier.compareTo(other.tier);
    if (position != other.position) return position.compareTo(other.position);
    return other.winShare.compareTo(winShare);
  }
}

/// Sudaro [pairCount] porų. Laisvą ratą (null varžovas) gauna geriausiai
/// pasirodę, stipresnioji pusė traukiama su silpnesniąja, o tos pačios grupės
/// žaidėjai nesusitinka, kol tai įmanoma. Poros surikiuotos medžio tvarka:
/// stipriausieji išskirstyti taip, kad susitiktų kuo vėliau. [played] — jau žaidusių tarpusavyje
/// raktai ([swissPairKey]).
List<(String, String?)> drawPairs(
  List<DrawSeed> seeds,
  int pairCount, {
  Set<String> played = const {},
  Random? random,
}) {
  // Pirma sumaišoma, todėl lygių dalyvių eilė atsitiktinė.
  final ranked = [...seeds]
    ..shuffle(random)
    ..sort((a, b) => a.compareTo(b));
  final byes = 2 * pairCount - ranked.length;
  final half = pairCount - byes;
  // slots[i] žaidžia su slots[i + half]; laisvi turi atskirą sąrašą gale.
  final slots = [
    ...ranked.sublist(byes, pairCount)..shuffle(random),
    ...ranked.sublist(pairCount)..shuffle(random),
    ...ranked.sublist(0, byes),
  ];

  int cost(int slot) {
    if (slot >= 2 * half) return 0;
    final a = slots[slot];
    final b = slots[slot < half ? slot + half : slot - half];
    return (a.groups.any(b.groups.contains) ? 10 : 0) +
        (played.contains(swissPairKey(a.id, b.id)) ? 1 : 0);
  }

  bool improve() {
    for (var i = 0; i < 2 * half; i++) {
      if (cost(i) == 0) continue;
      for (var j = 0; j < slots.length; j++) {
        if (j == i || (j - i).abs() == half && j < 2 * half) continue;
        final sameHalf = j < 2 * half && (i < half) == (j < half);
        if (!sameHalf && !slots[i].sameRank(slots[j])) continue;
        final before = cost(i) + cost(j);
        void swap() {
          final t = slots[i];
          slots[i] = slots[j];
          slots[j] = t;
        }

        swap();
        if (cost(i) + cost(j) < before) return true;
        swap();
      }
    }
    return false;
  }

  while (improve()) {}

  final order = {for (final (i, s) in ranked.indexed) s.id: i};
  int best((String, String?) pair) =>
      min(order[pair.$1]!, order[pair.$2] ?? ranked.length);
  final pairs = [
    for (var i = 0; i < half; i++) (slots[i].id, slots[i + half].id),
    for (final s in slots.skip(2 * half)) (s.id, null),
  ]..sort((a, b) => best(a).compareTo(best(b)));
  return [for (final i in _bracketOrder(pairCount)) pairs[i]];
}

/// Kurios poros pagal stiprumą eina medžio vietose: 4 — [0, 3, 1, 2], todėl
/// dvi stipriausios susitinka tik finale, keturios — pusfinaliuose.
List<int> _bracketOrder(int count) {
  var order = [0];
  while (order.length < count) {
    final size = order.length * 2;
    order = [
      for (final i in order) ...[i, size - 1 - i],
    ];
  }
  return order.where((i) => i < count).toList();
}
