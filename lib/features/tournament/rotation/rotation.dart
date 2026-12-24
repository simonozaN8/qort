import '../../../core/utils/datetime_utils.dart';
import '../match_scoring.dart';
import '../stage_mode.dart';

// Besikeičiančios poros: žaidėjai registruojasi po vieną, kas ratą gauna naują
// ketvertą (5–7, kai nesidalija) ir jame žaidžia trumpus mačus su skirtingais
// porininkais. Taškai asmeniniai. Taisykles tvarko serveris.

bool isRotatingFormat(dynamic format) => '$format'.contains('Rotating');

bool hasRotation(dynamic stages) => (stages is List ? stages : [?stages])
    .any((s) => s is Map && isRotatingFormat(s['format']));

int rotationRounds(Map stage) => _clamp(stage['rotation_rounds'], 3, 20);
int rotationDays(Map stage) => _clamp(stage['rotation_days'], 7, 90);
int rotationMinGames(Map stage) => _clamp(stage['rotation_min_games'], 3, 60);
bool rotationHasFinal(Map stage) => stage['rotation_final'] != false;

int _clamp(dynamic value, int fallback, int max) =>
    (int.tryParse('$value') ?? fallback).clamp(1, max);

/// Grupių dydžiai kaip serveryje: ketvertai, o likę žaidėjai — po vieną į
/// pirmąsias grupes.
List<int> rotationGroupSizes(int players) {
  final groups = players ~/ 4;
  return [
    for (var i = 0; i < groups; i++)
      players ~/ groups + (i < players % groups ? 1 : 0),
  ];
}

/// Trumpų mačų grupėje: ketverte 3, didesnėje — tiek, kiek žaidėjų.
int rotationGamesFor(int size) => size == 4 ? 3 : size;

int rotationTotalGames(Map stage, int players) {
  if (players < 4) return 0;
  int games(int n) =>
      rotationGroupSizes(n).fold(0, (sum, s) => sum + rotationGamesFor(s));
  final rounds = rotationRounds(stage);
  return rotationHasFinal(stage) && rounds > 1 && players >= 8
      ? games(players) * (rounds - 1) + 3 + games(players - 4)
      : games(players) * rounds;
}

class RotationPlayer {
  RotationPlayer(Map m)
      : id = m['id'].toString(),
        name = m['name']?.toString() ?? 'Žaidėjas',
        accepts = m['accepts'] as bool?,
        confirmed = m['confirmed'] == true;

  final String id;
  final String name;
  final bool? accepts;
  final bool confirmed;
}

/// Vienas trumpas mačas grupėje. [score] — null, kol nesužaistas.
class RotationGame {
  RotationGame(Map m)
      : a = [for (final id in m['a'] as List) id.toString()],
        b = [for (final id in m['b'] as List) id.toString()],
        score = m['s'] is List
            ? (
                ((m['s'] as List)[0] as num).toInt(),
                ((m['s'] as List)[1] as num).toInt(),
              )
            : null,
        sets = [
          if (m['sets'] is List)
            for (final s in m['sets'] as List)
              (((s as List)[0] as num).toInt(), (s[1] as num).toInt()),
        ];

  final List<String> a;
  final List<String> b;
  final ScorePair? score;

  /// Setų rezultatai, kai žaidžiama setais.
  final List<ScorePair> sets;
}

/// Grupės susitikimas: vienas laikas ir keli mačai.
class RotationMeeting {
  RotationMeeting(this.json, {String? mode, Map? scoring})
      : scoring = MatchScoring.of(
            {...?(scoring ?? json['scoring'] as Map?), 'format': 'Rotating'}),
        players = [
          for (final p in json['players'] as List? ?? const [])
            RotationPlayer(p as Map),
        ],
        games = [for (final g in json['games'] as List) RotationGame(g as Map)],
        mode = StageMode.of(
            {'scheduling_type': mode ?? json['stage_mode']?.toString()});

  final Map<String, dynamic> json;
  final List<RotationPlayer> players;
  final List<RotationGame> games;
  final StageMode mode;
  final MatchScoring scoring;

  String get id => json['id'].toString();
  String get stageId => json['stage'].toString();
  String get status => json['status'].toString();
  int get round => (json['round'] as num).toInt();
  int get number => (json['num'] as num).toInt();
  bool get isFinal => json['is_final'] == true;
  bool get agreed => json['agreed'] == true;
  bool get isOpen => status == 'open';
  bool get isWaiting => status == 'waiting';
  bool get isDone => status == 'completed' || status == 'cancelled';
  String? get tournamentName => json['tournament_name']?.toString();
  String? get location => json['location']?.toString();
  String? get proposedLocation => json['proposed_location']?.toString();
  String? get proposedBy => json['proposed_by']?.toString();
  String? get submittedBy => json['submitted_by']?.toString();
  String? get disputeReason => json['dispute_reason']?.toString();
  DateTime? get time => _time('scheduled_time');
  DateTime? get proposed => _time('proposed_time');
  DateTime? get confirmUntil => _time('confirm_until');
  DateTime? get deadline => DateTimeUtils.parseDateOnly(json['deadline']);

  DateTime? _time(String key) =>
      json[key] == null ? null : DateTimeUtils.fromIso(json[key].toString());

  String get title =>
      isFinal ? 'Finalas' : '$round ratas, $number grupė';

  bool has(String? userId) => players.any((p) => p.id == userId);

  RotationPlayer? player(String? userId) =>
      players.where((p) => p.id == userId).firstOrNull;

  String nameOf(String id) => player(id)?.name ?? 'Žaidėjas';

