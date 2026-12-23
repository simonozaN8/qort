// Kaip skaičiuojamas mačo rezultatas: taškais arba setais. Grynos funkcijos.

/// Skaičiai abiem pusėms, pvz. 16:8 arba seto 6:4.
typedef ScorePair = (int, int);

/// Setų taisyklės pagal sportą. [last] — iki kiek lemiamas setas, 0 — kaip kiti.
typedef _SetRules = ({bool games, int win, int to, int last});

const Map<String, _SetRules> _sports = {
  'Tenisas': (games: true, win: 2, to: 6, last: 0),
  'Padelis': (games: true, win: 2, to: 6, last: 0),
  'Paplūdimio tenisas': (games: true, win: 2, to: 6, last: 0),
  'Tinklinis': (games: false, win: 3, to: 25, last: 15),
  'Salės tinklinis': (games: false, win: 3, to: 25, last: 15),
  'Paplūdimio tinklinis': (games: false, win: 2, to: 21, last: 15),
  'Badmintonas': (games: false, win: 2, to: 21, last: 0),
  'Stalo tenisas': (games: false, win: 3, to: 11, last: 0),
  'Skvošas': (games: false, win: 3, to: 11, last: 0),
  'Pickleball': (games: false, win: 2, to: 11, last: 0),
};

/// Kada baigiasi taškais žaidžiamas mačas.
enum PointsEnd {
  /// Susitaria patys žaidėjai.
  open,

  /// Kai viena pusė surenka tiek taškų.
  first,

  /// Kai iš viso sužaista tiek taškų.
  total;

  static PointsEnd of(dynamic value) =>
      values.where((e) => e.name == '$value').firstOrNull ?? open;
}

class MatchScoring {
  const MatchScoring.points({this.end = PointsEnd.open, this.pointsTo = 0})
      : sets = false,
        games = false,
        setsToWin = 1,
        setTo = 0,
        lastSetTo = 0;

  const MatchScoring.sets({
    this.games = true,
    this.setsToWin = 2,
    this.setTo = 6,
    this.lastSetTo = 0,
  })  : sets = true,
        end = PointsEnd.open,
        pointsTo = 0;

  final bool sets;

  /// Setas susideda iš geimų (tenisas), kitaip — iš taškų (tinklinis).
  final bool games;
  final int setsToWin;
  final int setTo;
  final int lastSetTo;
  final PointsEnd end;
  final int pointsTo;

  static bool sportHasSets(String? sport) => _sports.containsKey(sport);

  static MatchScoring ofSport(String? sport, {bool short = false}) {
    final r = _sports[sport];
    if (r == null) return const MatchScoring.points();
    return MatchScoring.sets(
      games: r.games,
      setsToWin: short ? 1 : r.win,
      setTo: r.to,
      lastSetTo: short ? 0 : r.last,
    );
  }

  /// Etapo taisyklės. Kol organizatorius nepasirinko: besikeičiančios poros
  /// žaidžia taškais, kiti formatai — pagal sportą.
  factory MatchScoring.of(Map? stage, {String? sport}) {
    int n(String key, int fallback, int max) =>
        (int.tryParse('${stage?[key]}') ?? fallback).clamp(0, max);
    final rotating = '${stage?['format']}'.contains('Rotating');
    switch (stage?['scoring']) {
      case 'points':
        break;
      case 'sets':
        final d = sportHasSets(sport)
            ? ofSport(sport, short: rotating)
            : const MatchScoring.sets(setsToWin: 1);
        return MatchScoring.sets(
          games: stage?['set_unit'] == null
              ? d.games
              : stage?['set_unit'] == 'games',
          setsToWin: n('sets_to_win', d.setsToWin, 3).clamp(1, 3),
          setTo: n('set_to', d.setTo, 99).clamp(1, 99),
          lastSetTo: n('last_set_to', d.lastSetTo, 99),
        );
      default:
        if (!rotating) return ofSport(sport);
    }
    final end = PointsEnd.of(stage?['points_end']);
    final to = n('points_to', 0, 99);
    return end == PointsEnd.open || to == 0
        ? const MatchScoring.points()
        : MatchScoring.points(end: end, pointsTo: to);
  }

