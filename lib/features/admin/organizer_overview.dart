import '../../core/utils/datetime_utils.dart';
import '../tournament/tournament_engine.dart';
import '../tournament/tournament_placement.dart' show isByeMatch;

/// Kas organizatoriui turnyre svarbiausia dabar.
enum OrganizerStep {
  addStages,
  waitParticipants,
  createMatches,
  playMatches,
  nextRound,
  passOn,
  chooseRouting,
  finish,
  closed,
}

/// Etapo eiga ir tai, ką su juo galima daryti.
class StageProgress {
  const StageProgress({
    required this.stage,
    required this.total,
    required this.done,
    required this.open,
    required this.started,
    required this.isLadder,
    required this.passedOn,
    required this.step,
    this.swissRound,
    this.swissRounds,
    this.swissUnfinished = 0,
  });

  final Map<String, dynamic> stage;

  /// Mačai be laisvų ratų (BYE).
  final int total;
  final int done;

  /// Abu varžovai žinomi, o rezultato nėra.
  final int open;
  final bool started;
  final bool isLadder;

  /// Dalyviai jau perduoti toliau: likę mačai nieko nebelemia.
  final bool passedOn;

  /// [OrganizerStep.nextRound], [OrganizerStep.passOn],
  /// [OrganizerStep.chooseRouting] arba null, kai daryti nėra ko.
  final OrganizerStep? step;
  final int? swissRound;
  final int? swissRounds;
  final int swissUnfinished;

  String get id => stage['id'].toString();
  String get name => stage['name']?.toString() ?? 'Etapas';
  String get division => stage['division']?.toString() ?? 'Visi';

  /// Ar veiksmui nebėra ko laukti. Piramidė pati nesibaigia, tad jos
  /// pabaigą rodo etapo data.
  bool readyAt(DateTime now) {
    if (step == null) return false;
    if (!isLadder) return open == 0;
    final end = _endOfDay(stage['end_date']);
    return end != null && now.isAfter(end);
  }
}

class OrganizerOverview {
  const OrganizerOverview._({
    required this.step,
    required this.stage,
    required this.stages,
    required this.openMatches,
    required this.totalMatches,
    required this.participants,
    required this.disputed,
    required this.unconfirmed,
    required this.overdue,
    required this.unscheduled,
    required this.withoutDivision,
    required this.unpaid,
    required this.notPlayed,
  });

