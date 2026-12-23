import 'rotation/rotation.dart';
import 'tournament_placement.dart';

/// Paruošti, bet dar neįrašyti mačai. Organizatorius mato būtent tas poras,
/// kurios bus įrašytos patvirtinus (`TournamentEngine.commitPlan`).
class MatchPlan {
  const MatchPlan({
    required this.tournamentId,
    required this.draws,
    required this.fingerprint,
    this.sourceStageId,
    this.replaced = const [],
    this.tooSmall = const [],
    this.waiting = const [],
    this.stagesConfig,
    this.rotation = const [],
  });

  final String tournamentId;

  /// null — turnyro pradžia, kitaip etapas, kurio dalyviai perduodami toliau.
  final String? sourceStageId;
  final List<StageDraw> draws;

  /// Mačai, kurie bus ištrinti (senosios poros).
  final List<Map<String, dynamic>> replaced;

  /// Etapai, kuriems nėra bent dviejų dalyvių.
  final List<String> tooSmall;

  /// Etapai, kurių dalyvių dar laukiama; iki tol poros nesudaromos.
  final List<String> waiting;

  /// Įrašomi etapų nustatymai, jei planas juos keičia.
  final List<dynamic>? stagesConfig;

  /// Duomenys, iš kurių planas sudarytas. Jiems pasikeitus jis nebegalioja.
  final String fingerprint;

  /// Dabartinės besikeičiančių porų grupės, kurios bus pakeistos.
  final List<RotationStage> rotation;

  int get replacedCount =>
      replaced.where((m) => !isByeMatch(m)).length +
      rotation.fold(0, (n, s) => n + s.meetings.length);

  /// Prarandami jau įvesti rezultatai.
  int get lostResults =>
      rotation.fold(
        0,
        (n, s) =>
            n +
            s.meetings
                .where((m) => m.games.any((g) => g.score != null))
                .length,
      ) +
      replaced
      .where((m) =>
          !isByeMatch(m) &&
          const {'completed', 'played_waiting', 'disputed'}
              .contains(m['status']))
      .length;

  int get matchCount => draws.fold(0, (n, d) => n + d.matchCount);
}

/// Vieno etapo mačai.
class StageDraw {
  StageDraw(
    this.stage,
    this.rows, {
    this.ladder = const [],
    this.rotating = const [],
  });

  final Map stage;
  final List<Map<String, dynamic>> rows;

  /// Piramidėje mačų nėra: dalyviai nuo pirmos vietos.
  final List<({String participantId, String userId, int position, bool isNew})>
      ladder;

  /// Besikeičiančių porų dalyviai: jų grupes patvirtinus sudaro serveris.
  final List<String> rotating;

  String get name => '${stage['name'] ?? stage['id']}';

  /// Kiek mačų reikės sužaisti: be laisvų ratų.
  int get matchCount => rotating.isNotEmpty
      ? rotationGroupSizes(rotating.length)
          .fold(0, (n, size) => n + rotationGamesFor(size))
      : rows.where((m) => !isByeMatch(m)).length;

  /// Grupės pavadinimas → jos dalyviai. Atkrintamosiose tuščia.
  Map<String, List<String>> get groups {
    final result = <String, Set<String>>{};
    for (final m in rows) {
      if (m['group_name'] == null) continue;
      (result[m['group_name'].toString()] ??= {}).addAll([
        for (final id in [m['player1_id'], m['player2_id']])
          if (id != null) id.toString(),
      ]);
    }
    return {for (final e in result.entries) e.key: e.value.toList()};
  }

  /// Iškart žinomos poros: atkrintamųjų pirmas ratas ar šveicariško etapo
  /// pirmas ratas. null varžovas — laisvas ratas.
  List<(String, String?)> pairs([String? group]) => [
        for (final m in rows)
          if (m['round'] == 1 && m['group_name'] == group)
            if (m['player1_id'] != null)
              (m['player1_id'].toString(), m['player2_id']?.toString()),
      ];

  int get playerCount => ladder.isNotEmpty || rotating.isNotEmpty
      ? ladder.length + rotating.length
      : {
          for (final m in rows) ...[?m['player1_id'], ?m['player2_id']],
        }.length;
}

/// Kol organizatorius žiūrėjo, pasikeitė dalyviai, rezultatai ar nustatymai.
class MatchPlanOutdated implements Exception {
  const MatchPlanOutdated();

  @override
  String toString() =>
      'kol žiūrėjote, turnyro duomenys pasikeitė. Peržiūrėkite iš naujo';
}

/// Ko reikia perdavimo langui.
class HandoverData {
  HandoverData({
    required this.qualified,
    required this.eliminated,
    required List<Map<String, dynamic>> matches,
    required List<Map<String, dynamic>> participants,
  })  : unplayed = [
          for (final m in matches)
            if (!isByeMatch(m) &&
                m['player1_id'] != null &&
                m['player2_id'] != null &&
                m['status'] != 'completed' &&
                m['status'] != 'cancelled')
              m,
        ],
        _people = {for (final p in participants) p['user_id']: p};

  final List<Map<String, dynamic>> qualified;
  final List<Map<String, dynamic>> eliminated;
  final List<Map<String, dynamic>> unplayed;
  final Map<dynamic, Map<String, dynamic>> _people;

  String nameOf(dynamic id) =>
      _people[id]?['team_name']?.toString() ?? 'Žaidėjas';
  bool isInjured(dynamic id) => _people[id]?['is_injured'] == true;
}
