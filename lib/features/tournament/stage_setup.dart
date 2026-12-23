import 'dart:math';

import 'rotation/rotation.dart';
import 'stage_mode.dart';
import 'tournament_engine.dart';
import 'tournament_swiss.dart';

// Etapo nustatymai organizatoriui suprantama kalba. Grynos funkcijos be tinklo.

/// Kaip etape žaidžiama. Įrašomas senasis formato pavadinimas ([format]) —
/// jį atpažįsta variklis ir jau sukurti turnyrai.
enum StageKind {
  groups(
    'Round Robin (Grupės)',
    'Grupės',
    'Grupėje kiekvienas žaidžia su kiekvienu, vietas lemia taškai.',
  ),
  knockout(
    'Single Elimination (Atkrintamosios)',
    'Atkrintamosios',
    'Pralaimėjęs iškrenta, laimėjęs žaidžia toliau iki finalo.',
  ),
  qualifier(
    'Kvalifikacija (Single Elimination)',
    'Atranka: vienas mačas',
    'Kiekvienas žaidžia vieną mačą. Laimėję ir pralaimėję eina skirtingais '
        'keliais.',
  ),
  swiss(
    'Swiss System (Šveicariška sistema)',
    'Šveicariška sistema',
    'Keli ratai, kiekviename varžovas parenkamas pagal rezultatus. Niekas '
        'neiškrenta.',
  ),
  ladder(
    'Ladder (Piramidė)',
    'Piramidė',
    'Žaidėjai patys kviečia aukščiau esančius ir laimėję užima jų vietą.',
  ),
  rotating(
    'Rotating Partners (Besikeičiančios poros)',
    'Besikeičiančios poros',
    'Registruojamasi po vieną. Kas ratą žaidžiama naujame ketverte, kiekvienas '
        'mačas – su kitu porininku. Rezultatai asmeniniai.',
  );

  const StageKind(this.format, this.title, this.description);

  /// Taip įrašoma `stages_config.format`.
  final String format;
  final String title;
  final String description;

  /// null — formatas, kurio sistema dar nemoka.
  static StageKind? of(Map stage) {
    final format = stage['format']?.toString() ?? '';
    if (TournamentEngine.isLadderFormat(format)) return ladder;
    if (TournamentEngine.isSwissFormat(format)) return swiss;
    if (isRotatingFormat(format)) return rotating;
    if (format.contains('Double') ||
        format.contains('Americano') ||
        format.contains('Mexicano')) {
      return null;
    }
    if (format.isEmpty || TournamentEngine.isRoundRobinFormat(format)) {
      return groups;
    }
    if (format.contains('Kvalifikacija')) return qualifier;
    // Ir senasis „Paguodos turnyras (Consolation)“ — tai atkrintamosios.
    return knockout;
  }

  bool get hasTable => this == groups || this == swiss;

  /// Ar organizatorius nurodo, kiek geriausių eina toliau.
  bool get picksBest => hasTable || this == ladder;

  /// Ar iš etapo ir į jį galima eiti kitais etapais.
  bool get linkable => this != rotating;
}

/// Kurių vietų mačai žaidžiami atkrintamosiose. Raktas — įrašoma reikšmė.
const stagePlaces = {
  'Tik nugalėtoją': 'Tik dėl 1 vietos',
  'Dėl 3 vietos': 'Ir dėl 3 vietos',
  'Visas vietas (5, 7, 9...)': 'Ir dėl 3, 5 ir 7 vietos',
};

String stagePlacesOf(Map stage) {
  final own = stage['playoff_places']?.toString() ?? '';
  if (own.contains('Visas')) return stagePlaces.keys.last;
  return stagePlaces.containsKey(own) ? own : stagePlaces.keys.first;
}

int _int(dynamic value, int fallback) => int.tryParse('$value') ?? fallback;

int stageGroupCount(Map stage) => max(1, _int(stage['group_count'], 2));
int stageAdvancing(Map stage) => max(1, _int(stage['advancing_players'], 2));

