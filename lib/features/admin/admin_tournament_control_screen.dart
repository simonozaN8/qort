import 'dart:async';
import 'dart:io';
import 'dart:math' show max;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/theme/notification_bell.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_design_system.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/widgets/qort_form_help.dart';
import '../design/design_variants_screen.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/constants/query_limits.dart';
import '../../core/services/event_lifecycle_service.dart';
import '../../core/services/event_sponsor_service.dart';
import '../../core/services/pricing_tier_service.dart';
import '../../core/services/tournament_helper_service.dart';
import '../../core/services/tournament_registration_service.dart';
import '../../core/services/tournament_reminder_service.dart';
import '../../core/utils/datetime_utils.dart';
import '../../core/utils/tournament_stage_order.dart';
import '../../core/widgets/pricing_tier_display.dart' show formatPricingTierDate;
import 'package:intl/intl.dart';
import '../tournament/rotation/rotation.dart';
import '../tournament/rotation/rotation_service.dart';
import '../tournament/rotation/rotation_view.dart';
import '../tournament/match_score_dialog.dart';
import '../tournament/match_scoring.dart';
import '../tournament/stage_mode.dart';
import '../tournament/stage_setup.dart';
import '../tournament/tournament_detail_screen.dart';
import '../tournament/match_plan.dart';
import '../tournament/tournament_engine.dart';
import 'tournament_composer_widget.dart';
import 'organizer_overview.dart';
import 'stage_handover_screen.dart';
import 'stage_settings_card.dart';
import 'stage_template_screen.dart';
import 'organizer_matches_view.dart';
import 'organizer_overview_view.dart';
import 'organizer_participants_view.dart';
import 'dispute_resolution_dialog.dart';
import 'match_plan_view.dart';
import 'match_schedule_dialog.dart';
import 'tournament_finish_screen.dart';
import 'tournament_helpers_screen.dart';
import 'tournament_composer_share_sheet.dart';
import 'tournament_composer_preview.dart';
import '../../core/widgets/tournament_cover_color_filters.dart';
import 'tournament_sponsor_band.dart';

class AdminTournamentControlScreen extends StatefulWidget {
  final Map<String, dynamic> tournament;
  const AdminTournamentControlScreen({super.key, required this.tournament});

  @override
  State<AdminTournamentControlScreen> createState() =>
      _AdminTournamentControlScreenState();
}