  factory OrganizerOverview.of({
    required bool closed,
    required List<Map<String, dynamic>> stages,
    required List<Map<String, dynamic>> matches,
    required List<Map<String, dynamic>> participants,
    required List<String> divisions,
    required bool hasFee,
    required DateTime now,
  }) {
    final real = matches.where((m) => !isByeMatch(m)).toList();
    final progress = [
      for (final s in stages) _progress(s, stages, matches, participants),
    ];
    // Perduoto etapo nesužaistų mačų nebelaukiama.
    final left = {
      for (final s in progress)
        if (s.passedOn) s.isLadder ? 'ladder' : s.id,
    }..removeAll([
        for (final s in progress)
          if (!s.passedOn && s.isLadder) 'ladder',
      ]);
    final open =
        real.where((m) => _isOpen(m) && !left.contains(m['stage'])).toList();
    final started = progress.any((s) => s.started);

    OrganizerStep step;
    StageProgress? current;
    if (closed) {
      step = OrganizerStep.closed;
    } else if (stages.isEmpty) {
      step = OrganizerStep.addStages;
    } else if (!started) {
      step = participants.length < 2
          ? OrganizerStep.waitParticipants
          : OrganizerStep.createMatches;
    } else {
      current = progress.where((s) => s.readyAt(now)).firstOrNull;
      final ladderRuns = progress.any((s) {
        if (!s.isLadder || !s.started || s.readyAt(now)) return false;
        if (s.step == null && _hasTarget(s.stage)) return false;
        final end = _endOfDay(s.stage['end_date']);
        return end == null || !now.isAfter(end);
      });
      step = current?.step ??
          (open.isNotEmpty || ladderRuns
              ? OrganizerStep.playMatches
              : OrganizerStep.finish);
    }

    bool organizerSchedules(Map<String, dynamic> m) {
      final stage = stages.where((s) => s['id'] == m['stage']).firstOrNull;
      final type = stage?['scheduling_type']?.toString() ?? '';
      if (type.startsWith('Organizatorius')) return true;
      return type.startsWith('Mišrus') &&
          !TournamentEngine.isRoundRobinFormat(stage?['format']?.toString());
    }

    bool stageEnding(Map<String, dynamic> m) {
      final stage = stages.where((s) => s['id'] == m['stage']).firstOrNull;
      final end = _endOfDay(stage?['end_date']);
      return end != null && now.isAfter(end.subtract(const Duration(days: 7)));
    }

    final drawn = <String>{};
    final played = <String>{};
    for (final m in real) {
      for (final id in [m['player1_id'], m['player2_id']]) {
        if (id == null) continue;
        drawn.add(id.toString());
        if (m['status'] == 'completed' ||
            m['status'] == 'played_waiting' ||
            m['status'] == 'disputed') {
          played.add(id.toString());
        }
      }
    }
    final done = real.where(_isDone).length;

    return OrganizerOverview._(
      step: step,
      stage: current,
      stages: progress,
      openMatches: open.length,
      totalMatches: real.length,
      participants: participants.length,
      disputed: [
        if (!closed)
          for (final m in real)
            if (m['status'] == 'disputed') m,
      ],
      unconfirmed: [
        if (!closed)
          for (final m in real)
            if (m['status'] == 'played_waiting') m,
      ],
      overdue: [
        if (!closed)
          for (final m in open)
            if (_isWaitingToBePlayed(m) &&
                (_time(m)?.isBefore(now.subtract(const Duration(hours: 3))) ??
                    false))
              m,
      ],
      unscheduled: [
        if (!closed)
          for (final m in open)
            if (_isWaitingToBePlayed(m) &&
                _time(m) == null &&
                (organizerSchedules(m) || stageEnding(m)))
              m,
      ],
      withoutDivision: closed || started || stages.isEmpty
          ? const []
          : TournamentEngine.withoutDivision(
              participants,
              stages: stages,
              divisions: divisions,
            ),
      unpaid: [
        if (!closed && hasFee)
          for (final p in participants)
            if (isUnpaidParticipant(p)) p,
      ],
      // Turnyro pradžioje dar niekas nežaidęs — tai ne problema.
      notPlayed: [
        if (!closed && done * 2 >= real.length)
          for (final p in participants)
            if (p['is_injured'] != true &&
                drawn.contains(p['user_id'].toString()) &&
                !played.contains(p['user_id'].toString()))
              p,
      ],
    );
  }

  final OrganizerStep step;

  /// Etapas, kuriam skirtas [step], jei jis skirtas vienam etapui.
  final StageProgress? stage;
  final List<StageProgress> stages;
  final int openMatches;
  final int totalMatches;
  final int participants;

  final List<Map<String, dynamic>> disputed;
  final List<Map<String, dynamic>> unconfirmed;
  final List<Map<String, dynamic>> overdue;
  final List<Map<String, dynamic>> unscheduled;
  final List<Map<String, dynamic>> withoutDivision;
  final List<Map<String, dynamic>> unpaid;
  final List<Map<String, dynamic>> notPlayed;

  /// 0 — registracija, 1 — etapai, 2 — pabaiga.
  int get phase => switch (step) {
        OrganizerStep.addStages ||
        OrganizerStep.waitParticipants ||
        OrganizerStep.createMatches =>
          0,
        OrganizerStep.finish || OrganizerStep.closed => 2,
        _ => 1,
      };
}