Map<String, dynamic> newStage({
  required String id,
  required String name,
  required String division,
  StageKind kind = StageKind.groups,
  StageMode mode = StageMode.players,
}) =>
    {
      'id': id,
      'name': name,
      'format': kind.format,
      'division': division,
      'group_count': 2,
      'advancing_players': 2,
      'allow_ties': false,
      'points_for_win': 3,
      'points_for_tie': 1,
      'points_for_loss': 0,
      'scheduling_type': mode.label,
      'playoff_places': stagePlaces.keys.first,
      'start_date': null,
      'end_date': null,
      'advance_to': 'none',
      'drop_to': 'none',
    };

/// Kiek dalyvių etape bus ir kiek jų eis toliau, jei visi mačai bus sužaisti.
class StageFlow {
  const StageFlow({
    required this.players,
    this.groups = 1,
    this.advance = 0,
    this.rest = 0,
    this.matches,
  });

  final int players;
  final int groups;
  final int advance;
  final int rest;

  /// null — piramidėje mačų skaičius nežinomas.
  final int? matches;

  factory StageFlow.of(Map stage, int n) {
    if (n < 2) return StageFlow(players: n, matches: 0);
    final kind = StageKind.of(stage);
    switch (kind) {
      case StageKind.groups || StageKind.swiss:
        final groups =
            TournamentEngine.groupCountFor(n, stageGroupCount(stage));
        var advance = 0, matches = 0;
        for (var g = 0; g < groups; g++) {
          final size = n ~/ groups + (g < n % groups ? 1 : 0);
          advance += min(stageAdvancing(stage), size);
          matches += kind == StageKind.groups
              ? size * (size - 1) ~/ 2
              : swissRounds(size, stage['swiss_rounds']) * (size ~/ 2);
        }
        return StageFlow(
          players: n,
          groups: groups,
          advance: advance,
          rest: n - advance,
          matches: matches,
        );
      case StageKind.ladder:
        final advance = min(stageAdvancing(stage), n);
        return StageFlow(players: n, advance: advance, rest: n - advance);
      case StageKind.qualifier:
        // Likęs be varžovo eina toliau kartu su laimėjusiais.
        return StageFlow(
          players: n,
          advance: n - n ~/ 2,
          rest: n ~/ 2,
          matches: n ~/ 2,
        );
      case StageKind.rotating:
        return StageFlow(players: n, matches: rotationTotalGames(stage, n));
      case StageKind.knockout:
        final places = stagePlacesOf(stage);
        final all = places == stagePlaces.keys.last;
        return StageFlow(
          players: n,
          advance: 1,
          rest: n - 1,
          matches: n -
              1 +
              (n >= 4 && places != stagePlaces.keys.first ? 1 : 0) +
              (n >= 8 && all ? 2 : 0),
        );
      case null:
        return StageFlow(players: n, matches: 0);
    }
  }
}

/// Vieno diviziono etapų dalyvių skaičiai. [players] — kiek jų pradeda.
Map<String, StageFlow> stageFlows(List<Map> stages, int players) {
  final flows = <String, StageFlow>{};
  StageFlow flow(Map stage, Set<String> path) {
    final id = stage['id'].toString();
    final known = flows[id];
    if (known != null) return known;
    var incoming = 0;
    var fed = false;
    for (final s in stages) {
      final advances = s['advance_to']?.toString() == id;
      final drops = s['drop_to']?.toString() == id;
      if (!advances && !drops) continue;
      fed = true;
      // Etapai, vedantys ratu, skaičių neturi.
      if (path.contains(s['id'].toString())) continue;
      final from = flow(s, {...path, id});
      incoming += (advances ? from.advance : 0) + (drops ? from.rest : 0);
    }
    return flows[id] = StageFlow.of(stage, fed ? incoming : players);
  }

  for (final s in stages) {
    flow(s, {s['id'].toString()});
  }
  return flows;
}

String _count(int n, String one, String few, String many) =>
    switch ((n % 10, n % 100)) {
      (_, >= 11 && <= 19) || (0, _) => '$n $many',
      (1, _) => '$n $one',
      _ => '$n $few',
    };