  /// Įrašoma į etapo nustatymus. Visos reikšmės aiškios, kad serveriui
  /// nereikėtų žinoti sporto.
  Map<String, dynamic> toStage() => sets
      ? {
          'scoring': 'sets',
          'set_unit': games ? 'games' : 'points',
          'sets_to_win': setsToWin,
          'set_to': setTo,
          'last_set_to': lastSetTo,
        }
      : {
          'scoring': 'points',
          'points_end': end == PointsEnd.open ? null : end.name,
          'points_to': pointsTo,
        };

  int get maxSets => sets ? setsToWin * 2 - 1 : 1;

  /// Vienu sakiniu žaidėjams; null — riba nenustatyta.
  String? get rule {
    if (!sets) {
      return switch (end) {
        PointsEnd.open => null,
        PointsEnd.first => 'Žaidžiama iki $pointsTo taškų.',
        PointsEnd.total => 'Iš viso sužaidžiama $pointsTo taškų.',
      };
    }
    final unit = games ? 'geimų' : 'taškų';
    if (setsToWin == 1) return 'Vienas setas iki $setTo $unit.';
    final last = lastSetTo > 0 && lastSetTo != setTo
        ? ', lemiamas – iki $lastSetTo taškų'
        : '';
    return 'Iki $setsToWin laimėtų setų. Setas iki $setTo $unit$last.';
  }

  /// Kiek setų laimėjo kiekviena pusė arba pats taškų skaičius.
  ScorePair total(List<ScorePair> score) => sets
      ? (
          score.where((s) => s.$1 > s.$2).length,
          score.where((s) => s.$2 > s.$1).length,
        )
      : score.first;

  bool decided(List<ScorePair> score) {
    if (!sets) return score.isNotEmpty;
    final (a, b) = total(score);
    return a >= setsToWin || b >= setsToWin;
  }

  /// Kas neatitinka taisyklių. Tai tik įspėjimas: mėgėjai gali baigti ir
  /// anksčiau, pavyzdžiui, pasibaigus aikštelės laikui.
  String? oddity(List<ScorePair> score) {
    if (!sets) {
      final (a, b) = score.first;
      final high = a > b ? a : b, gap = (a - b).abs();
      return switch (end) {
        PointsEnd.total when a + b != pointsTo =>
          '$a : $b – iš viso ${a + b}, o ne $pointsTo taškų.',
        PointsEnd.first
            when high < pointsTo || (high > pointsTo && gap != 2) =>
          '$a : $b – mačas žaidžiamas iki $pointsTo taškų.',
        _ => null,
      };
    }
    for (final (i, s) in score.indexed) {
      if (!_finished(s, last: i == maxSets - 1 && i > 0)) {
        return '${s.$1} : ${s.$2} – neįprastas seto rezultatas.';
      }
    }
    for (var i = 1; i < score.length; i++) {
      if (decided(score.sublist(0, i))) return 'Setų daugiau, nei reikėjo.';
    }
    if (!decided(score)) {
      return 'Niekas nelaimėjo $setsToWin ${setsToWin == 1 ? 'seto' : 'setų'}.';
    }
    return null;
  }

  bool _finished(ScorePair s, {required bool last}) {
    final short = last && lastSetTo > 0;
    final to = short ? lastSetTo : setTo;
    final (high, low) = s.$1 > s.$2 ? s : (s.$2, s.$1);
    if (high == to && low <= to - 2) return true;
    if (games && !short) {
      return high == to + 1 && (low == to - 1 || low == to);
    }
    return high > to && (high - low == 2 || (to == 21 && high == 30 && low == 29));
  }
}

String scoreText(List<ScorePair> score) =>
    [for (final (a, b) in score) '$a:$b'].join(', ');

/// Įrašytas rezultatas rodymui: vienas setas ar taškai — patys skaičiai, keli
/// setai — laimėtų setų skaičius ir jų eilutė [detail].
({String a, String b, String? detail}) shownScore(
    dynamic s1, dynamic s2, dynamic scoreStr) {
  final text = scoreStr?.toString().trim() ?? '';
  final one = RegExp(r'^(\d+)\s*[:\-]\s*(\d+)$').firstMatch(text);
  if (one != null) return (a: one[1]!, b: one[2]!, detail: null);
  return (
    a: '${s1 ?? 0}',
    b: '${s2 ?? 0}',
    detail: text.isEmpty ? null : text,
  );
}