class _AdminTournamentControlScreenState
    extends State<AdminTournamentControlScreen> {
  static const List<String> _sponsorLabelSuggestions = [
    "Generalinis rėmėjas",
    "Mecenatas",
    "Aukso rėmėjas",
    "Sidabro rėmėjas",
    "Partneris",
    "Bendradarbis",
  ];
  bool _isLoading = false;
  bool _isSuperAdmin = false;

  /// Null — vartotojas šio turnyro neveda (pvz. teisė ką tik atimta).
  TournamentRole? _role;
  bool get _isHelper => _role == TournamentRole.helper;
  String? get _ownId =>
      _isHelper ? Supabase.instance.client.auth.currentUser?.id : null;
  String? _eventStatus;
  List<dynamic> _participants = [];
  List<dynamic> _existingMatches = [];
  List<RotationStage> _rotation = [];
  Map<String, bool> _globalInjuries = {};

  List<Map<String, dynamic>> _stages = [];

  List<String> _tournamentDivisions = [];
  static const _nowTab = 'DABAR';
  static const _matchesTab = 'MAČAI';
  static const _participantsTab = 'DALYVIAI';
  static const _fixedTabs = [
    _nowTab,
    _matchesTab,
    _participantsTab,
    "BENDRA INFO",
  ];
  List<String> _tabs = [..._fixedTabs];
  String _selectedTab = _nowTab;

  /// Ką tik pridėti etapai rodomi išskleisti.
  final Set<String> _openStages = {};

  MatchFilter _matchFilter = MatchFilter.open;
  ParticipantFilter _participantFilter = ParticipantFilter.all;
  String? _participantDivision;
  bool _loadedOnce = false;
  final Map<String, String> _orphanGroupByUserId = {};
  File? _pendingCoverFile;
  Uint8List? _pendingCoverBytes;
  bool _flipHorizontal = false;
  String _coverFilterPreset = 'original';
  bool _pendingCoverTransforms = false;
  List<EventSponsor> _eventSponsors = [];
  bool _loadingSponsors = false;
  List<PricingTier> _pricingTiers = [];
  DateTime? _registrationDeadline;

  String _venueType = "Aikštelė";
  List<String> _venueTypes = [];
  final List<String> _defaultVenueTypes = [
    "Aikštelė",
    "Kortas",
    "Stalas",
    "Takelis",
    "Lenta",
    "Trasa",
    "Salė",
    "Sektorius",
    "Kitas (įrašyti savo...)",
  ];
  final TextEditingController _customVenueCtrl = TextEditingController();
  final TextEditingController _organizerCtrl = TextEditingController();
  final TextEditingController _organizerEmailCtrl = TextEditingController();
  final TextEditingController _organizerPhoneCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _venueTypes = List.from(_defaultVenueTypes);
    _loadIsSuperAdmin();
    _loadData();
    NotificationBell.changes.addListener(_refreshLive);
    _liveTimer =
        Timer.periodic(const Duration(seconds: 30), (_) => _refreshLive());
  }

  Timer? _liveTimer;
  bool _refreshing = false;

  @override
  void dispose() {
    NotificationBell.changes.removeListener(_refreshLive);
    _liveTimer?.cancel();
    super.dispose();
  }

  /// Tyliai atnaujina mačus ir dalyvius, kol organizatorius žiūri eigą. Etapų
  /// nustatymai neliečiami: jie gali būti dar neišsaugoti.
  Future<void> _refreshLive() async {
    const idle = {AppLifecycleState.paused, AppLifecycleState.hidden};
    bool ready() =>
        mounted &&
        _loadedOnce &&
        !_isLoading &&
        const {_nowTab, _matchesTab, _participantsTab}.contains(_selectedTab) &&
        ModalRoute.of(context)?.isCurrent == true;
    if (_refreshing ||
        !ready() ||
        idle.contains(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    _refreshing = true;
    final before = _existingMatches;
    final tId = widget.tournament['id'].toString();
    final client = Supabase.instance.client;
    try {
      final (people, matches, row, rotation) = await (
        client
            .from('tournament_participants')
            .select()
            .eq('tournament_id', tId)
            .limit(QueryLimits.tournamentParticipants)
            .then((rows) => rows),
        client
            .from('matches')
            .select()
            .eq('tournament_id', tId)
            .limit(QueryLimits.tournamentMatches)
            .then((rows) => rows),
        client
            .from('tournaments')
            .select('status, finished_at')
            .eq('id', tId)
            .maybeSingle()
            .then((row) => row),
        const RotationService().state(tId),
      ).wait;
      // Tuo metu pultas galėjo būti perkrautas arba atidarytas kitas langas.
      if (!ready() || !identical(before, _existingMatches)) return;
      setState(() {
        _participants = people;
        _existingMatches = matches;
        _rotation = rotation;
        if (row != null) widget.tournament.addAll(row);
      });
    } catch (_) {
      // Be ryšio lieka tai, kas rodoma; bus bandoma dar kartą.
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _loadIsSuperAdmin() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final data = await Supabase.instance.client
          .from('profiles')
          .select('is_super_admin')
          .eq('id', user.id)
          .single();
      if (mounted) {
        setState(() {
          _isSuperAdmin = data['is_super_admin'] as bool? ?? false;
        });
      }
    } catch (e) {
      debugPrint('Klaida kraunant super admin statusą: $e');
    }
  }

  List<Map<String, dynamic>> _stagesForDivision(String division) {
    return _stages.where((s) => s['division'] == division).toList();
  }

  String _stageDisplayName(String stageId, List<Map<String, dynamic>> stages) {
    for (final s in stages) {
      if (s['id'].toString() == stageId) {
        return s['name']?.toString() ?? 'Etapas';
      }
    }
    return 'Etapas';
  }

  List<String> _validRoutingIdsForDivision(String division) {
    return [
      'none',
      'later',
      ..._stagesForDivision(division).map((s) => s['id'].toString()),
    ];
  }

  /// Grąžina (A, B) porą, jei divizione aptiktas routing ciklas.
  (String, String)? _findRoutingCycleInDivision(String division) {
    final divStages = _stagesForDivision(division);
    if (divStages.length < 2) return null;

    final ids = divStages.map((s) => s['id'].toString()).toSet();
    final adjacency = <String, List<String>>{for (final id in ids) id: []};

    for (final s in divStages) {
      final id = s['id'].toString();
      for (final key in ['advance_to', 'drop_to']) {
        final target = s[key]?.toString() ?? 'none';
        if (target != 'none' &&
            target != 'later' &&
            ids.contains(target)) {
          adjacency[id]!.add(target);
        }
      }
    }

    final visiting = <String>{};
    final visited = <String>{};
    String? cycleA;
    String? cycleB;

    bool dfs(String node, List<String> path) {
      if (visiting.contains(node)) {
        final idx = path.indexOf(node);
        if (idx >= 0) {
          cycleA = path[idx];
          cycleB = idx + 1 < path.length ? path[idx + 1] : node;
        } else if (path.isNotEmpty) {
          cycleA = path.last;
          cycleB = node;
        } else {
          cycleA = node;
          cycleB = node;
        }
        return true;
      }
      if (visited.contains(node)) return false;

      visiting.add(node);
      path.add(node);
      for (final next in adjacency[node] ?? []) {
        if (dfs(next, path)) return true;
      }
      path.removeLast();
      visiting.remove(node);
      visited.add(node);
      return false;
    }

    for (final id in ids) {
      if (!visited.contains(id) && dfs(id, [])) {
        return (
          _stageDisplayName(cycleA!, divStages),
          _stageDisplayName(cycleB!, divStages),
        );
      }
    }
    return null;
  }

  /// Prieš save: self-reference ir neegzistuojantys target'ai → reset į none.
  bool _sanitizeStageRouting({bool showMessages = false}) {
    var changed = false;
    final messages = <String>[];

    for (var i = 0; i < _stages.length; i++) {
      final stage = _stages[i];
      final stageId = stage['id'].toString();
      final division = stage['division']?.toString() ?? '';
      final validIds = _validRoutingIdsForDivision(division);

      for (final key in ['advance_to', 'drop_to']) {
        final value = stage[key]?.toString() ?? 'none';
        if (value == stageId) {
          stage[key] = 'none';
          changed = true;
          messages.add('Etapas negali nukreipti į save patį.');
        } else if (value != 'none' &&
            value != 'later' &&
            !validIds.contains(value)) {
          stage[key] = 'none';
          changed = true;
          messages.add(
            'Nuoroda į neegzistuojantį etapą pašalinta (${stage['name']}).',
          );
        }
      }
    }

    if (showMessages && messages.isNotEmpty && mounted) {
      for (final msg in messages.toSet()) {
        _showInfo(msg);
      }
    }
    return changed;
  }

  Future<bool> _validateStagesBeforeSave() async {
    if (_sanitizeStageRouting(showMessages: true)) {
      setState(() {});
    }

    for (final division in _tournamentDivisions) {
      final cycle = _findRoutingCycleInDivision(division);
      if (cycle == null) continue;

      if (!mounted) return false;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: QortColors.surface,
          title: const Text(
            'Etapai veda ratu',
            style: TextStyle(color: QortColors.textPrimary),
          ),
          content: Text(
            'Iš etapo „${cycle.$1}“ žaidėjai eina į „${cycle.$2}“ ir vėl '
            'grįžta. Pakeiskite, kur jie eina toliau.',
            style: const TextStyle(color: QortColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Supratau'),
            ),
          ],
        ),
      );
      return false;
    }
    return true;
  }

  bool _stageStarted(Map stage) => TournamentEngine.isLadderFormat('${stage['format']}')
      ? _participants.any((p) =>
          p['ladder_position'] != null &&
          (stage['division'] == 'Visi' ||
              p['division'] == null ||
              p['division'] == stage['division']))
      : _existingMatches.any((m) => m['stage'] == stage['id']) ||
          _rotation.any((s) => s.id == stage['id'].toString());

  bool _divisionStarted(String division) =>
      _stagesForDivision(division).any(_stageStarted);

  int _divisionPlayers(String division) {
    final one = TournamentEngine.hasOneDivision(_stages, _tournamentDivisions);
    return _participants
        .where((p) =>
            division == 'Visi' ||
            p['division'] == division ||
            (one && p['division'] == null))
        .length;
  }

  Future<void> _openTemplates(String division) async {
    final registered = _divisionPlayers(division);
    final places = _tournamentDivisions.length > 1
        ? 0
        : int.tryParse('${widget.tournament['max_participants']}') ?? 0;
    final expected = max(registered, places);
    final choice = await StageTemplateScreen.open(
      context,
      division: division,
      players: expected < 2 ? 16 : expected,
      existing: _stagesForDivision(division).length,
      otherDivisions: [
        for (final d in _tournamentDivisions)
          if (d != division && !_divisionStarted(d)) d,
      ],
    );
    if (choice == null || !mounted) return;
    final targets = [
      division,
      if (choice.allDivisions)
        for (final d in _tournamentDivisions)
          if (d != division && !_divisionStarted(d)) d,
    ];
    final now = DateTime.now().millisecondsSinceEpoch;
    setState(() {
      _stages = [
        for (final s in _stages)
          if (!targets.contains(s['division'])) s,
        for (final (i, d) in targets.indexed)
          ...choice.preset.build(d, 'stage_${now}_$i'),
      ];
    });
    await _saveSettings();
  }

  /// Naujas etapas. Su [from] ir [link] jis iškart susiejamas su ankstesniu.
  void _addStage(String division, {Map<String, dynamic>? from, String? link}) {
    final consolation = link == 'drop_to';
    final stage = newStage(
      id: 'stage_${DateTime.now().millisecondsSinceEpoch}_n',
      name: link == null
          ? 'Naujas etapas'
          : consolation
              ? 'Paguodos turnyras'
              : 'Finalas',
      division: division,
      kind: link == null ? StageKind.groups : StageKind.knockout,
      mode: StageMode.of(from ?? _stagesForDivision(division).lastOrNull),
    );
    setState(() {
      if (from != null && link != null) from[link] = stage['id'];
      _stages.add(stage);
      _openStages.add(stage['id'].toString());
    });
  }

  void _deleteStage(Map<String, dynamic> stage) => setState(() {
        _stages.remove(stage);
        for (final s in _stages) {
          for (final link in ['advance_to', 'drop_to']) {
            if (s[link] == stage['id']) s[link] = 'none';
          }
        }
      });

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final tId = widget.tournament['id'];
      final client = Supabase.instance.client;

      _role = await TournamentHelperService.role(tId.toString());
      if (_role == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      await TournamentEngine.reconcileBracketAdvances(tId.toString());

      _tournamentDivisions = [];
      if (widget.tournament['divisions'] != null) {
        for (var div in widget.tournament['divisions']) {
          if (div is Map && div['name'] != null) {
            if (!_tournamentDivisions.contains(div['name'])) {
              _tournamentDivisions.add(div['name']);
            }
          } else if (div is String) {
            if (!_tournamentDivisions.contains(div)) {
              _tournamentDivisions.add(div);
            }
          }
        }
      }

      if (_tournamentDivisions.isEmpty) _tournamentDivisions.add('Visi');
      _tabs = _isHelper
          ? const [_nowTab, _matchesTab, _participantsTab]
          : [..._fixedTabs, ..._tournamentDivisions];
      if (!_tabs.contains(_selectedTab)) _selectedTab = _tabs.first;

      final (pData, mData, tData, rotation) = await (
        client
            .from('tournament_participants')
            .select()
            .eq('tournament_id', tId)
            .limit(QueryLimits.tournamentParticipants)
            .then((rows) => rows),
        client
            .from('matches')
            .select()
            .eq('tournament_id', tId)
            .limit(QueryLimits.tournamentMatches)
            .then((rows) => rows),
        client
            .from('tournaments')
            .select('stages_config, venue_type, status, finished_at')
            .eq('id', tId)
            .maybeSingle()
            .then<Map<String, dynamic>?>((row) => row, onError: (_) => null),
        const RotationService()
            .state(tId.toString())
            .then<List<RotationStage>>((r) => r, onError: (_) => _rotation),
      ).wait;

      Map<String, bool> tempGlobalInjuries = {};
      if (pData.isNotEmpty) {
        List<String> userIds = pData
            .map((p) => p['user_id'].toString())
            .toList();
        try {
          final profData = await client
              .from('profiles')
              .select('id, is_injured')
              .inFilter('id', userIds);
          for (var prof in profData) {
            tempGlobalInjuries[prof['id'].toString()] =
                prof['is_injured'] == true;
          }
        } catch (_) {}
      }

      // Sponsors (event-level)
      final eventId = widget.tournament['event_id']?.toString();
      List<EventSponsor> sponsors = [];
      if (eventId != null && eventId.isNotEmpty) {
        await Future.wait([
          () async {
            try {
              sponsors = await EventSponsorService.listByEvent(eventId);
            } catch (_) {}
          }(),
          () async {
            try {
              _pricingTiers = await PricingTierService.listByEvent(eventId);
            } catch (_) {
              _pricingTiers = [];
            }
          }(),
          () async {
            try {
              final ev = await client
                  .from('events')
                  .select(
                    'organizer, organizer_email, organizer_phone, registration_deadline, status',
                  )
                  .eq('id', eventId)
                  .maybeSingle();
              if (ev == null) return;
              _eventStatus = ev['status']?.toString();
              _organizerCtrl.text = ev['organizer']?.toString() ?? '';
              _organizerEmailCtrl.text =
                  ev['organizer_email']?.toString() ?? '';
              _organizerPhoneCtrl.text =
                  ev['organizer_phone']?.toString() ?? '';
              final rd = ev['registration_deadline'];
              _registrationDeadline =
                  rd != null ? DateTimeUtils.fromIso(rd.toString()) : null;
            } catch (_) {}
          }(),
        ]);
      }

      try {
        if (tData != null) {
          widget.tournament['status'] = tData['status'];
          widget.tournament['finished_at'] = tData['finished_at'];
          if (tData['venue_type'] != null &&
              tData['venue_type'].toString().isNotEmpty) {
            String vt = tData['venue_type'];
            if (!_venueTypes.contains(vt)) {
              _venueTypes.insert(_venueTypes.length - 1, vt);
            }
            _venueType = vt;
          }

          if (tData['stages_config'] != null) {
            List<dynamic> loadedStages = tData['stages_config'] is List
                ? List.from(tData['stages_config'])
                : [tData['stages_config']];
            if (loadedStages.isNotEmpty) {
              _stages = TournamentStageOrder.sortedForDisplay(
                loadedStages.asMap().entries.map((e) {
                  var stageMap = Map<String, dynamic>.from(e.value);
                  if (stageMap['id'] == null) {
                    stageMap['id'] =
                        'stage_${DateTime.now().millisecondsSinceEpoch}_${e.key}';
                  }
                  if (stageMap['advance_to'] == null) {
                    stageMap['advance_to'] = 'none';
                  }
                  if (stageMap['drop_to'] == null) stageMap['drop_to'] = 'none';
                  if (stageMap['division'] == null) {
                    stageMap['division'] = _tournamentDivisions.first;
                  }
                  _normalizeStageCalendarDates(stageMap);
                  return stageMap;
                }).toList(),
              );
            } else {
              _stages = [];
            }
          }
        }
      } catch (_) {}

      if (mounted) {
        setState(() {
          _participants = pData;
          _globalInjuries = tempGlobalInjuries;
          _existingMatches = mData;
          _rotation = rotation;
          _eventSponsors = sponsors;
          _loadedOnce = true;
          _isLoading = false;
        });
      }
    } catch (e) {
      _showError("Klaida: $e");
    }
  }

  Future<void> _generateBots([int count = 8]) async {
    if (!_isSuperAdmin) {
      _showError('Tik super admin gali generuoti botus.');
      return;
    }

    setState(() => _isLoading = true);
    final tournamentId = widget.tournament['id'].toString();
    String? division =
        _tournamentDivisions.isNotEmpty ? _tournamentDivisions.first : null;

    try {
      var result = await Supabase.instance.client.rpc(
        'join_bots_to_tournament',
        params: {
          'p_tournament_id': tournamentId,
          'p_bot_count': count,
          'p_division': division,
        },
      );

      var data = Map<String, dynamic>.from(result as Map);
      var joined = (data['joined'] as num?)?.toInt() ?? 0;

      if (data['success'] == true &&
          data['warning']?.toString() == 'insufficient_bots_in_pool' &&
          joined < count) {
        final needed = count - joined;
        await Supabase.instance.client.rpc(
          'create_test_bots',
          params: {'p_count': needed.clamp(1, 32)},
        );
        result = await Supabase.instance.client.rpc(
          'join_bots_to_tournament',
          params: {
            'p_tournament_id': tournamentId,
            'p_bot_count': needed,
            'p_division': division,
          },
        );
        data = Map<String, dynamic>.from(result as Map);
        joined += (data['joined'] as num?)?.toInt() ?? 0;
      }

      if (data['success'] == true || joined > 0) {
        _showSuccess('Pridėta botų: $joined (prašyta $count)');
        _loadData();
      } else {
        _showError('Klaida: ${data['error'] ?? 'unknown'}');
        setState(() => _isLoading = false);
      }
    } catch (e) {
      _showError('Nepavyko sukurti botų: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _autoPlayAll() async {
    if (!_isSuperAdmin) {
      _showError('Tik super admin.');
      return;
    }

    setState(() => _isLoading = true);
    final tournamentId = widget.tournament['id'].toString();
    var totalPlayed = 0;

    try {
      for (var i = 0; i < 20; i++) {
        final result = await Supabase.instance.client.rpc(
          'auto_play_tournament_matches',
          params: {'p_tournament_id': tournamentId},
        );
        final data = Map<String, dynamic>.from(result as Map);
        if (data['success'] != true) {
          _showError('Auto-play: ${data['error']}');
          setState(() => _isLoading = false);
          return;
        }
        final played = (data['played'] as num?)?.toInt() ?? 0;
        totalPlayed += played;

        await TournamentEngine.reconcileBracketAdvances(tournamentId);

        if (played == 0) break;
      }

      _showSuccess('Auto žaista mačų: $totalPlayed (+ bracket advance)');

      // Po auto-play: ar koks etapas baigtas ir reikia PERDUOTI?
      for (final stage in _stages) {
        final stageId = stage['id']?.toString();
        if (stageId == null) continue;
        final advance = stage['advance_to']?.toString();
        final drop = stage['drop_to']?.toString();
        final hasRoute = (advance != null &&
                advance.isNotEmpty &&
                advance != 'none' &&
                advance != 'later') ||
            (drop != null &&
                drop.isNotEmpty &&
                drop != 'none' &&
                drop != 'later');
        if (!hasRoute) continue;

        final info = await TournamentEngine.checkStageCompletion({
          'tournament_id': tournamentId,
          'stage': stageId,
        });
        if (info['needs_transition'] == true) {
          setState(() => _isLoading = false);
          _passOn(stageId);
          return;
        }
      }

      _loadData();
    } catch (e) {
      _showError('Auto-play klaida: $e');
      setState(() => _isLoading = false);
    }
  }

  /// Užbaigimas arba atšaukimas: santrauka, vietos, techninės pergalės.
  Future<void> _openFinishScreen() async {
    final tournamentId = widget.tournament['id'].toString();
    final status = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => TournamentFinishScreen(
          tournamentId: tournamentId,
          tournamentName: widget.tournament['name']?.toString() ?? 'Turnyras',
        ),
      ),
    );
    if (!mounted) return;
    if (status == 'finished') {
      _showSuccess(_noRp
          ? 'Turnyras užbaigtas, dalyviai gaus pranešimą apie savo vietą.'
          : 'Turnyras užbaigtas, vietos ir RP išdalinti. Dalyviai gaus '
              'pranešimą.');
      if (_isSuperAdmin) unawaited(_checkTopAchievements(tournamentId));
    } else if (status == 'cancelled') {
      _showSuccess('Turnyras atšauktas, dalyviams išsiųstas pranešimas.');
    }
    // Ir nieko nepatvirtinus galėjo būti įskaityta techninė pergalė.
    _loadData();
  }

  Future<void> _checkTopAchievements(String tournamentId) async {
    try {
      final tops = await Supabase.instance.client
          .from('tournament_participants')
          .select('user_id')
          .eq('tournament_id', tournamentId)
          .lte('final_place', 3);
      for (final row in tops) {
        await Supabase.instance.client.rpc(
          'check_user_achievements',
          params: {'p_user_id': row['user_id']},
        );
      }
    } catch (e) {
      debugPrint('achievement check after finish: $e');
    }
  }

  Widget _buildSuperAdminBotsPanel() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.05),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(LucideIcons.shield, color: Colors.orange, size: 16),
              SizedBox(width: 8),
              Text(
                'SUPER ADMIN — BOTAI',
                style: TextStyle(
                  color: Colors.orange,
                  fontFamily: 'Anton',
                  fontSize: 12,
                  letterSpacing: 1.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('Botai:', style: TextStyle(color: Colors.white70)),
              ...[4, 8, 16, 32].map(
                (n) => OutlinedButton(
                  onPressed: _isLoading ? null : () => _generateBots(n),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.orange,
                    side: BorderSide(
                      color: Colors.orange.withValues(alpha: 0.5),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                  ),
                  child: Text('+$n'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isLoading ? null : _autoPlayAll,
                  icon: const Icon(LucideIcons.zap, size: 16),
                  label: const Text('Auto žaisti'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.black,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isLoading ? null : _openFinishScreen,
                  icon: const Icon(LucideIcons.flag, size: 16),
                  label: const Text('Baigti'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Žaidėjų matomas turnyro puslapis.
  void _openPublicPage() {
    var updatedTournament = Map<String, dynamic>.from(widget.tournament);
    updatedTournament['stages_config'] = _stages;
    updatedTournament['venue_type'] = _venueType;

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => TournamentDetailScreen(
          tournament: updatedTournament,
          initialTabIndex: 3,
        ),
      ),
    ).then((_) => _loadData());
  }

  void _openMatches(MatchFilter filter) => setState(() {
        _selectedTab = _matchesTab;
        _matchFilter = filter;
      });

  void _openParticipants(ParticipantFilter filter, {String? division}) =>
      setState(() {
        _selectedTab = _participantsTab;
        _participantFilter = filter;
        _participantDivision = division;
      });

  String get _venueLabel => _venueType == "Kitas (įrašyti savo...)"
      ? (_customVenueCtrl.text.isEmpty ? "Aikštelė" : _customVenueCtrl.text)
      : _venueType;

  /// Ar pavyko išsaugoti.
  Future<bool> _saveSettings({bool quiet = false}) async {
    setState(() => _isLoading = true);
    try {
      final canSave = await _validateStagesBeforeSave();
      if (!canSave) {
        setState(() => _isLoading = false);
        return false;
      }

      String finalVenueType = _venueType;
      if (_venueType == "Kitas (įrašyti savo...)") {
        finalVenueType = _customVenueCtrl.text.trim();
        if (finalVenueType.isEmpty) finalVenueType = "Aikštelė";
      }

      // Perduotus dalyvius (`entrants`) valdo variklis — ekrano kopija gali
      // būti senesnė.
      final saved = await Supabase.instance.client
          .from('tournaments')
          .select('stages_config')
          .eq('id', widget.tournament['id'])
          .single();
      final savedStages = saved['stages_config'];
      final entrants = {
        for (final s in savedStages is List ? savedStages : const [])
          if (s is Map && s['entrants'] != null) s['id']: s['entrants'],
      };

      await Supabase.instance.client
          .from('tournaments')
          .update({
            'stages_config': _stages.map((s) {
              final copy = Map<String, dynamic>.from(s)..remove('entrants');
              if (entrants[s['id']] != null) {
                copy['entrants'] = entrants[s['id']];
              }
              _normalizeStageCalendarDates(copy);
              return copy;
            }).toList(),
            'venue_type': finalVenueType,
          })
          .eq('id', widget.tournament['id']);

      if (!quiet) _showSuccess("Nustatymai sėkmingai išsaugoti!");
      _loadData();
      return true;
    } catch (e) {
      _showError("Klaida išsaugant nustatymus: $e");
      return false;
    }
  }

  /// Dalyviams be diviziono leidžia jį parinkti. Grąžina parinktus divizionus
  /// pagal dalyvio id arba null, jei organizatorius persigalvojo.
  Future<Map<String, String>?> _askMissingDivisions({bool generate = true}) {
    final missing = TournamentEngine.withoutDivision(
      List<Map<String, dynamic>>.from(_participants),
      stages: _stages,
      divisions: _tournamentDivisions,
    );
    if (missing.isEmpty) return Future.value(const {});
    final chosen = <String, String>{};
    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: const Text(
            'Dalyviai be diviziono',
            style: TextStyle(color: QortColors.textPrimary, fontSize: 18),
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                const Text(
                  'Parinkite divizioną. Kam jo neparinksite, tas mačų negaus.',
                  style: TextStyle(color: QortColors.textSecondary),
                ),
                for (final p in missing) ...[
                  const SizedBox(height: 14),
                  Text(
                    p['team_name']?.toString() ?? 'Žaidėjas',
                    style: const TextStyle(color: QortColors.textPrimary),
                  ),
                  const SizedBox(height: 6),
                  _buildDropdown(
                    'Divizionas',
                    chosen[p['id'].toString()] ?? 'Neparinktas',
                    ['Neparinktas', ..._tournamentDivisions],
                    (v) => setDialogState(() {
                      v == null || v == 'Neparinktas'
                          ? chosen.remove(p['id'].toString())
                          : chosen[p['id'].toString()] = v;
                    }),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Atšaukti'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, chosen),
              child: Text(
                !generate
                    ? 'Išsaugoti'
                    : chosen.length == missing.length
                        ? 'Generuoti mačus'
                        : 'Generuoti be neparinktų',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _writeDivisions(Map<String, String> divisions) async {
    for (final MapEntry(key: id, value: division) in divisions.entries) {
      final saved = await Supabase.instance.client
          .from('tournament_participants')
          .update({'division': division})
          .eq('id', id)
          .select('id');
      if (saved.isEmpty) throw Exception('nepavyko įrašyti diviziono');
    }
  }

  /// Parodo būsimus mačus ir įrašo juos tik patvirtinus.
  Future<void> _generateGroups() async {
    final divisions = await _askMissingDivisions();
    if (divisions == null || !mounted) return;
    final id = widget.tournament['id'].toString();
    try {
      await _writeDivisions(divisions);
      if (!await _saveSettings(quiet: true) || !mounted) return;
      final plan = await Navigator.push<MatchPlan>(
        context,
        MaterialPageRoute(
          builder: (_) => MatchPlanScreen(
            participants: List<Map<String, dynamic>>.from(_participants),
            load: () => TournamentEngine.planMatches(id),
            commit: TournamentEngine.commitPlan,
          ),
        ),
      );
      if (plan == null || !mounted) return;
      await TournamentEngine.processInjuries(id);
      _showSuccess(plan.matchCount == 0
          ? 'Dalyvių vietos paskirtos'
          : 'Mačai sudaryti: ${plan.matchCount}');
      _loadData();
    } catch (e) {
      _showError("Klaida sudarant mačus: ${planError(e)}");
    }
  }

  /// Šveicariškos sistemos ratas paprastai susidaro pats, užbaigus visus
  /// mačus; čia organizatorius nebelaukia nesužaistų.
  Future<void> _startNextSwissRound(String stageId, int unfinished) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          'Sudaryti kitą ratą?',
          style: TextStyle(color: QortColors.textPrimary, fontSize: 18),
        ),
        content: Text(
          unfinished == 0
              ? 'Poros bus sudarytos pagal dabartinę lentelę.'
              : 'Dar nesužaista mačų: $unfinished. Juos bus galima sužaisti '
                  'ir vėliau, bet poros bus sudarytos pagal dabartinę lentelę.',
          style: const TextStyle(color: QortColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Atšaukti'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sudaryti'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _isLoading = true);
    try {
      final started = await TournamentEngine.advanceSwissRounds(
        widget.tournament['id'].toString(),
        forceStageId: stageId,
      );
      started
          ? _showSuccess('Kitas ratas sudarytas')
          : _showError('Naujo rato sudaryti nepavyko');
    } catch (e) {
      _showError('Klaida: $e');
    }
    _loadData();
  }

  Future<void> _resetMatches() async {
    setState(() => _isLoading = true);
    try {
      if (_rotation.isNotEmpty) {
        await const RotationService().reset(widget.tournament['id'].toString());
      }
      await Supabase.instance.client
          .from('matches')
          .delete()
          .eq('tournament_id', widget.tournament['id']);
      await Supabase.instance.client
          .from('tournament_participants')
          .update({
            'manual_rank': null,
            'is_injured': false,
            'ladder_position': null,
            'is_checked_in': false,
            'payment_status': 'pending',
          })
          .eq('tournament_id', widget.tournament['id']);
      _showSuccess("Turnyras pilnai išvalytas!");
    } catch (e) {
      _showError("Klaida valant turnyrą: $e");
    }
    _loadData();
  }

  void _openBulkScheduler(
    List<dynamic> divMatches,
    List<dynamic> divParticipants,
    List<dynamic> divStages,
  ) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => BulkScheduleScreen(
          matches: divMatches,
          participants: divParticipants,
          stages: divStages,
          venueType: _venueLabel,
        ),
      ),
    ).then((_) => _loadData());
  }

  void _showBroadcastDialog() {
    TextEditingController msgCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          "Siųsti pranešimą visiems",
          style: TextStyle(color: QortColors.textPrimary),
        ),
        content: TextField(
          controller: msgCtrl,
          maxLines: 3,
          style: const TextStyle(color: QortColors.textPrimary),
          decoration: InputDecoration(
            hintText:
                "Pvz.: Turnyras vėluos 30 min. Prašome rinktis prie 1 korto.",
            hintStyle: const TextStyle(color: QortColors.textSecondary),
            filled: true,
            fillColor: QortColors.background,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Atšaukti", style: TextStyle(color: QortColors.textSecondary)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD946EF),
            ),
            icon: const Icon(LucideIcons.send, color: QortColors.textPrimary, size: 16),
            label: const Text(
              "SIŲSTI",
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            onPressed: () async {
              if (msgCtrl.text.trim().isEmpty) return;
              Navigator.pop(ctx);
              setState(() => _isLoading = true);
              try {
                await Supabase.instance.client.from('tournament_chat').insert({
                  'tournament_id': widget.tournament['id'],
                  'user_id': Supabase.instance.client.auth.currentUser!.id,
                  'message': "📢 [ORGANIZATORIUS]: ${msgCtrl.text.trim()}",
                });
                _showSuccess("Pranešimas išsiųstas visiems žaidėjams!");
              } catch (e) {
                _showError("Nepavyko išsiųsti: $e");
              }
              setState(() => _isLoading = false);
            },
          ),
        ],
      ),
    );
  }

  void _handleParticipantAction(String action, dynamic participant) async {
    String pId = participant['id'].toString();
    String uId = participant['user_id'].toString();
    bool isCheckedIn = participant['is_checked_in'] == true;
    bool isPaidCash = isPaidToOrganizer(participant);

    if (action == 'replace') {
      _showReplacementDialog(pId, uId);
      return;
    }

    if (action == 'delete') {
      if (_existingMatches.isNotEmpty) {
        _showError(
          "Negalima ištrinti dalyvio, nes turnyro mačai jau sugeneruoti. Naudokite žaidėjo keitimą arba suteikite W/O (Traumą).",
        );
        return;
      }
      setState(() => _isLoading = true);
      try {
        await Supabase.instance.client
            .from('tournament_participants')
            .delete()
            .eq('id', pId);
        _showSuccess("Dalyvis sėkmingai pašalintas iš turnyro.");
        _loadData();
      } catch (e) {
        _showError("Klaida ištrinant: $e");
        setState(() => _isLoading = false);
      }
      return;
    }

    setState(() => _isLoading = true);
    try {
      if (action == 'wo') {
        await Supabase.instance.client
            .from('tournament_participants')
            .update({'is_injured': true})
            .eq('id', pId);
        final count = await TournamentEngine.processInjuries(
          widget.tournament['id'].toString(),
        );
        _showSuccess(
          count == 0
              ? "Trauma pažymėta. Neužbaigtų mačų su žinomu varžovu nėra."
              : "Trauma pažymėta. Varžovams įskaityta W/O pergalių: $count.",
        );
      } else if (action == 'undo_wo') {
        final kept = await TournamentEngine.revertLocalInjury(
          widget.tournament['id'].toString(),
          pId,
          uId,
        );
        _showSuccess(
          kept == 0
              ? "Trauma atšaukta, W/O panaikintas."
              : "Trauma atšaukta. Palikta W/O: $kept, nes varžovas jau žaidė toliau.",
        );
      } else if (action == 'toggle_checkin') {
        await Supabase.instance.client
            .from('tournament_participants')
            .update({'is_checked_in': !isCheckedIn})
            .eq('id', pId);
        _showSuccess(
          isCheckedIn
              ? "Žaidėjo atvykimas atšauktas."
              : "Žaidėjas atžymėtas kaip atvykęs!",
        );
      } else if (action == 'toggle_payment') {
        if (isPaidCash) {
          await Supabase.instance.client
              .from('tournament_participants')
              .update({
                'payment_status': 'pending',
                'paid_at': null,
                'paid_by': null,
              })
              .eq('id', pId);
          _showSuccess("Mokėjimas atšauktas.");
        } else {
          final result = await TournamentRegistrationService.markPaymentAsPaid(
            participantId: pId,
            paymentMethod: 'cash',
          );
          if (!result.success) {
            _showError(result.errorMessage ?? 'Nepavyko pažymėti mokėjimo');
            setState(() => _isLoading = false);
            return;
          }
          _showSuccess("Pažymėta, kad sumokėjo grynais!");
        }
      }
      _loadData();
    } catch (e) {
      _showError("Klaida: $e");
      setState(() => _isLoading = false);
    }
  }

  void _showReplacementDialog(
    String injuredParticipantId,
    String injuredUserId,
  ) {
    List<dynamic> possibleReplacements = _participants
        .where((p) => p['id'].toString() != injuredParticipantId)
        .toList();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: QortColors.background,
        title: const Text(
          "Pasirinkite pavaduojantį žaidėją",
          style: TextStyle(color: QortColors.textPrimary, fontSize: 16),
        ),
        content: SizedBox(
          width: double.maxFinite,
          height: 300,
          child: ListView.builder(
            itemCount: possibleReplacements.length,
            itemBuilder: (context, index) {
              var replacement = possibleReplacements[index];
              return ListTile(
                title: Text(
                  replacement['team_name'] ?? 'Nežinomas',
                  style: const TextStyle(color: QortColors.textPrimary),
                ),
                trailing: const Icon(
                  LucideIcons.arrowRightLeft,
                  color: Colors.blue,
                ),
                onTap: () {
                  Navigator.pop(context);
                  _executePlayerSwap(
                    injuredUserId,
                    replacement['user_id'].toString(),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _executePlayerSwap(String oldUserId, String newUserId) async {
    setState(() => _isLoading = true);
    try {
      final client = Supabase.instance.client;
      final res1 = await client
          .from('matches')
          .update({'player1_id': newUserId})
          .eq('tournament_id', widget.tournament['id'])
          .inFilter('status', ['pending', 'active'])
          .eq('player1_id', oldUserId)
          .select();
      final res2 = await client
          .from('matches')
          .update({'player2_id': newUserId})
          .eq('tournament_id', widget.tournament['id'])
          .inFilter('status', ['pending', 'active'])
          .eq('player2_id', oldUserId)
          .select();

      if (res1.isEmpty && res2.isEmpty) {
        _showError("DĖMESIO: Šis žaidėjas neturi jokių aktyvių mačų!");
      } else {
        _showSuccess(
          "Žaidėjas sėkmingai pakeistas visuose nesužaistuose mačuose!",
        );
      }
      _loadData();
    } catch (e) {
      _showError("Klaida keičiant žaidėją: $e");
    }
  }

  Future<void> _resolveDisputeDialog(Map<String, dynamic> match) async {
    final choice = await showDisputeResolutionDialog(
      context,
      match: match,
      nameOf: _participantDisplayName,
    );
    if (!mounted) return;
    switch (choice) {
      case DisputeChoice.keep:
        final details = match['match_details'];
        await _saveMatchResult(
          match,
          (
            p1: int.parse(match['score_p1'].toString()),
            p2: int.parse(match['score_p2'].toString()),
            sets: (details is Map ? details['score_str']?.toString() : null) ??
                '',
          ),
          note: 'Admin dispute resolution',
        );
      case DisputeChoice.change:
        await _enterMatchResult(match, note: 'Admin dispute resolution');
      case null:
        break;
    }
  }

  Future<void> _enterMatchResult(
    Map<String, dynamic> match, {
    String note = 'Admin override',
  }) async {
    final score = await showMatchScoreDialog(
      context,
      p1Name: _participantDisplayName(match['player1_id']),
      p2Name: _participantDisplayName(match['player2_id']),
      scoring: MatchScoring.of(
        StageMode.stageOf(match, _stages),
        sport: widget.tournament['sport']?.toString(),
      ),
      allowTie: tieAllowed(match, _stages),
      finalSay: true,
    );
    if (score == null || !mounted) return;
    await _saveMatchResult(match, score, note: note);
  }

  Future<void> _saveMatchResult(
    Map<String, dynamic> match,
    MatchScore score, {
    required String note,
  }) async {
    setState(() => _isLoading = true);
    try {
      final result = await TournamentEngine.finalizeMatchAndAdvance(
        matchId: match['id'].toString(),
        scoreP1: score.p1,
        scoreP2: score.p2,
        completionNote: note,
        scoreStr:
            score.sets.isEmpty ? '${score.p1}:${score.p2}' : score.sets,
        adminOverride: true,
      );
      if (!mounted) return;
      if (result['success'] != true) {
        _showError(result['message']?.toString() ?? 'Nepavyko išsaugoti');
        setState(() => _isLoading = false);
        return;
      }
      if (result['next_stage_outdated'] == true) {
        _showError(
          'Rezultatas pataisytas, bet kitas etapas jau sudarytas pagal senąjį. '
          '${_isHelper ? 'Praneškite apie tai organizatoriui.' : 'Jei pasikeitė patekę dalyviai, perduokite juos iš naujo.'}',
        );
      } else {
        _showSuccess(
          result['stage_transition_ready'] == true
              ? _isHelper
                  ? 'Rezultatas išsaugotas. Etapas baigtas: toliau dalyvius '
                      'perduos organizatorius.'
                  : 'Rezultatas išsaugotas. Etapas baigtas: perduokite dalyvius '
                      'toliau lange „Dabar“.'
              : 'Rezultatas išsaugotas',
        );
      }
      _loadData();
    } catch (e) {
      if (!mounted) return;
      _showError("Klaida: $e");
      setState(() => _isLoading = false);
    }
  }

  Future<void> _scheduleMatch(Map<String, dynamic> match) async {
    final changes = await showMatchScheduleDialog(
      context,
      match: match,
      nameOf: _participantDisplayName,
      venueType: _venueLabel,
    );
    if (changes == null || !mounted) return;
    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client
          .from('matches')
          .update(changes)
          .eq('id', match['id']);
      _showSuccess('Laikas išsaugotas');
      _loadData();
    } catch (e) {
      if (!mounted) return;
      _showError('Klaida: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _sendReminders({
    List<Map<String, dynamic>> matches = const [],
    List<Map<String, dynamic>> unpaid = const [],
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.qortPalette.surface,
        title: Text(
          'Siųsti priminimą?',
          style: TextStyle(color: ctx.qortPalette.textPrimary, fontSize: 18),
        ),
        content: Text(
          unpaid.isEmpty
              ? '${matches.length == 1 ? _matchLabel(matches.first) : 'Mačų: ${matches.length}.'}\n\n'
                  'Žaidėjai gaus asmeninį pranešimą programėlėje. Jei laukiama '
                  'patvirtinimo, jį gaus tik tas, kuris turi patvirtinti.'
              : '${unpaid.length == 1 ? _participantDisplayName(unpaid.first['user_id']) : 'Dalyvių: ${unpaid.length}.'}\n\n'
                  'Pranešimas programėlėje primins, kad starto mokestis dar '
                  'nesumokėtas.',
          style: TextStyle(color: ctx.qortPalette.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Atšaukti'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Siųsti'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final (:notified, :skipped) = await TournamentReminderService.send(
        tournamentId: widget.tournament['id'].toString(),
        matchIds: [for (final m in matches) m['id'].toString()],
        participantIds: [for (final p in unpaid) p['id'].toString()],
      );
      if (!mounted) return;
      final skippedText =
          skipped == 0 ? '' : ' Neseniai priminta, todėl praleista: $skipped.';
      if (notified == 0) {
        _showInfo(
          skipped == 0 ? 'Nėra kam priminti.' : skippedText.trim(),
        );
      } else {
        _showSuccess('Priminimų išsiųsta: $notified.$skippedText');
      }
    } catch (e) {
      if (mounted) _showError('Nepavyko išsiųsti: $e');
    }
  }

  Future<void> _passOn(String stageId) async {
    // Perdavimas remiasi įrašytais, o ne ekrane pakeistais nustatymais.
    if (!await _saveSettings(quiet: true) || !mounted) return;
    final stage = _stages.where((s) => s['id'] == stageId).firstOrNull;
    if (stage == null) return;
    final id = widget.tournament['id'].toString();
    final plan = await StageHandoverScreen.open(
      context,
      tournamentId: id,
      stage: stage,
      stages: _stages,
    );
    if (plan == null || !mounted) return;
    try {
      await TournamentEngine.processInjuries(id);
      _showSuccess(
        plan.waiting.isEmpty
            ? 'Dalyviai perduoti, mačų sudaryta: ${plan.matchCount}'
            : 'Dalyviai perduoti. Poros bus sudarytos, kai dalyvius perduos '
                'ir: ${plan.waiting.join(', ')}.',
      );
    } catch (e) {
      _showError('Klaida: ${planError(e)}');
    }
    _loadData();
  }

  void _showError(String msg) {
    if (mounted) {
      // Klaida nelaukia, kol dings ankstesnis pranešimas.
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: Colors.red,
          duration: const Duration(seconds: 5),
        ),
      );
    }
    setState(() => _isLoading = false);
  }

  void _showSuccess(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.green),
      );
    }
  }

  void _showInfo(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: QortDesignSystem.info,
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  /// Etapo datos — tik kalendorinė diena (YYYY-MM-DD), be UTC shift.
  void _normalizeStageCalendarDates(Map<String, dynamic> stage) {
    for (final key in ['start_date', 'end_date']) {
      final parsed = DateTimeUtils.parseDateOnly(stage[key]);
      stage[key] = parsed != null ? DateTimeUtils.toDateOnly(parsed) : null;
    }
  }

  Future<void> _selectStageDate(int stageIndex, String field) async {
    final current = DateTimeUtils.parseDateOnly(_stages[stageIndex][field]);
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() {
        // Tik YYYY-MM-DD — be toUtc() (kitaip LT 14d → UTC 13d)
        _stages[stageIndex][field] = DateTimeUtils.toDateOnly(picked);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;

    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(
        backgroundColor: p.surface,
        title: Text(
          "VALDYMO PULTAS",
          style: GoogleFonts.bebasNeue(
            color: p.textPrimary,
            fontSize: 24,
            letterSpacing: 1,
          ),
        ),
        iconTheme: IconThemeData(color: p.textPrimary),
        actions: [
          IconButton(
            icon: Icon(LucideIcons.palette, color: p.textSecondary),
            tooltip: 'Dizaino variantai',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const DesignVariantsScreen(),
              ),
            ),
          ),
        ],
      ),
      // Dažniausiai naudojami langai atnaujinant lieka vietoje: išlieka
      // paieška, filtrai ir slinktis.
      body: _isLoading &&
              !(_loadedOnce &&
                  const {_nowTab, _matchesTab, _participantsTab}
                      .contains(_selectedTab))
          ? const Center(
              child: CircularProgressIndicator(color: Color(0xFFD946EF)),
            )
          : _role == null
          ? _buildNoAccess()
          : Column(
              children: [
                if (_isLoading) const LinearProgressIndicator(minHeight: 2),
                Container(
                  height: 60,
                  decoration: BoxDecoration(
                    color: p.surface,
                    border: Border(bottom: BorderSide(color: p.border)),
                  ),
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: _tabs.length,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 10,
                    ),
                    itemBuilder: (ctx, i) {
                      bool isSel = _selectedTab == _tabs[i];
                      return Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: ChoiceChip(
                          label: Text(
                            _tabs[i].toUpperCase(),
                            style: TextStyle(
                              color: isSel
                                  ? Colors.white
                                  : p.chipUnselectedText,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          selected: isSel,
                          selectedColor: p.chipSelected,
                          backgroundColor: p.chipUnselectedBg,
                          side: BorderSide(
                            color: isSel ? p.chipSelected : p.border,
                          ),
                          showCheckmark: false,
                          onSelected: (v) =>
                              setState(() => _selectedTab = _tabs[i]),
                        ),
                      );
                    },
                  ),
                ),

                Expanded(
                  child: AbsorbPointer(
                    absorbing: _isLoading,
                    child: switch (_selectedTab) {
                      _matchesTab => _buildMatches(),
                      _participantsTab => _buildParticipants(),
                      _ => SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            20,
                            20,
                            20,
                            24 + MediaQuery.of(context).padding.bottom + 48,
                          ),
                          child: switch (_selectedTab) {
                            _nowTab => _buildOverview(),
                            "BENDRA INFO" => _buildBendraInfo(),
                            _ => _buildDivisionView(_selectedTab),
                          },
                        ),
                    },
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildNoAccess() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Pulto atidaryti nepavyko arba šio turnyro jūs nevedate.',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.qortPalette.textSecondary),
              ),
              TextButton(
                onPressed: _loadData,
                child: const Text('Bandyti dar kartą'),
              ),
            ],
          ),
        ),
      );

  String _participantDisplayName(dynamic userId) {
    if (userId == null) return '—';
    final id = userId.toString();
    for (final p in _participants) {
      if (p['user_id']?.toString() == id) {
        return p['team_name']?.toString() ?? 'Be vardo';
      }
    }
    return 'Žaidėjas';
  }

  Set<String> _routingTargetStageIds() {
    final ids = <String>{};
    for (final s in _stages) {
      final adv = s['advance_to']?.toString();
      final drop = s['drop_to']?.toString();
      if (adv != null && adv.isNotEmpty && adv != 'none') ids.add(adv);
      if (drop != null && drop.isNotEmpty && drop != 'none') ids.add(drop);
    }
    return ids;
  }

  Map<String, dynamic>? _firstRoundRobinStage() {
    final targets = _routingTargetStageIds();
    for (final s in _stages) {
      final stageId = s['id']?.toString() ?? '';
      if (targets.contains(stageId)) continue;
      if (TournamentEngine.isRoundRobinFormat(s['format']?.toString())) {
        return Map<String, dynamic>.from(s);
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _orphanParticipants() {
    final inMatches = <String>{};
    for (final m in _existingMatches) {
      final p1 = m['player1_id']?.toString();
      final p2 = m['player2_id']?.toString();
      if (p1 != null && p1.isNotEmpty) inMatches.add(p1);
      if (p2 != null && p2.isNotEmpty) inMatches.add(p2);
    }

    final rrStage = _firstRoundRobinStage();
    final division = rrStage?['division']?.toString() ?? 'Visi';

    return _participants
        .where((p) {
          final uid = p['user_id']?.toString();
          if (uid == null || uid.isEmpty || inMatches.contains(uid)) {
            return false;
          }
          if (division != 'Visi') {
            final pDiv = p['division']?.toString();
            if (pDiv != null && pDiv.isNotEmpty && pDiv != division) {
              return false;
            }
          }
          return true;
        })
        .map((p) => Map<String, dynamic>.from(p as Map<String, dynamic>))
        .toList();
  }

  List<String> _distinctGroupNamesForStage(String stageId) {
    final names = <String>{};
    for (final m in _existingMatches) {
      if (m['stage']?.toString() != stageId) continue;
      final g = m['group_name']?.toString().trim();
      if (g != null && g.isNotEmpty) names.add(g);
    }
    final list = names.toList()..sort();
    return list;
  }

  Future<void> _addOrphanToGroup(
    Map<String, dynamic> participant,
    String groupName,
  ) async {
    final stage = _firstRoundRobinStage();
    if (stage == null) return;

    setState(() => _isLoading = true);
    try {
      final count = await TournamentEngine.addParticipantToGroup(
        tournamentId: widget.tournament['id'].toString(),
        stageId: stage['id'].toString(),
        userId: participant['user_id'].toString(),
        groupName: groupName,
      );
      if (mounted) {
        _showSuccess(
          count > 0 ? 'Mačai sugeneruoti ($count)' : 'Naujų mačų nereikėjo',
        );
      }
      await _loadData();
    } catch (e) {
      _showError('Nepavyko pridėti į grupę: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _buildOrphanParticipantsCard() {
    final rrStage = _firstRoundRobinStage();
    if (rrStage == null || _existingMatches.isEmpty) {
      return const SizedBox.shrink();
    }

    final orphans = _orphanParticipants();
    if (orphans.isEmpty) return const SizedBox.shrink();

    final stageId = rrStage['id'].toString();
    final groups = _distinctGroupNamesForStage(stageId);
    if (groups.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.alertTriangle,
                size: 18,
                color: Colors.amber.shade700,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Dalyviai be sugeneruotų mačų: ${orphans.length}',
                  style: GoogleFonts.inter(
                    color: Colors.amber.shade900,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Etapas: ${rrStage['name'] ?? 'Grupės'} — pridėkite į esamą grupę (round-robin).',
            style: TextStyle(
              color: Colors.amber.shade900.withValues(alpha: 0.85),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 12),
          ...orphans.map((p) {
            final uid = p['user_id'].toString();
            final name = p['team_name']?.toString() ?? 'Dalyvis';
            final selected =
                _orphanGroupByUserId[uid] ?? groups.first;

            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: Text(
                      name,
                      style: const TextStyle(
                        color: QortColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: DropdownButtonFormField<String>(
                      initialValue: groups.contains(selected) ? selected : groups.first,
                      dropdownColor: const Color(0xFF1E293B),
                      style: const TextStyle(
                        color: QortColors.textPrimary,
                        fontSize: 13,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        filled: true,
                        fillColor: const Color(0xFF202025),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      items: [
                        ...groups.map(
                          (g) => DropdownMenuItem(value: g, child: Text(g)),
                        ),
                        // TODO: „Sukurti naują grupę“ — atskiras flow.
                      ],
                      onChanged: _isLoading
                          ? null
                          : (v) {
                              if (v == null) return;
                              setState(() => _orphanGroupByUserId[uid] = v);
                            },
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _isLoading
                        ? null
                        : () => _addOrphanToGroup(
                              p,
                              _orphanGroupByUserId[uid] ?? groups.first,
                            ),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.amber.shade800,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    child: const Text(
                      'PRIDĖTI',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  DateTime? _parseTournamentDate(dynamic raw) {
    if (raw == null) return null;
    try {
      return DateTime.parse(raw.toString());
    } catch (_) {
      return null;
    }
  }

  TournamentComposerWidget _buildComposerWidget() {
    final t = widget.tournament;
    final usePending =
        _pendingCoverFile != null || _pendingCoverBytes != null || _pendingCoverTransforms;
    return TournamentComposerWidget(
      // if only transforms changed, keep showing current url
      imageUrl: (usePending && _pendingCoverFile == null && _pendingCoverBytes == null)
          ? t['image_url']?.toString()
          : (usePending ? null : t['image_url']?.toString()),
      imageFile: _pendingCoverFile,
      imageBytes: _pendingCoverBytes,
      eventName: t['name']?.toString() ?? 'TURNYRAS',
      sport: t['sport']?.toString() ?? '',
      location: t['location']?.toString(),
      startDate: _parseTournamentDate(t['start_date']),
      endDate: _parseTournamentDate(t['end_date']),
      pricingTiers: _pricingTiers.isNotEmpty
          ? _pricingTiers
          : null,
      price: _pricingTiers.isEmpty
          ? (t['entry_fee'] as num?)?.toDouble()
          : null,
      levels: const [],
      description: null,
      organizerName: null,
      flipHorizontal: usePending
          ? _flipHorizontal
          : (t['image_flip_horizontal'] == true),
      colorFilterPreset: usePending ? _coverFilterPreset : t['cover_filter_preset']?.toString(),
    );
  }

  Future<void> _saveCoverTransforms() async {
    final tId = widget.tournament['id']?.toString();
    if (tId == null || tId.isEmpty) return;
    await Supabase.instance.client.from('tournaments').update({
      'image_flip_horizontal': _flipHorizontal,
      'cover_filter_preset': _coverFilterPreset,
    }).eq('id', tId);
    if (!mounted) return;
    setState(() {
      widget.tournament['image_flip_horizontal'] = _flipHorizontal;
      widget.tournament['cover_filter_preset'] = _coverFilterPreset;
      _pendingCoverTransforms = false;
    });
  }

  Future<void> _pickTournamentCoverImage() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (picked == null) return;

    try {
      final bytes = await picked.readAsBytes();
      final ext = picked.name.split('.').last.toLowerCase();
      final safeExt = ['jpg', 'jpeg', 'png', 'webp'].contains(ext) ? ext : 'jpg';
      final tId = widget.tournament['id'].toString();
      final path =
          '$tId/organizer_${DateTime.now().millisecondsSinceEpoch}.$safeExt';

      await Supabase.instance.client.storage
          .from('tournament-images')
          .uploadBinary(path, bytes);

      final url = Supabase.instance.client.storage
          .from('tournament-images')
          .getPublicUrl(path);

      // new image resets transformations
      _flipHorizontal = false;
      _coverFilterPreset = 'original';

      await Supabase.instance.client.from('tournaments').update({
        'image_url': url,
        'cover_source': 'organizer_upload',
        'cover_template_id': null,
        'cover_filter_preset': _coverFilterPreset,
        'image_flip_horizontal': _flipHorizontal,
        'image_photographer': null,
        'image_source': null,
        'image_source_url': null,
      }).eq('id', tId);

      if (!mounted) return;
      setState(() {
        widget.tournament['image_url'] = url;
        widget.tournament['cover_source'] = 'organizer_upload';
        widget.tournament['cover_template_id'] = null;
        widget.tournament['cover_filter_preset'] = _coverFilterPreset;
        widget.tournament['image_flip_horizontal'] = _flipHorizontal;
        _pendingCoverFile = null;
        _pendingCoverBytes = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Turnyro vaizdas atnaujintas')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Klaida: $e'), backgroundColor: Colors.red),
      );
    }
  }

  void _openShareSheet() {
    showTournamentComposerShareSheet(
      context: context,
      tournamentId: widget.tournament['id'].toString(),
      composer: _buildComposerWidget(),
    );
  }

  Future<void> _addSponsorForEvent() async {
    final eventId = widget.tournament['event_id']?.toString();
    if (eventId == null || eventId.isEmpty) return;

    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 90,
    );
    if (picked == null) return;

    setState(() => _loadingSponsors = true);

    try {
      final bytes = await picked.readAsBytes();
      final ext = picked.name.split('.').last.toLowerCase();
      final safeExt = ['jpg', 'jpeg', 'png', 'webp'].contains(ext) ? ext : 'png';
      final path =
          'event_sponsors/$eventId/${DateTime.now().millisecondsSinceEpoch}.$safeExt';

      await Supabase.instance.client.storage
          .from('tournament-images')
          .uploadBinary(path, bytes);
      final url = Supabase.instance.client.storage
          .from('tournament-images')
          .getPublicUrl(path);

      await EventSponsorService.add(
        eventId: eventId,
        logoUrl: url,
        displayOrder: _eventSponsors.length,
      );
      await _loadData();
    } catch (e) {
      if (!mounted) return;
      _showError('Klaida: $e');
      setState(() => _loadingSponsors = false);
    }
  }

  Future<void> _removeSponsor(String id) async {
    await EventSponsorService.remove(id);
    await _loadData();
  }

  Future<void> _setMainSponsor(String id) async {
    await EventSponsorService.setMain(id);
    await _loadData();
  }

  Future<void> _editSponsor(EventSponsor sponsor) async {
    final nameCtrl = TextEditingController(text: sponsor.name ?? '');
    final labelCtrl = TextEditingController(text: sponsor.sponsorLabel ?? '');
    final websiteCtrl = TextEditingController(text: sponsor.websiteUrl ?? '');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Redaguoti rėmėją'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Pavadinimas'),
                ),
                const SizedBox(height: 10),
                Autocomplete<String>(
                  optionsBuilder: (value) {
                    final q = value.text.trim().toLowerCase();
                    if (q.isEmpty) return const Iterable<String>.empty();
                    return _sponsorLabelSuggestions.where(
                      (o) => o.toLowerCase().contains(q),
                    );
                  },
                  onSelected: (v) => labelCtrl.text = v,
                  fieldViewBuilder: (context, ctrl, focus, onSubmit) {
                    if (ctrl.text != labelCtrl.text) {
                      ctrl.text = labelCtrl.text;
                      ctrl.selection = TextSelection.fromPosition(
                        TextPosition(offset: ctrl.text.length),
                      );
                    }
                    return TextField(
                      controller: ctrl,
                      focusNode: focus,
                      onChanged: (v) => labelCtrl.text = v,
                      decoration: const InputDecoration(
                        labelText: 'Tipas (pvz. Generalinis rėmėjas)',
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: websiteCtrl,
                  decoration: const InputDecoration(labelText: 'Website'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Atšaukti'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Išsaugoti'),
            ),
          ],
        );
      },
    );

    if (ok != true) return;
    await EventSponsorService.update(
      sponsor.id,
      name: nameCtrl.text.trim().isEmpty ? null : nameCtrl.text.trim(),
      sponsorLabel: labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
      websiteUrl:
          websiteCtrl.text.trim().isEmpty ? null : websiteCtrl.text.trim(),
    );
    await _loadData();
  }

  String? get _eventId => widget.tournament['event_id']?.toString();

  bool _isLastTier(PricingTier tier) {
    if (_pricingTiers.isEmpty) return true;
    final maxOrder = _pricingTiers
        .map((t) => t.displayOrder)
        .reduce((a, b) => a > b ? a : b);
    return tier.displayOrder == maxOrder;
  }

  Future<void> _createDefaultTierFromEntryFee() async {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty) return;
    final fee = (widget.tournament['entry_fee'] as num?)?.toDouble() ?? 0;
    try {
      await PricingTierService.add(
        eventId: eventId,
        name: 'Įprasta',
        price: fee,
        displayOrder: 0,
      );
      await _reloadPricingTiers();
    } catch (e) {
      _showError('Nepavyko sukurti pakopos: $e');
    }
  }

  Future<void> _reloadPricingTiers() async {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty) return;
    try {
      final tiers = await PricingTierService.listByEvent(eventId);
      final ev = await Supabase.instance.client
          .from('events')
          .select('registration_deadline')
          .eq('id', eventId)
          .maybeSingle();
      if (mounted) {
        setState(() {
          _pricingTiers = tiers;
          if (ev != null && ev['registration_deadline'] != null) {
            _registrationDeadline =
                DateTimeUtils.fromIso(ev['registration_deadline'].toString());
          }
        });
      }
      await _syncEntryFeeFromTiers();
    } catch (e) {
      _showError('Klaida kraunant kainas: $e');
    }
  }

  Future<void> _syncEntryFeeFromTiers() async {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty || _pricingTiers.isEmpty) return;
    final sorted = [..._pricingTiers]
      ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
    final effectivePrice =
        PricingTierService.getEffectiveTier(sorted)?.price ?? sorted.first.price;
    await Supabase.instance.client
        .from('tournaments')
        .update({'entry_fee': effectivePrice})
        .eq('event_id', eventId);
    if (mounted) {
      setState(() {
        widget.tournament['entry_fee'] = effectivePrice;
      });
    }
  }

  Future<void> _extendTierByDays(PricingTier tier, int days) async {
    final base = tier.validUntil != null &&
            tier.validUntil!.isAfter(DateTime.now())
        ? tier.validUntil!
        : DateTime.now();
    final newUntil = DateTime(
      base.year,
      base.month,
      base.day,
      23,
      59,
      59,
    ).add(Duration(days: days));
    try {
      await PricingTierService.update(id: tier.id, validUntil: newUntil);
      await _reloadPricingTiers();
    } catch (e) {
      _showError('Nepavyko pratęsti: $e');
    }
  }

  Future<void> _extendRegistrationByWeek() async {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty) return;
    final base = _registrationDeadline != null &&
            _registrationDeadline!.isAfter(DateTime.now())
        ? _registrationDeadline!
        : DateTime.now();
    final newDeadline = base.add(const Duration(days: 7));
    try {
      await PricingTierService.updateEventRegistrationDeadline(
        eventId: eventId,
        deadline: newDeadline,
      );
      setState(() => _registrationDeadline = newDeadline);
    } catch (e) {
      _showError('Nepavyko pratęsti termino: $e');
    }
  }

  Future<void> _editRegistrationDeadline() async {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: _registrationDeadline ?? DateTime.now().add(const Duration(days: 14)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (picked == null) return;
    final dt = DateTime(picked.year, picked.month, picked.day, 23, 59, 59);
    try {
      await PricingTierService.updateEventRegistrationDeadline(
        eventId: eventId,
        deadline: dt,
      );
      setState(() => _registrationDeadline = dt);
    } catch (e) {
      _showError('Nepavyko išsaugoti: $e');
    }
  }

  DateTime _tierValidUntilEndOfDay(DateTime d) {
    return DateTime(d.year, d.month, d.day, 23, 59, 59);
  }

  String _formatTierDialogDate(DateTime d) {
    return '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
  }

  Future<DateTime?> _pickTierValidUntilDate(
    BuildContext ctx, {
    DateTime? initial,
  }) async {
    final picked = await showDatePicker(
      context: ctx,
      initialDate: initial ?? DateTime.now().add(const Duration(days: 14)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      builder: (context, child) {
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFEAB308),
              surface: Color(0xFF1A1A1A),
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked == null) return null;
    return _tierValidUntilEndOfDay(picked);
  }

  Future<_TierDialogDraft?> _showTierFormDialog({
    required String title,
    required String confirmLabel,
    _TierDialogDraft? initial,
    bool isLastTier = false,
  }) async {
    final draft = initial ?? _TierDialogDraft(name: 'Early Bird', price: 15);

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> pickDate() async {
            final picked = await _pickTierValidUntilDate(
              ctx,
              initial: draft.validUntil,
            );
            if (picked != null) {
              setDialogState(() => draft.validUntil = picked);
            }
          }

          return AlertDialog(
            backgroundColor: const Color(0xFF1A1A1A),
            title: Text(title, style: const TextStyle(color: Colors.white)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: draft.nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Pavadinimas (pvz. Early Bird)',
                      labelStyle: TextStyle(color: Colors.white70),
                    ),
                    style: const TextStyle(color: Colors.white),
                    onChanged: (val) => draft.name = val,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: draft.priceCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Kaina (€)',
                      labelStyle: TextStyle(color: Colors.white70),
                    ),
                    style: const TextStyle(color: Colors.white),
                    keyboardType: TextInputType.number,
                    onChanged: (val) =>
                        draft.price = double.tryParse(val) ?? 0,
                  ),
                  const SizedBox(height: 16),
                  InkWell(
                    onTap: pickDate,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.white24),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.calendar_today,
                            color: Color(0xFFEAB308),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              draft.validUntil != null
                                  ? 'Galioja iki: ${_formatTierDialogDate(draft.validUntil!)}'
                                  : 'Galioja iki (palik tuščią — paskutinė pakopa)',
                              style: TextStyle(
                                color: draft.validUntil != null
                                    ? Colors.white
                                    : Colors.white54,
                              ),
                            ),
                          ),
                          if (draft.validUntil != null)
                            IconButton(
                              icon: const Icon(
                                Icons.clear,
                                color: Colors.white54,
                                size: 18,
                              ),
                              onPressed: () =>
                                  setDialogState(() => draft.validUntil = null),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isLastTier
                        ? 'Paskutinė pakopa — palik datą tuščią, kad galėtų visada.'
                        : 'Palik tuščią tik paskutinei pakopai (Įprasta) — ji galios kai visos kitos pasibaigs.',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Atšaukti'),
              ),
              ElevatedButton(
                onPressed: () {
                  draft.name = draft.nameCtrl.text.trim();
                  draft.price = double.tryParse(draft.priceCtrl.text) ?? 0;
                  if (draft.name.isEmpty || draft.price <= 0) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(
                        content: Text('Užpildyk pavadinimą ir kainą'),
                      ),
                    );
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFEAB308),
                ),
                child: Text(
                  confirmLabel,
                  style: const TextStyle(color: Colors.black),
                ),
              ),
            ],
          );
        },
      ),
    );

    if (saved != true) {
      draft.dispose();
      return null;
    }
    draft.name = draft.nameCtrl.text.trim();
    draft.price = double.tryParse(draft.priceCtrl.text) ?? draft.price;
    return draft;
  }

  Future<void> _editTier(PricingTier tier) async {
    final isLast = _isLastTier(tier);
    final draft = await _showTierFormDialog(
      title: 'Redaguoti pakopą',
      confirmLabel: 'Išsaugoti',
      isLastTier: isLast,
      initial: _TierDialogDraft(
        name: tier.name,
        price: tier.price,
        validUntil: tier.validUntil,
      ),
    );
    if (draft == null) return;

    try {
      if (draft.validUntil != null) {
        await PricingTierService.update(
          id: tier.id,
          name: draft.name,
          price: draft.price,
          validUntil: draft.validUntil,
        );
      } else {
        await PricingTierService.update(
          id: tier.id,
          name: draft.name,
          price: draft.price,
          clearValidUntil: true,
        );
      }
      draft.dispose();
      await _reloadPricingTiers();
    } catch (e) {
      draft.dispose();
      _showError('Nepavyko išsaugoti: $e');
    }
  }

  Future<void> _addTier() async {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty) {
      _showError('Renginys nerastas (event_id)');
      return;
    }

    final draft = await _showTierFormDialog(
      title: 'Nauja kainos pakopa',
      confirmLabel: 'Pridėti',
      isLastTier: false,
    );
    if (draft == null) return;

    try {
      await PricingTierService.add(
        eventId: eventId,
        name: draft.name.isEmpty ? 'Pakopa' : draft.name,
        price: draft.price,
        displayOrder: _pricingTiers.length,
        validUntil: draft.validUntil,
      );
      draft.dispose();
      await _reloadPricingTiers();
    } catch (e) {
      draft.dispose();
      _showError('Nepavyko pridėti: $e');
    }
  }

  Future<void> _deleteTier(PricingTier tier) async {
    if (_pricingTiers.length <= 1) {
      _showError('Bent viena pakopa turi likti.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ištrinti pakopą?'),
        content: Text('${tier.name} — ${tier.price.toStringAsFixed(0)} €'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ne')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ištrinti', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await PricingTierService.remove(tier.id);
      await _reloadPricingTiers();
    } catch (e) {
      _showError('Nepavyko ištrinti: $e');
    }
  }

  Widget _buildTierRow(PricingTier tier) {
    final isLast = _isLastTier(tier);

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        tier.isActive()
            ? Icons.check_circle
            : tier.isExpired()
                ? Icons.cancel
                : Icons.schedule,
        color: tier.isActive()
            ? Colors.green
            : tier.isExpired()
                ? Colors.grey
                : const Color(0xFFEAB308),
      ),
      title: Text(
        '${tier.name}: ${tier.price.toStringAsFixed(0)} €',
        style: const TextStyle(
          color: QortColors.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: tier.validUntil != null
          ? Text('Iki ${formatPricingTierDate(tier.validUntil!)}')
          : const Text('Galioja visada (paskutinė)'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isLast)
            IconButton(
              icon: const Icon(Icons.add_circle, color: Color(0xFFEAB308)),
              tooltip: 'Pratęsti +7d',
              onPressed: () => _extendTierByDays(tier, 7),
            ),
          IconButton(
            icon: const Icon(Icons.edit),
            onPressed: () => _editTier(tier),
          ),
          IconButton(
            icon: const Icon(Icons.delete, color: Colors.red),
            onPressed: () => _deleteTier(tier),
          ),
        ],
      ),
    );
  }

  Widget _buildPricingSection() {
    final eventId = _eventId;
    if (eventId == null || eventId.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: QortColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'REGISTRACIJOS VALDYMAS',
            style: GoogleFonts.oswald(
              color: QortColors.primary,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'KAINOS PAKOPOS',
            style: GoogleFonts.oswald(
              color: QortColors.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          if (_pricingTiers.isEmpty) ...[
            const Text(
              'Pakopų nėra — rodoma tournaments.entry_fee.',
              style: TextStyle(color: QortColors.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _createDefaultTierFromEntryFee,
              child: const Text('Sukurti „Įprasta“ pakopą iš dabartinės kainos'),
            ),
          ] else
            ..._pricingTiers.map(_buildTierRow),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _addTier,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('+ Pridėti pakopą'),
            ),
          ),
          const Divider(height: 32),
          Text(
            'REGISTRACIJOS TERMINAS',
            style: GoogleFonts.oswald(
              color: QortColors.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  _registrationDeadline != null
                      ? formatPricingTierDate(_registrationDeadline!)
                      : 'Nenurodyta (uždaryta pradžioje)',
                  style: const TextStyle(
                    color: QortColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ElevatedButton(
                onPressed: _extendRegistrationByWeek,
                child: const Text('Pratęsti +7d'),
              ),
              IconButton(
                icon: const Icon(Icons.edit),
                onPressed: _editRegistrationDeadline,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSponsorsSection() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: QortColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'RĖMĖJAI',
            style: GoogleFonts.oswald(
              color: QortColors.primary,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          if (_loadingSponsors)
            const Center(child: CircularProgressIndicator(strokeWidth: 2))
          else if (_eventSponsors.isEmpty)
            const Text(
              'Rėmėjų nėra.',
              style: TextStyle(color: QortColors.textSecondary, fontSize: 12),
            )
          else
            Column(
              children: _eventSponsors.map((s) {
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: QortColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: QortColors.border),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.95),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: CachedNetworkImage(
                          imageUrl: s.logoUrl,
                          fit: BoxFit.contain,
                          errorWidget: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.name?.toString().isNotEmpty == true
                                  ? s.name!.toString()
                                  : 'Rėmėjas',
                              style: const TextStyle(
                                color: QortColors.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if ((s.sponsorLabel?.trim().isNotEmpty ?? false))
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  s.sponsorLabel!.trim(),
                                  style: const TextStyle(
                                    color: QortColors.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Redaguoti',
                        onPressed: () => _editSponsor(s),
                        icon: const Icon(
                          LucideIcons.pencil,
                          color: QortColors.textSecondary,
                          size: 18,
                        ),
                      ),
                      Switch(
                        value: s.isMain,
                        activeThumbColor: const Color(0xFFD946EF),
                        onChanged: (v) => v ? _setMainSponsor(s.id) : null,
                      ),
                      IconButton(
                        onPressed: () => _removeSponsor(s.id),
                        icon: const Icon(
                          LucideIcons.trash2,
                          color: Colors.redAccent,
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _addSponsorForEvent,
              icon: const Icon(LucideIcons.plus, size: 18),
              label: const Text('Pridėti rėmėją'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTournamentCoverSection() {
    final hasCover = widget.tournament['image_url'] != null ||
        _pendingCoverFile != null ||
        _pendingCoverBytes != null;
    final usePending = _pendingCoverFile != null || _pendingCoverBytes != null;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: QortColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'TURNYRO VAIZDAS',
            style: GoogleFonts.oswald(
              color: QortColors.primary,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 12),
          if (hasCover)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(
                        Icons.flip,
                        size: 20,
                        color: QortColors.textSecondary,
                      ),
                      tooltip: 'Veidrodis',
                      onPressed: () async {
                        setState(() {
                          _flipHorizontal = !_flipHorizontal;
                          _pendingCoverTransforms = true;
                        });
                        await _saveCoverTransforms();
                      },
                      padding: const EdgeInsets.all(4),
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                    ),
                    const SizedBox(width: 4),
                    ...TournamentCoverColorFilters.presets.entries.map((e) {
                      final key = e.key;
                      final current = usePending
                          ? _coverFilterPreset
                          : (widget.tournament['cover_filter_preset']?.toString() ??
                              'original');
                      final selected = current == key;
                      return Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          label: Text(
                            e.value,
                            style: const TextStyle(fontSize: 11),
                          ),
                          selected: selected,
                          onSelected: (_) async {
                            setState(() {
                              _coverFilterPreset = key;
                              _pendingCoverTransforms = true;
                            });
                            await _saveCoverTransforms();
                          },
                          selectedColor:
                              const Color(0xFFD946EF).withValues(alpha: 0.18),
                          backgroundColor: QortColors.surfaceElevated,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 0,
                          ),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          labelStyle: TextStyle(
                            color: selected
                                ? QortColors.textPrimary
                                : QortColors.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                          side: BorderSide(
                            color:
                                selected ? const Color(0xFFD946EF) : QortColors.border,
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: hasCover
                ? TournamentComposerPreview(
                    composer: _buildComposerWidget(),
                    sponsorBand: TournamentSponsorBand(
                      compact: false,
                      mainSponsor: (() {
                        final main = _eventSponsors.where((s) => s.isMain).toList();
                        return main.isNotEmpty ? main.first : null;
                      })(),
                      extraSponsors: _eventSponsors.where((s) => !s.isMain).toList(),
                    ),
                  )
                : _coverPlaceholder(),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _pickTournamentCoverImage,
              icon: const Icon(LucideIcons.camera, size: 18),
              label: Text(
                hasCover ? 'Keisti nuotrauką' : 'Įkelti nuotrauką',
                style: GoogleFonts.bebasNeue(fontSize: 16, letterSpacing: 1),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD946EF),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: hasCover ? _openShareSheet : null,
              icon: const Icon(LucideIcons.share2, size: 18),
              label: Text(
                'DALINTIS SOC TINKLUOSE',
                style: GoogleFonts.bebasNeue(
                  color: QortColors.primary,
                  fontSize: 16,
                  letterSpacing: 1,
                ),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: QortColors.primary,
                side: const BorderSide(color: QortColors.primary),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverPlaceholder() {
    return Container(
      color: QortColors.surfaceElevated,
      child: const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.imageOff, color: QortColors.textSecondary, size: 36),
            SizedBox(height: 8),
            Text(
              'Vaizdas nepasirinktas',
              style: TextStyle(color: QortColors.textSecondary, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveEventOrganizer() async {
    final eventId = widget.tournament['event_id']?.toString();
    if (eventId == null || eventId.isEmpty) {
      _showError('Renginys nerastas (event_id)');
      return;
    }
    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client.from('events').update({
        'organizer': _organizerCtrl.text.trim(),
        'organizer_email': _organizerEmailCtrl.text.trim().isEmpty
            ? null
            : _organizerEmailCtrl.text.trim(),
        'organizer_phone': _organizerPhoneCtrl.text.trim().isEmpty
            ? null
            : _organizerPhoneCtrl.text.trim(),
      }).eq('id', eventId);
      _showSuccess('Organizatoriaus duomenys išsaugoti');
    } catch (e) {
      _showError('Klaida: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _buildOrganizerEventSection() {
    final eventId = widget.tournament['event_id']?.toString();
    if (eventId == null || eventId.isEmpty) {
      return const SizedBox.shrink();
    }

    InputDecoration fieldDeco(String label, {String? hint, IconData? icon}) {
      return InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 16) : null,
        filled: true,
        fillColor: const Color(0xFF202025),
        labelStyle: const TextStyle(color: Colors.white70),
        hintStyle: const TextStyle(color: Colors.white38),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: QortColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ORGANIZATORIUS',
            style: GoogleFonts.oswald(
              color: const Color(0xFFEAB308),
              fontSize: 14,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _organizerCtrl,
            style: const TextStyle(color: QortColors.textPrimary),
            decoration: fieldDeco('Organizatorius', icon: LucideIcons.user),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _organizerEmailCtrl,
            keyboardType: TextInputType.emailAddress,
            style: const TextStyle(color: QortColors.textPrimary),
            decoration: fieldDeco(
              'El. paštas (neprivaloma)',
              hint: 'info@klubas.lt',
              icon: LucideIcons.mail,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _organizerPhoneCtrl,
            keyboardType: TextInputType.phone,
            style: const TextStyle(color: QortColors.textPrimary),
            decoration: fieldDeco(
              'Telefonas (neprivaloma)',
              hint: '+370 600 12345',
              icon: LucideIcons.phone,
            ),
          ),
          const SizedBox(height: 15),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD946EF),
              ),
              onPressed: _isLoading ? null : _saveEventOrganizer,
              child: const Text(
                'IŠSAUGOTI ORGANIZATORIŲ',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAndSetStatus(String status, String message) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: QortColors.surface,
        title: const Text('Patvirtinti'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Atšaukti'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Taip'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    try {
      if (_eventId != null && _eventId!.isNotEmpty) {
        await EventLifecycleService.setEventStatus(
          eventId: _eventId!,
          status: status,
        );
      } else {
        await EventLifecycleService.setTournamentStatus(
          tournamentId: widget.tournament['id'].toString(),
          status: status,
        );
      }
      if (!mounted) return;
      setState(() => _eventStatus = status);
      widget.tournament['status'] = status;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Būsena pakeista į "$status"')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Klaida: $e')),
      );
    }
  }

  Widget _buildEventLifecycleSection() {
    final status = _eventStatus ?? widget.tournament['status']?.toString() ?? '—';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.shieldAlert, color: Colors.amber, size: 22),
              const SizedBox(width: 8),
              Text(
                'SUPER ADMIN — BŪSENA',
                style: GoogleFonts.bebasNeue(
                  color: Colors.amber,
                  fontSize: 22,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Dabartinė: $status',
            style: const TextStyle(color: QortColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (status != 'cancelled')
            _btn(
              'Atšaukti turnyrą',
              LucideIcons.ban,
              Colors.redAccent,
              () => _confirmAndSetStatus(
                'cancelled',
                'Atšaukti turnyrą? Jis nebus rodomas viešame sąraše.',
              ),
            ),
          if (status != 'cancelled') const SizedBox(height: 10),
          if (status != 'archived')
            _btn(
              'Archyvuoti',
              LucideIcons.archive,
              Colors.grey,
              () => _confirmAndSetStatus(
                'archived',
                'Archyvuoti turnyrą? Jis dingsta iš visur.',
              ),
            ),
          if (status != 'archived') const SizedBox(height: 10),
          if (status == 'finished' || status == 'cancelled' || status == 'archived')
            _btn(
              'Atstatyti į vykstantį',
              LucideIcons.rotateCcw,
              Colors.greenAccent,
              () => _confirmAndSetStatus(
                'in_progress',
                'Grąžinti turnyrą į "in_progress" būseną?',
              ),
            ),
        ],
      ),
    );
  }

  bool get _hasFee => _pricingTiers.isEmpty
      ? ((widget.tournament['entry_fee'] as num?) ?? 0) > 0
      : _pricingTiers.any((t) => t.price > 0);

  OrganizerOverview _overviewAt(DateTime now, {bool withRotation = true}) =>
      OrganizerOverview.of(
        closed: _isClosed,
        stages: _stages,
        matches: [
          ...List<Map<String, dynamic>>.from(_existingMatches),
          if (withRotation) ...rotationAsMatches(_rotation),
        ],
        participants: List<Map<String, dynamic>>.from(_participants),
        divisions: _tournamentDivisions,
        hasFee: _hasFee,
        now: now,
      );

  /// Grupėse kas nors pakeista: apžvalga turi rodyti naują būseną.
  Future<void> _refreshRotation() async {
    try {
      final fresh = await const RotationService()
          .state(widget.tournament['id'].toString());
      if (mounted) setState(() => _rotation = fresh);
    } catch (_) {}
  }

  Widget _buildMatches() {
    final now = DateTime.now();
    return RotationOr(
      stages: _stages,
      rotation: RotationView(
        tournamentId: widget.tournament['id'].toString(),
        stages: _stages,
        userId: _ownId ?? Supabase.instance.client.auth.currentUser?.id,
        organizer: true,
        helper: _isHelper,
        closed: _isClosed,
        venueType: _venueLabel,
        substitutes: {
          for (final p in _participants)
            if (p['user_id'] != null && p['is_injured'] != true)
              p['user_id'].toString(): _participantDisplayName(p['user_id']),
        },
        onChanged: _refreshRotation,
      ),
      other: () => OrganizerMatchesView(
      overview: _overviewAt(now, withRotation: false),
      matches: List<Map<String, dynamic>>.from(_existingMatches),
      stages: _stages,
      nameOf: _participantDisplayName,
      venueType: _venueLabel,
      now: now,
      closed: _isClosed,
      filter: _matchFilter,
      onFilter: (f) => setState(() => _matchFilter = f),
      onResult: _enterMatchResult,
      onSchedule: _scheduleMatch,
      onDispute: _resolveDisputeDialog,
      onRemind: (matches) => _sendReminders(matches: matches),
      ownId: _ownId,
    ),
    );
  }

  Widget _buildParticipants() => OrganizerParticipantsView(
        overview: _overviewAt(DateTime.now()),
        participants: List<Map<String, dynamic>>.from(_participants),
        matches: List<Map<String, dynamic>>.from(_existingMatches),
        divisions: _tournamentDivisions,
        injuredIds: {
          for (final e in _globalInjuries.entries)
            if (e.value) e.key,
        },
        hasFee: _hasFee,
        closed: _isClosed,
        filter: _participantFilter,
        onFilter: (f) => setState(() => _participantFilter = f),
        initialDivision: _participantDivision,
        onAction: _handleParticipantAction,
        onRemindPayment: (unpaid) => _sendReminders(unpaid: unpaid),
        onDivisions: _chooseDivisions,
        helper: _isHelper,
      );

  /// Vien besikeičiančios poros: RP neskiriami.
  bool get _noRp => _rotation.isNotEmpty && _existingMatches.isEmpty;

  Widget _buildOverview() {
    final now = DateTime.now();
    final overview = _overviewAt(now);
    return OrganizerOverviewView(
      tournamentName: widget.tournament['name']?.toString() ?? 'Turnyras',
      overview: overview,
      now: now,
      cancelled: _isCancelled,
      onStep: _onOverviewStep,
      onAlert: (alert) => _onOverviewAlert(alert, overview),
      onSchedule: () => _existingMatches.isEmpty && _rotation.isNotEmpty
          ? _openMatches(MatchFilter.open)
          : _openBulkScheduler(_existingMatches, _participants, _stages),
      onBroadcast: _showBroadcastDialog,
      onFinish: _openFinishScreen,
      onHelpers: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => TournamentHelpersScreen(
            tournamentId: widget.tournament['id'].toString(),
          ),
        ),
      ),
      helper: _isHelper,
      noRp: _noRp,
      extra: [
        if (!_isHelper) ...[
          const SizedBox(height: 12),
          _buildOrphanParticipantsCard(),
        ],
      ],
    );
  }

  void _onOverviewStep(OrganizerStep step, StageProgress? stage) {
    switch (step) {
      case OrganizerStep.addStages:
        _openTemplates(_tournamentDivisions.first);
      case OrganizerStep.chooseRouting:
        setState(() {
          _selectedTab = _tournamentDivisions.contains(stage?.division)
              ? stage!.division
              : _tournamentDivisions.first;
        });
      case OrganizerStep.createMatches:
        _generateGroups();
      case OrganizerStep.playMatches:
        _openMatches(MatchFilter.open);
      case OrganizerStep.closed:
        _openMatches(MatchFilter.all);
      case OrganizerStep.nextRound:
        _startNextSwissRound(stage!.id, stage.swissUnfinished);
      case OrganizerStep.passOn:
        _passOn(stage!.id);
      case OrganizerStep.finish:
        _openFinishScreen();
      case OrganizerStep.waitParticipants:
        break;
    }
  }

  Future<void> _chooseDivisions() async {
    final divisions = await _askMissingDivisions(generate: false);
    if (divisions == null || divisions.isEmpty || !mounted) return;
    setState(() => _isLoading = true);
    try {
      await _writeDivisions(divisions);
      _showSuccess('Divizionai išsaugoti');
    } catch (e) {
      _showError('Klaida: $e');
    }
    _loadData();
  }

  void _onOverviewAlert(OrganizerAlert alert, OrganizerOverview overview) {
    switch (alert) {
      case OrganizerAlert.disputed:
        overview.disputed.length == 1 &&
                overview.disputed.first['players'] == null &&
                !playsInMatch(overview.disputed.first, _ownId)
            ? _resolveDisputeDialog(overview.disputed.first)
            : _openMatches(MatchFilter.disputed);
      case OrganizerAlert.withoutDivision:
        _chooseDivisions();
      case OrganizerAlert.unscheduled:
        overview.unscheduled.any((m) => m['players'] != null)
            ? _openMatches(MatchFilter.open)
            : _openBulkScheduler(overview.unscheduled, _participants, _stages);
      case OrganizerAlert.overdue:
        _openMatches(MatchFilter.overdue);
      case OrganizerAlert.unconfirmed:
        _openMatches(MatchFilter.unconfirmed);
      case OrganizerAlert.unpaid:
        _openParticipants(ParticipantFilter.unpaid);
      case OrganizerAlert.notPlayed:
        _openParticipants(ParticipantFilter.notPlayed);
    }
  }

  String _matchLabel(Map<String, dynamic> m) =>
      '${_participantDisplayName(m['player1_id'])} – '
      '${_participantDisplayName(m['player2_id'])}';

  Widget _buildBendraInfo() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Colors.blue.shade900, Colors.blue.shade800],
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              const Icon(LucideIcons.users, color: QortColors.textPrimary, size: 35),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "BENDRAI UŽSIREGISTRAVĘ DALYVIAI",
                      style: GoogleFonts.oswald(
                        color: QortColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    Text(
                      "${_participants.length} ŽAIDĖJAI",
                      style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 28,
                        letterSpacing: 1,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 30),

        _buildTournamentCoverSection(),

        const SizedBox(height: 30),

        _buildOrganizerEventSection(),

        const SizedBox(height: 30),

        _buildSponsorsSection(),

        const SizedBox(height: 30),

        _buildPricingSection(),

        const SizedBox(height: 30),

        if (_isSuperAdmin) ...[
          _buildEventLifecycleSection(),
          const SizedBox(height: 20),
          _buildSuperAdminBotsPanel(),
          const SizedBox(height: 20),
        ],

        if (!_isSuperAdmin)
          _btn(
            "🤖 GENERUOTI BOTUS TESTAVIMUI",
            LucideIcons.bot,
            Colors.greenAccent,
            () => _showError('Botų generavimas — tik super admin.'),
          ),
        if (!_isSuperAdmin) const SizedBox(height: 15),
        _btn(
          "📢 MASINIS PRANEŠIMAS VISIEMS",
          LucideIcons.mic,
          Colors.yellow,
          _showBroadcastDialog,
        ),
        const SizedBox(height: 15),
        if (!_isClosed) ...[
          _btn(
            "UŽBAIGTI ARBA ATŠAUKTI TURNYRĄ",
            LucideIcons.flag,
            Colors.redAccent,
            _openFinishScreen,
          ),
          const SizedBox(height: 15),
        ],

        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: QortColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: QortColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "ŽAIDIMO ERDVĖ (Globalu)",
                style: TextStyle(
                  color: Colors.purpleAccent,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              const QortFieldHelpLabel(
                label: "Kaip vadinsime aikšteles visame turnyre?",
                help: QortFormHelpTexts.adminVenueType,
              ),
              _buildDropdown(
                "Vietos Tipas",
                _venueType,
                _venueTypes,
                (v) => setState(() => _venueType = v!),
              ),
              if (_venueType == "Kitas (įrašyti savo...)") ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _customVenueCtrl,
                  style: const TextStyle(color: QortColors.textPrimary),
                  decoration: InputDecoration(
                    hintText: "Pvz.: Ringas, Baseinas...",
                    filled: true,
                    fillColor: const Color(0xFF202025),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 15),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.purple,
                  ),
                  onPressed: _saveSettings,
                  child: const Text(
                    "IŠSAUGOTI ERDVĘ",
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 50),
        Center(
          child: TextButton.icon(
            onPressed: () {
              showDialog(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: const Color(0xFF1E293B),
                  title: const Text(
                    "Ištrinti viską?",
                    style: TextStyle(color: QortColors.textPrimary),
                  ),
                  content: const Text(
                    "Tai ištrins visus mačus ir rezultatus visuose divizionuose. Ar tikrai norite tęsti?",
                    style: TextStyle(color: QortColors.textSecondary),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text("Atšaukti"),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _resetMatches();
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                      ),
                      child: const Text(
                        "Taip, Ištrinti",
                        style: TextStyle(color: QortColors.textPrimary),
                      ),
                    ),
                  ],
                ),
              );
            },
            icon: const Icon(
              LucideIcons.rotateCcw,
              color: Colors.red,
              size: 16,
            ),
            label: const Text(
              "IŠTRINTI VISKĄ IR PERKURTI",
              style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  bool get _isCancelled => widget.tournament['status'] == 'cancelled';

  /// Vien status 'finished' nepakanka: jį pasibaigus datai nustato serveris,
  /// o vietos ir RP tada dar neišdalinti.
  bool get _isClosed =>
      _isCancelled || widget.tournament['finished_at'] != null;

  Widget _buildDivisionView(String division) {
    final p = context.qortPalette;
    List<dynamic> divParticipants = _participants
        .where((p) => p['division'] == division || p['division'] == null)
        .toList();
    List<dynamic> divStages = _stages
        .where((s) => s['division'] == division)
        .toList();
    List<String> divStageIds = divStages
        .map((s) => s['id'].toString())
        .toList();
    List<dynamic> divMatches = _existingMatches
        .where((m) =>
            divStageIds.contains(m['stage']) ||
            // Piramidės iššūkiai etapo id neturi — priskiriami pagal žaidėją.
            (m['stage'] == 'ladder' &&
                divParticipants.any((p) => p['user_id'] == m['player1_id'])))
        .toList();
    // Piramidėje mačų gali ir nebūti: ji prasideda, kai paskirstytos vietos.
    final ladderStarted =
        divStages.any((s) => TournamentEngine.isLadderFormat(s['format']?.toString() ?? '')) &&
            divParticipants.any((p) => p['ladder_position'] != null);

    final ownStages = _stagesForDivision(division);
    final hasRotation = ownStages.any(
        (s) => _rotation.any((r) => r.id == s['id'].toString()));
    bool hasMatches = divMatches.isNotEmpty || hasRotation;
    final isCompleted = _isClosed;

    final flows = stageFlows(ownStages, _divisionPlayers(division));
    final problems = stageProblems(ownStages, flows);
    final started = _divisionStarted(division);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          color: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: p.border),
          ),
          child: ListTile(
            title: Text(
              'Dalyviai: ${divParticipants.length}',
              style: TextStyle(
                color: p.textPrimary,
                fontWeight: FontWeight.bold,
              ),
            ),
            subtitle: Text(
              'Atvykimas, mokėjimai ir traumos',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            trailing: Icon(LucideIcons.chevronRight, color: p.textSecondary),
            onTap: () => _openParticipants(
              ParticipantFilter.all,
              division: division,
            ),
          ),
        ),
        const SizedBox(height: 30),

        Text(
          'Etapai',
          style: TextStyle(
            color: p.textPrimary,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 12),
        if (ownStages.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'Pasirinkite, kaip vyks turnyras: etapai bus sukurti patys, o '
              'pakeisti juos galėsite bet kada iki mačų sudarymo.',
              style: TextStyle(color: p.textSecondary, height: 1.4),
            ),
          ),
        for (final stage in ownStages)
          StageSettingsCard(
            key: ValueKey(stage['id']),
            stage: stage,
            stages: ownStages,
            flow: flows[stage['id'].toString()]!,
            sport: widget.tournament['sport']?.toString(),
            problems: problems[stage['id'].toString()] ?? const [],
            started: _stageStarted(stage),
            closed: isCompleted,
            initiallyOpen: _openStages.contains(stage['id'].toString()),
            onChanged: () => setState(() {}),
            onDelete: () => _deleteStage(stage),
            onPickDate: (field) =>
                _selectStageDate(_stages.indexOf(stage), field),
            onCreateTarget: (link) =>
                _addStage(division, from: stage, link: link),
          ),
        if (!isCompleted) ...[
          if (!started)
            ownStages.isEmpty
                ? ElevatedButton.icon(
                    onPressed: () => _openTemplates(division),
                    icon: const Icon(LucideIcons.layoutTemplate, size: 18),
                    label: const Text('Pasirinkti turnyro eigą'),
                  )
                : OutlinedButton.icon(
                    onPressed: () => _openTemplates(division),
                    icon: const Icon(LucideIcons.layoutTemplate, size: 18),
                    label: const Text('Pasirinkti kitą turnyro eigą'),
                  ),
          TextButton.icon(
            onPressed: () => _addStage(division),
            icon: const Icon(LucideIcons.plus, size: 18),
            label: const Text('Pridėti etapą rankiniu būdu'),
          ),
        ],

        if (!isCompleted)
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(LucideIcons.save, color: QortColors.textPrimary),
                label: const Text(
                  "IŠSAUGOTI ETAPUS",
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onPressed: _saveSettings,
              ),
            ),
          ),

        const SizedBox(height: 24),
        Text(
          "DIVIZIONO VEIKSMAI",
          style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
            letterSpacing: 1,
          ),
        ),
        const SizedBox(height: 10),

        if (!isCompleted)
          _btn(
            "1. GENERUOTI MAČUS (Visam turnyrui)",
            LucideIcons.playCircle,
            const Color(0xFFD946EF),
            _generateGroups,
            on: !hasMatches,
          ),

        if (hasMatches || ladderStarted) ...[
          if (!isCompleted && !hasRotation) ...[
            const SizedBox(height: 15),
            _btn(
              "TVARKARAŠČIO PLANUOKLIS",
              LucideIcons.calendarClock,
              Colors.blueAccent,
              () => _openBulkScheduler(divMatches, divParticipants, divStages),
            ),
          ],

          const SizedBox(height: 15),

          if (!isCompleted)
            ...divStages.map((stage) {
              bool hasActiveMatches =
                  TournamentEngine.isLadderFormat(stage['format']?.toString() ?? '')
                      ? ladderStarted
                      : divMatches.any((m) => m['stage'] == stage['id']);
              bool hasRouting =
                  stage['advance_to'] != 'none' || stage['drop_to'] != 'none';

              // Kitas etapas jau turi dalyvių iš kito šaltinio ir laukia šio,
              // net jei jame mačų nebuvo.
              final awaited = divStages.any((t) =>
                  t['entrants'] is Map &&
                  !(t['entrants'] as Map).containsKey(stage['id']) &&
                  (stage['advance_to'] == t['id'] ||
                      stage['drop_to'] == t['id']));
              final swiss = TournamentEngine.swissGroupsWithRoundsLeft(
                stage,
                List<Map<String, dynamic>>.from(_existingMatches),
                List<Map<String, dynamic>>.from(_participants),
              );

              return Column(
                children: [
                  if (swiss.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 15),
                      child: _btn(
                        "${stage['name']}: KITAS RATAS "
                        "(dabar ${swiss.first.round} iš ${swiss.first.total})",
                        LucideIcons.shuffle,
                        Colors.blueAccent,
                        () => _startNextSwissRound(
                          stage['id'].toString(),
                          swiss.fold(0, (n, g) => n + g.unfinished),
                        ),
                      ),
                    ),
                  if ((hasActiveMatches || awaited) && hasRouting)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 15),
                      child: _btn(
                        "BAIGTI: ${stage['name']} -> PERDUOTI TOLIAU",
                        LucideIcons.gitMerge,
                        Colors.orange,
                        () => _passOn(stage['id'].toString()),
                        on: true,
                      ),
                    ),
                ],
              );
            }),

          _btn(
            "PERŽIŪRĖTI REZULTATUS",
            LucideIcons.trophy,
            Colors.green,
            _openPublicPage,
          ),

          // --- NAUJAS UŽDARYMO MYGTUKAS ---
          if (!isCompleted)
            Padding(
              padding: const EdgeInsets.only(top: 15),
              child: _btn(
                "🏆 UŽBAIGTI ARBA ATŠAUKTI TURNYRĄ",
                LucideIcons.award,
                Colors.redAccent,
                _openFinishScreen,
              ),
            ),

          if (isCompleted)
            Padding(
              padding: const EdgeInsets.only(top: 15),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.green.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.green),
                ),
                child: Column(
                  children: [
                    const Icon(
                      LucideIcons.checkCircle,
                      color: Colors.green,
                      size: 30,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _isCancelled
                          ? "TURNYRAS ATŠAUKTAS"
                          : "TURNYRAS BAIGTAS IR UŽRAKINTAS",
                      style: GoogleFonts.bebasNeue(
                        color: Colors.green,
                        fontSize: 24,
                        letterSpacing: 1,
                      ),
                    ),
                    Text(
                      _isCancelled
                          ? "Vietos ir RP neskirstomi."
                          : "RP ir XP taškai sėkmingai išdalinti žaidėjams.",
                      style: const TextStyle(color: QortColors.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          // --------------------------------
        ],
      ],
    );
  }

  Widget _buildDropdown(
    String label,
    String value,
    List<String> items,
    Function(String?) onChanged,
  ) {
    if (!items.contains(value)) items.add(value);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 5),
      decoration: BoxDecoration(
        color: QortColors.background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          dropdownColor: QortColors.background,
          style: const TextStyle(color: QortColors.textPrimary, fontSize: 14),
          items: items
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _btn(String t, IconData i, Color c, VoidCallback f, {bool on = true}) {
    return Opacity(
      opacity: on ? 1 : 0.5,
      child: Material(
        color: QortColors.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: on ? f : null,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border.all(
                color: on ? c.withOpacity(0.5) : QortColors.border,
              ),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Icon(i, color: c),
                const SizedBox(width: 20),
                Expanded(
                  child: Text(
                    t,
                    style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 18,
                      letterSpacing: 1,
                    ),
                  ),
                ),
                const Icon(LucideIcons.chevronRight, color: Colors.white30),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class BulkScheduleScreen extends StatefulWidget {
  final List<dynamic> matches;
  final List<dynamic> participants;
  final List<dynamic> stages;
  final String venueType;

  const BulkScheduleScreen({
    super.key,
    required this.matches,
    required this.participants,
    required this.stages,
    required this.venueType,
  });

  @override
  State<BulkScheduleScreen> createState() => _BulkScheduleScreenState();
}

class _BulkScheduleScreenState extends State<BulkScheduleScreen> {
  bool _isLoading = false;
  late List<dynamic> _localMatches;

  @override
  void initState() {
    super.initState();
    _localMatches = List.from(widget.matches);
  }

  String _getPlayerName(String? id) {
    if (id == null) return "TBD (Laukiama)";
    for (var p in widget.participants) {
      if (p['user_id'] == id) return p['team_name'] ?? "Žaidėjas";
    }
    return "Nežinomas";
  }

  Future<void> _shiftAllTimes(int minutes) async {
    setState(() => _isLoading = true);
    try {
      final client = Supabase.instance.client;
      for (int i = 0; i < _localMatches.length; i++) {
        var m = _localMatches[i];
        if (m['scheduled_time'] != null &&
            m['status'] != 'completed' &&
            m['status'] != 'cancelled') {
          DateTime dt = DateTimeUtils.fromIso(
            m['scheduled_time'].toString(),
          ).add(Duration(minutes: minutes));
          String newIso = DateTimeUtils.toIsoUtc(dt);
          await client
              .from('matches')
              .update({'scheduled_time': newIso})
              .eq('id', m['id']);
          _localMatches[i]['scheduled_time'] = newIso;
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Laikai sėkmingai pastumti!"),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Klaida: $e"), backgroundColor: Colors.red),
        );
      }
    }
    setState(() => _isLoading = false);
  }

  Future<void> _showEditDialog(Map<String, dynamic> match, int index) async {
    final changes = await showMatchScheduleDialog(
      context,
      match: match,
      nameOf: (id) => _getPlayerName(id?.toString()),
      venueType: widget.venueType,
    );
    if (changes == null || !mounted) return;
    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client
          .from('matches')
          .update(changes)
          .eq('id', match['id']);
      if (!mounted) return;
      _localMatches[index].addAll(changes);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Klaida: $e"), backgroundColor: Colors.red),
      );
    }
    setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    Map<String, List<dynamic>> grouped = {};
    for (var m in _localMatches) {
      String stageId = m['stage']?.toString() ?? '';
      String stageLabel = "Kiti Mačai";
      var matchingStages = widget.stages
          .where((s) => s['id'] == stageId)
          .toList();
      if (matchingStages.isNotEmpty) {
        stageLabel = (matchingStages.first['name'] ?? "Etapas")
            .toString()
            .toUpperCase();
      }
      grouped.putIfAbsent(stageLabel, () => []).add(m);
    }

    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        title: Text(
          "TVARKARAŠČIO PLANUOKLIS",
          style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
            letterSpacing: 1,
          ),
        ),
        iconTheme: const IconThemeData(color: QortColors.textPrimary),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.clock4, color: Colors.orange),
            onPressed: () => _shiftAllTimes(30),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Colors.blue))
          : ListView(
              padding: const EdgeInsets.all(15),
              children: [
                const QortHelpBanner(
                  title: 'Tvarkaraščio planuoklis',
                  bullets: QortFormHelpTexts.bulkSchedule,
                  accentColor: Colors.blue,
                ),
                ...grouped.entries.map((entry) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 15, bottom: 10),
                      child: Text(
                        entry.key,
                        style: GoogleFonts.bebasNeue(
                          color: Colors.blueAccent,
                          fontSize: 24,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                    ...entry.value.map((m) {
                      int idx = _localMatches.indexOf(m);
                      String st = m['scheduled_time'] != null
                          ? DateFormat('MM-dd HH:mm').format(
                              DateTimeUtils.fromIso(m['scheduled_time'].toString()),
                            )
                          : "Nepaskirta";
                      return Card(
                        color: QortColors.surface,
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          title: Text(
                            "${_getPlayerName(m['player1_id'])} VS ${_getPlayerName(m['player2_id'])}",
                            style: const TextStyle(
                              color: QortColors.textPrimary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          subtitle: Text(
                            st,
                            style: TextStyle(
                              color: st == "Nepaskirta"
                                  ? QortColors.textSecondary
                                  : Colors.blue,
                              fontSize: 12,
                            ),
                          ),
                          trailing: const Icon(
                            LucideIcons.edit,
                            color: QortColors.textSecondary,
                          ),
                          onTap: () => _showEditDialog(m, idx),
                        ),
                      );
                    }),
                  ],
                );
              }),
              ],
            ),
    );
  }
}

class _TierDialogDraft {
  String name;
  double price;
  DateTime? validUntil;
  late final TextEditingController nameCtrl;
  late final TextEditingController priceCtrl;

  _TierDialogDraft({
    this.name = '',
    this.price = 0,
    this.validUntil,
  }) {
    nameCtrl = TextEditingController(text: name);
    priceCtrl = TextEditingController(
      text: price > 0 ? price.toStringAsFixed(0) : '',
    );
  }

  void dispose() {
    nameCtrl.dispose();
    priceCtrl.dispose();
  }
}