String _best(int n) => _count(n, 'geriausią', 'geriausius', 'geriausių');
String _firstPlayers(int n) => _count(n, 'pirmas', 'pirmi', 'pirmų');

/// Kas etape vyks ir kur žaidėjai eis toliau, paprastais sakiniais.
List<String> describeStage(Map stage, List<Map> stages, StageFlow flow) {
  final kind = StageKind.of(stage);
  if (kind == null) {
    return const ['Šio formato sistema dar nemoka. Pasirinkite kitą.'];
  }
  final n = flow.players;
  final known = n >= 2;
  final players = _count(n, 'dalyvis', 'dalyviai', 'dalyvių');
  final matches =
      _count(flow.matches ?? 0, 'mačas', 'mačai', 'mačų');
  final low = n ~/ flow.groups;
  final size = n % flow.groups == 0 ? '$low' : '$low–${low + 1}';
  final groups = _count(flow.groups, 'grupė', 'grupės', 'grupių');
  final configured = stageGroupCount(stage);

  final what = switch (kind) {
    StageKind.groups when !known => configured == 1
        ? 'Kiekvienas žaidžia su kiekvienu.'
        : '${_count(configured, 'grupė', 'grupės', 'grupių')}, jose '
            'kiekvienas žaidžia su kiekvienu.',
    StageKind.groups when flow.groups == 1 =>
      '$players, kiekvienas žaidžia su kiekvienu: $matches.',
    StageKind.groups => '$players, $groups po $size: iš viso $matches.',
    StageKind.swiss when !known => 'Keli ratai su panašaus lygio varžovais.',
    StageKind.swiss => '$players, '
        '${flow.groups > 1 ? '$groups po $size, ' : ''}'
        '${_count(swissRounds(low, stage['swiss_rounds']), 'ratas', 'ratai', 'ratų')}: '
        'iš viso $matches.',
    StageKind.ladder =>
      '${known ? '$players. ' : ''}Žaidėjai patys kviečia vieni kitus.',
    StageKind.rotating =>
      '${known ? '$players, ' : ''}'
          '${_count(rotationRounds(stage), 'ratas', 'ratai', 'ratų')} po '
          '${_count(rotationDays(stage), 'dieną', 'dienas', 'dienų')}. Kas ratą '
          'kiekvienas gauna naują ketvertą ir jame žaidžia bent 3 '
          'mačus.',
    StageKind.qualifier =>
      known ? '$players, $matches.' : 'Kiekvienas žaidžia vieną mačą.',
    StageKind.knockout => known
        ? '$players, $matches. Pralaimėjęs iškrenta.'
        : 'Pralaimėjęs iškrenta.',
  };

  String? target(String link) {
    final id = stage[link]?.toString() ?? 'none';
    if (id == 'later') return 'etapą, kurį sukursite vėliau';
    final next = stages.where((s) => s['id'].toString() == id).firstOrNull;
    return next == null ? null : 'etapą „${next['name'] ?? 'Etapas'}“';
  }

  final up = target('advance_to'), down = target('drop_to');
  final best = stageAdvancing(stage);
  final many = (known ? flow.groups : configured) > 1;
  final personal = stage['scoring'] == 'sets'
      ? 'laimėtų mačų dalis'
      : 'asmeninių taškų vidurkis';
  final String route;
  if (up == null && down == null) {
    route = switch (kind) {
      StageKind.knockout => switch (stagePlacesOf(stage)) {
          'Dėl 3 vietos' => 'Žaidžiama ir dėl 3 vietos.',
          'Tik nugalėtoją' => 'Žaidžiama tik dėl 1 vietos.',
          _ => 'Žaidžiama ir dėl 3, 5 bei 7 vietos.',
        },
      StageKind.rotating => rotationHasFinal(stage) && rotationRounds(stage) > 1
          ? 'Paskutiniame rate geriausi keturi žaidžia finalą, kitų vietas '
              'lemia $personal.'
          : 'Vietas lemia $personal.',
      _ => 'Čia turnyras baigiasi, vietas lemia lentelė.',
    };
  } else {
    final who = switch (kind) {
      StageKind.knockout => 'nugalėtojas',
      StageKind.qualifier => known ? 'laimėję (${flow.advance})' : 'laimėję',
      StageKind.ladder => _firstPlayers(best),
      _ when many => known
          ? 'po ${_best(best)} iš grupės (iš viso ${flow.advance})'
          : 'po ${_best(best)} iš grupės',
      _ => _count(best, 'geriausias', 'geriausi', 'geriausių'),
    };
    final others =
        kind == StageKind.knockout || kind == StageKind.qualifier
            ? 'pralaimėję'
            : 'kiti';
    final rest = known ? '$others (${flow.rest})' : others;
    final first = up == null ? 'Toliau nebežaidžia $who' : 'Į $up eina $who';
    final second =
        down == null ? '$others toliau nežaidžia' : 'į $down – $rest';
    route = '$first, $second.';
  }
  return [what, route];
}

