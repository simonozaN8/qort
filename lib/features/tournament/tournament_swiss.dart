// Šveicariška sistema: kiekviename rate susitinka panašiai pasirodę dalyviai,
// kurie tarpusavyje dar nežaidė. Grynos funkcijos be tinklo.

/// Kiek ratų žaidžiama: organizatoriaus nurodyta arba tiek, kad liktų vienas
/// be pralaimėjimų (16 dalyvių — 4). Daugiau, nei yra varžovų, negalima.
int swissRounds(int players, dynamic configured) {
  if (players < 2) return 0;
  var rounds = int.tryParse('$configured') ?? 0;
  if (rounds < 1) rounds = (players - 1).bitLength;
  return rounds.clamp(1, players.isOdd ? players : players - 1);
}

String swissPairKey(String a, String b) =>
    a.compareTo(b) < 0 ? '$a|$b' : '$b|$a';

/// Kito rato poros. [ranked] — nuo stipriausio. Esant nelyginiam skaičiui
/// ratą praleidžia (null varžovas) žemai esantis, kuris dar nebuvo praleidęs.
/// Kartojamasi tik tada, kai naujų porų sudaryti nebeįmanoma.
List<(String, String?)> swissPairs(
  List<String> ranked, {
  required Set<String> played,
  required Set<String> hadBye,
}) {
  if (ranked.length.isEven) {
    return _pair(ranked, played) ?? _neighbours(ranked);
  }
  final candidates = [
    ...ranked.reversed.where((p) => !hadBye.contains(p)),
    ...ranked.reversed.where(hadBye.contains),
  ];
  // Ne visada praleidžia pats paskutinis: kartais tada lyderiai nebegalėtų
  // susitikti. Imamas variantas, kuriame varžovai lentelėje arčiausiai.
  List<(String, String?)>? best;
  var bestCost = 0;
  for (final (i, bye) in candidates.indexed) {
    if (best != null && hadBye.contains(bye)) break;
    final pairs = _pair([...ranked]..remove(bye), played);
    if (pairs == null) continue;
    var cost = 3 * i * i; // laisvas ratas — kuo žemiau lentelėje
    for (final (a, b) in pairs) {
      final gap = ranked.indexOf(b!) - ranked.indexOf(a);
      cost += gap * gap;
    }
    if (best == null || cost < bestCost) {
      best = [...pairs, (bye, null)];
      bestCost = cost;
    }
  }
  if (best != null) return best;
  final bye = candidates.first;
  return [..._neighbours([...ranked]..remove(bye)), (bye, null)];
}

List<(String, String?)> _neighbours(List<String> players) => [
      for (var i = 0; i + 1 < players.length; i += 2)
        (players[i], players[i + 1]),
    ];

List<(String, String?)>? _pair(List<String> players, Set<String> played) {
  var budget = 20000;
  List<(String, String?)>? walk(List<String> left) {
    if (left.isEmpty) return [];
    if (budget-- <= 0) return null;
    final a = left.first;
    for (final b in left.skip(1)) {
      if (played.contains(swissPairKey(a, b))) continue;
      final rest = walk([
        for (final p in left)
          if (p != a && p != b) p,
      ]);
      if (rest != null) return [(a, b), ...rest];
    }
    return null;
  }

  return walk(players);
}