/// Serveris rašo `paid` ir `unpaid`; `paid_cash` ir `pending` — senesni įrašai.
bool isPaidToOrganizer(Map participant) =>
    const {'paid', 'paid_cash'}.contains(participant['payment_status']);

bool isUnpaidParticipant(Map participant) =>
    const {'unpaid', 'pending', 'needs_payment'}
        .contains(participant['payment_status']);

StageProgress _progress(
  Map<String, dynamic> stage,
  List<Map<String, dynamic>> stages,
  List<Map<String, dynamic>> matches,
  List<Map<String, dynamic>> participants,
) {
  final isLadder = TournamentEngine.isLadderFormat(stage['format']?.toString());
  final division = stage['division']?.toString() ?? 'Visi';
  final inLadder = {
    if (isLadder)
      for (final p in participants)
        if (p['ladder_position'] != null &&
            (division == 'Visi' ||
                p['division'] == null ||
                p['division'] == division))
          p['user_id'],
  };
  final own = [
    for (final m in matches)
      if (!isByeMatch(m) &&
          (m['stage'] == stage['id'] ||
              // Piramidės iššūkiai etapo id neturi.
              (m['stage'] == 'ladder' && inLadder.contains(m['player1_id']))))
        m,
  ];
  final started = own.isNotEmpty ||
      inLadder.isNotEmpty ||
      matches.any((m) => m['stage'] == stage['id']);
  final swiss =
      TournamentEngine.swissGroupsWithRoundsLeft(stage, matches, participants);

  final passedOn = TournamentEngine.alreadyPassedOn(stage, stages, matches);
  // Kitas etapas jau gavo dalyvių iš kitur ir laukia šio, net jei čia
  // nesusidarė nė vienas mačas.
  final awaited = stages.any((t) =>
      t['entrants'] is Map &&
      !(t['entrants'] as Map).containsKey(stage['id']) &&
      (stage['advance_to'] == t['id'] || stage['drop_to'] == t['id']));

  OrganizerStep? step;
  if ((started || awaited) && !passedOn) {
    if (swiss.isNotEmpty) {
      step = OrganizerStep.nextRound;
    } else if (_hasTarget(stage)) {
      step = OrganizerStep.passOn;
    } else if (stage['advance_to'] == 'later' || stage['drop_to'] == 'later') {
      step = OrganizerStep.chooseRouting;
    }
  }
  return StageProgress(
    stage: stage,
    total: own.length,
    done: own.where(_isDone).length,
    open: own.where(_isOpen).length,
    started: started,
    isLadder: isLadder,
    passedOn: passedOn,
    step: step,
    swissRound: swiss.firstOrNull?.round,
    swissRounds: swiss.firstOrNull?.total,
    swissUnfinished: swiss.fold(0, (n, g) => n + g.unfinished),
  );
}

bool _hasTarget(Map<String, dynamic> stage) => [stage['advance_to'], stage['drop_to']]
    .any((t) => !const {null, '', 'none', 'later'}.contains(t));

bool _isDone(Map<String, dynamic> m) => m['status'] == 'completed' || m['status'] == 'cancelled';

bool _isOpen(Map<String, dynamic> m) =>
    !_isDone(m) && m['player1_id'] != null && m['player2_id'] != null;

bool _isWaitingToBePlayed(Map<String, dynamic> m) =>
    m['status'] != 'played_waiting' && m['status'] != 'disputed';

DateTime? _time(Map<String, dynamic> m) => _parse(m['scheduled_time']);

DateTime? _endOfDay(dynamic date) {
  final d = DateTimeUtils.parseDateOnly(date);
  return d == null ? null : DateTime(d.year, d.month, d.day, 23, 59, 59);
}

DateTime? _parse(dynamic raw) {
  if (raw == null || raw.toString().isEmpty) return null;
  try {
    return DateTimeUtils.fromIso(raw.toString());
  } catch (_) {
    return null;
  }
}