  /// Vardas be pavardės, jei grupėje jis vienintelis toks.
  String shortNameOf(String id) {
    String first(String name) => name.trim().split(RegExp(r'\s+')).first;
    final name = nameOf(id);
    final same = players.where((p) => first(p.name) == first(name)).length;
    return same > 1 ? name : first(name);
  }

  String shortNamesOf(Iterable<String> ids) =>
      ids.map(shortNameOf).join(' ir ');

  /// Mačo skaičiai: setai arba vienas taškų rezultatas.
  List<ScorePair> detailOf(RotationGame g) =>
      g.sets.isNotEmpty ? g.sets : [?g.score];

  String othersThan(String? userId) =>
      [for (final p in players) if (p.id != userId) p.name].join(', ');

  bool hasProposal(DateTime now) =>
      isOpen && proposed != null && proposed!.isAfter(now);

  /// Žaidėjai laiką derinasi patys: ne organizatoriaus etape ir kol laiko
  /// neskyrė organizatorius.
  bool get playersArrange =>
      mode != StageMode.organizer && (time == null || agreed);

  /// Ko laukiama iš žaidėjo.
  bool needsAnswer(String? userId, DateTime now) =>
      hasProposal(now) &&
      proposedBy != userId &&
      player(userId) != null &&
      player(userId)!.accepts == null;

  bool needsConfirm(String? userId) =>
      isWaiting && player(userId)?.confirmed == false;

  bool needsAction(String? userId, DateTime now) =>
      needsAnswer(userId, now) ||
      needsConfirm(userId) ||
      (isOpen &&
          mode != StageMode.organizer &&
          has(userId) &&
          !hasProposal(now) &&
          (time == null ||
              time!.add(const Duration(hours: 1)).isBefore(now)));
}

class RotationRow {
  RotationRow(Map m)
      : userId = m['user_id'].toString(),
        name = m['name']?.toString() ?? 'Žaidėjas',
        games = (m['games'] as num).toInt(),
        wins = (m['wins'] as num).toInt(),
        points = (m['points'] as num).toInt(),
        against = (m['against'] as num?)?.toInt() ?? 0,
        average = (m['average'] as num).toDouble(),
        enough = m['enough'] == true,
        place = (m['place'] as num).toInt();

  final String userId;
  final String name;
  final int games;
  final int wins;
  final int points;
  final int against;
  final double average;

  /// Sužaidė tiek mačų, kiek reikalauja organizatorius.
  final bool enough;
  final int place;
}

typedef RotationResult = ({int games, int wins, int points, int against});

/// Etapo būsena iš `rotation_state`.
class RotationStage {
  RotationStage(Map m)
      : id = m['stage'].toString(),
        round = (m['round'] as num).toInt(),
        rounds = (m['rounds'] as num).toInt(),
        minGames = (m['min_games'] as num).toInt(),
        scoring = MatchScoring.of(
            {...?(m['scoring'] as Map?), 'format': 'Rotating'}),
        meetings = [
          for (final x in m['meetings'] as List)
            RotationMeeting(
              Map<String, dynamic>.from(x as Map),
              mode: m['stage_mode']?.toString() ?? '',
              scoring: m['scoring'] as Map?,
            ),
        ],
        table = [for (final x in m['table'] as List) RotationRow(x as Map)];

  final String id;
  final int round;
  final int rounds;
  final int minGames;
  final MatchScoring scoring;
  final List<RotationMeeting> meetings;
  final List<RotationRow> table;

  RotationMeeting? get finalMeeting =>
      meetings.where((m) => m.isFinal).firstOrNull;

  /// Finalininkų rezultatai vien finale: jie lemia pirmas vietas. Tuščia, kol
  /// finalas neužskaitytas. Skaičiuojama kaip serveryje: trumpas lemiamas
  /// setas yra 1:0.
  late final Map<String, RotationResult> finalResults = () {
    final m = finalMeeting;
    final results = <String, RotationResult>{};
    if (m == null || m.status != 'completed') return results;
    for (final g in m.games) {
      final score = g.score;
      if (score == null) continue;
      var own = 0;
      var other = 0;
      for (final (i, (a, b)) in m.detailOf(g).indexed) {
        final short = scoring.sets &&
            scoring.lastSetTo > scoring.setTo &&
            i > 0 &&
            i == 2 * scoring.setsToWin - 2;
        own += short ? (a > b ? 1 : 0) : a;
        other += short ? (b > a ? 1 : 0) : b;
      }
      void add(List<String> ids, bool won, int points, int against) {
        for (final id in ids) {
          final r = results[id];
          results[id] = (
            games: (r?.games ?? 0) + 1,
            wins: (r?.wins ?? 0) + (won ? 1 : 0),
            points: (r?.points ?? 0) + points,
            against: (r?.against ?? 0) + against,
          );
        }
      }

      add(g.a, score.$1 > score.$2, own, other);
      add(g.b, score.$2 > score.$1, other, own);
    }
    return results;
  }();

  int get unfinished =>
      meetings.where((m) => m.round == round && !m.isDone).length;
}

/// Susitikimai kaip mačų eilutės organizatoriaus apžvalgai: ji skaičiuoja tik
/// būsenas, laikus ir kas žaidė.
List<Map<String, dynamic>> rotationAsMatches(List<RotationStage> stages) => [
      for (final s in stages)
        for (final m in s.meetings)
          {
            'id': m.id,
            'stage': s.id,
            'round': m.round,
            'match_num': m.number,
            'player1_id': m.players.firstOrNull?.id,
            'player2_id': m.players.lastOrNull?.id,
            'players': [for (final p in m.players) p.id],
            'status': switch (m.status) {
              'open' => 'pending',
              'waiting' => 'played_waiting',
              final other => other,
            },
            'scheduled_time': m.json['scheduled_time'],
          },
    ];