/// Kas etapuose nesueina. Raktas — etapo id.
Map<String, List<String>> stageProblems(
  List<Map> stages,
  Map<String, StageFlow> flows,
) {
  final result = <String, List<String>>{};
  final fed = {
    for (final s in stages) ...[s['advance_to'], s['drop_to']],
  };
  for (final s in stages) {
    final id = s['id'].toString();
    final flow = flows[id];
    final problems = <String>[];
    if (StageKind.of(s) == StageKind.rotating &&
        flow != null &&
        flow.players > 0 &&
        flow.players < 4) {
      problems.add('Besikeičiančioms poroms reikia bent 4 dalyvių.');
    }
    if (StageKind.of(s) != null && flow != null) {
      if (fed.contains(id) && flow.players < 2) {
        problems.add('Į šį etapą neateina bent du žaidėjai.');
      }
      if (flow.players >= 2 &&
          flow.rest == 0 &&
          !const {null, '', 'none', 'later'}.contains(s['drop_to'])) {
        problems.add('Toliau eina visi, paguodai nieko nelieka.');
      }
    }
    final leads = {s['advance_to'], s['drop_to']}
        .any((t) => !const {null, '', 'none'}.contains(t));
    if (stages.length > 1 && !fed.contains(id) && !leads) {
      problems.add('Etapas nesusietas su kitais: jis vyks atskirai.');
    }
    if (problems.isNotEmpty) result[id] = problems;
  }
  return result;
}

/// Paruošta turnyro eiga. Sukurtus etapus galima keisti kaip įprastus.
enum StageTemplate {
  groupsFinal(
    'Grupės, tada finalai',
    'Visi sužaidžia kelis mačus, geriausi kovoja dėl prizų. Tinka dažniausiai.',
  ),
  knockoutConsolation(
    'Atkrintamosios su paguoda',
    'Pralaimėję pirmą mačą žaidžia paguodos turnyrą, todėl niekas neišvyksta '
        'po vieno pralaimėjimo.',
  ),
  knockout(
    'Tik atkrintamosios',
    'Greičiausias variantas: pralaimėjęs iškrenta.',
  ),
  everyone(
    'Visi su visais',
    'Viena lentelė be finalų. Tinka mažam būriui.',
  ),
  swiss(
    'Šveicariška sistema',
    'Daug dalyvių, mažai laiko: visi žaidžia vienodai ratų su panašaus lygio '
        'varžovais.',
  ),
  rotating(
    'Besikeičiančios poros',
    'Registruojamasi po vieną, porininkas vis kitas, o rezultatai asmeniniai. '
        'Tinka tenisui, padeliui, paplūdimio tinkliniui.',
  ),
  ladderFinal(
    'Piramidė, tada finalai',
    'Ilgam laikotarpiui: žaidėjai patys kviečia vieni kitus, pabaigoje '
        'geriausi žaidžia finalus.',
  ),
  ladder(
    'Tik piramidė',
    'Nuolatinis reitingas be finalų.',
  );

  const StageTemplate(this.title, this.description);

  final String title;
  final String description;

  bool get hasGroups => this == groupsFinal;
  bool get picksBest => this == groupsFinal || this == ladderFinal;

