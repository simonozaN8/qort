import '../../core/constants/match_constants.dart';
import 'tournament_engine.dart';

/// Kas etape veda rezultatus ir derina laikus. Organizatorius rezultatą gali
/// įvesti ar pataisyti visada.
enum StageMode {
  players('Tik Žaidėjai (Patys tariasi)', 'Patys dalyviai'),

  /// Savaitgalio turnyrams su daug aikštelių: rezultatą įveda, kas pirmas
  /// spėja — dalyviai arba organizatorius.
  mixed('Mišrus (Dalyviai ir organizatorius)', 'Dalyviai ir organizatorius'),
  organizer('Organizatorius (Veda viską)', 'Tik organizatorius');

  const StageMode(this.label, this.title);

  /// Taip režimas įrašomas `stages_config.scheduling_type`.
  final String label;

  /// Taip rodomas organizatoriui.
  final String title;

  static StageMode of(Map? stage) {
    final type = stage?['scheduling_type']?.toString() ?? '';
    // Ankstesnis pavadinimas — „Mišrus (Org. nuo Atkrintamųjų)“.
    if (type.startsWith('Mišrus')) return mixed;
    if (type.startsWith('Organizatorius')) return organizer;
    return players;
  }

  static String confirmTimeLabel(Map? stage) =>
      MatchConstants.confirmMinutesOptions[
          int.tryParse('${stage?['confirm_minutes'] ?? ''}')] ??
      MatchConstants.confirmMinutesOptions[
          MatchConstants.defaultConfirmMinutes]!;

  static StageMode ofMatch(Map match, List<dynamic> stages) =>
      of(stageOf(match, stages));

  static Map? stageOf(Map match, List<dynamic> stages) =>
      stages.whereType<Map>().where((s) =>
        s['id'] == match['stage'] ||
        // Piramidės iššūkiai etapo id neturi.
        (match['stage'] == 'ladder' &&
            TournamentEngine.isLadderFormat(s['format']?.toString())))
          .firstOrNull;

  /// Ar žaidėjas gali įvesti savo mačo rezultatą. Mišriame etape nelaukiama,
  /// kol organizatorius mačą aktyvuos.
  bool playerCanEnter(Map match) => switch (this) {
        organizer => false,
        players => match['status'] == 'active',
        mixed => match['status'] == 'active' ||
            (match['status'] == 'pending' && match['stage'] != 'ladder'),
      };
}

/// Lygiosios galimos tik lentelės mačuose, jei etapas jas leidžia.
bool tieAllowed(Map match, List<dynamic> stages) =>
    match['group_name'] != null &&
    StageMode.stageOf(match, stages)?['allow_ties'] == true;

/// Būsenos, kuriose žaidėjas gali pateikti rezultatą. Kitu atveju jį jau
/// įvedė varžovas arba organizatorius.
const resultOpenStatuses = [
  'pending',
  'scheduled',
  'active',
  'ready',
  'ongoing',
  'in_progress',
];