  /// Ar galima rinktis, kad likusieji žaistų paguodos turnyrą.
  bool get optionalConsolation => picksBest;
}

/// Šablonas su organizatoriaus pasirinkimais.
class StagePreset {
  const StagePreset({
    required this.template,
    this.groups = 4,
    this.advancing = 2,
    this.consolation = true,
    this.mode = StageMode.players,
    this.rounds = 3,
    this.days = 7,
  });

  /// Siūlomi skaičiai pagal laukiamą dalyvių skaičių.
  factory StagePreset.suggested(
    StageTemplate template,
    int players, {
    StageMode mode = StageMode.players,
  }) {
    if (template == StageTemplate.ladderFinal) {
      // Didžiausias pilnas atkrintamųjų medis iš pirmos pusės.
      var best = 2;
      while (best * 4 <= players) {
        best *= 2;
      }
      return StagePreset(
        template: template,
        advancing: best,
        consolation: players - best >= 2,
        mode: mode,
      );
    }
    final groups = players < 6 ? 1 : (players / 4).round().clamp(2, 26);
    return StagePreset(
      template: template,
      groups: groups,
      consolation: players >= 8,
      mode: mode,
    );
  }

  final StageTemplate template;
  final int groups;
  final int advancing;
  final bool consolation;
  final StageMode mode;

  /// Besikeičiančių porų ratai ir kiek dienų skiriama vienam.
  final int rounds;
  final int days;

  StagePreset copyWith({
    int? rounds,
    int? days,
    int? groups,
    int? advancing,
    bool? consolation,
    StageMode? mode,
  }) =>
      StagePreset(
        template: template,
        groups: groups ?? this.groups,
        advancing: advancing ?? this.advancing,
        consolation: consolation ?? this.consolation,
        mode: mode ?? this.mode,
        rounds: rounds ?? this.rounds,
        days: days ?? this.days,
      );

  /// Etapai vienam divizionui. [idBase] turi būti unikalus divizionui.
  List<Map<String, dynamic>> build(String division, String idBase) {
    Map<String, dynamic> stage(int i, String name, StageKind kind) => newStage(
          id: '${idBase}_$i',
          name: name,
          division: division,
          kind: kind,
          mode: mode,
        );
    List<Map<String, dynamic>> withFinals(
      Map<String, dynamic> first, {
      required bool consolation,
    }) {
      final last = stage(2, 'Finalas', StageKind.knockout)
        ..['playoff_places'] = 'Dėl 3 vietos';
      first['advance_to'] = last['id'];
      if (!consolation) return [first, last];
      final other = stage(3, 'Paguodos turnyras', StageKind.knockout);
      first['drop_to'] = other['id'];
      return [first, other, last];
    }

    return switch (template) {
      StageTemplate.groupsFinal => withFinals(
          stage(1, 'Grupės', StageKind.groups)
            ..['group_count'] = groups
            ..['advancing_players'] = advancing,
          consolation: consolation,
        ),
      StageTemplate.ladderFinal => withFinals(
          stage(1, 'Piramidė', StageKind.ladder)
            ..['advancing_players'] = advancing,
          consolation: consolation,
        ),
      StageTemplate.knockoutConsolation => withFinals(
          stage(1, 'Pirmas mačas', StageKind.qualifier),
          consolation: true,
        ),
      StageTemplate.knockout => [
          stage(1, 'Atkrintamosios', StageKind.knockout)
            ..['playoff_places'] = 'Dėl 3 vietos',
        ],
      StageTemplate.everyone => [
          stage(1, 'Visi su visais', StageKind.groups)..['group_count'] = 1,
        ],
      StageTemplate.swiss => [
          stage(1, 'Šveicariška sistema', StageKind.swiss)..['group_count'] = 1,
        ],
      StageTemplate.ladder => [stage(1, 'Piramidė', StageKind.ladder)],
      StageTemplate.rotating => [
          stage(1, 'Besikeičiančios poros', StageKind.rotating)
            ..['rotation_rounds'] = rounds
            ..['rotation_days'] = days
            ..['rotation_final'] = true,
        ],
    };
  }
}
