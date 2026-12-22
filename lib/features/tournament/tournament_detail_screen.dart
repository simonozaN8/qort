import 'dart:async';

import 'package:flutter/material.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_mode_colors.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/display_names.dart';
import '../../core/utils/rp_calculator.dart';
import '../../core/utils/tournament_stage_order.dart';
import '../../core/widgets/qort_form_help.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'standings_tab.dart';
import 'tournament_bracket_view.dart';
import 'tournament_chat_tab.dart';
import 'schedule_tab.dart';
import 'ladder_tab.dart';
import 'results_tab.dart';
import 'tournament_engine.dart';
import '../../core/services/match_auto_activate_service.dart';
import '../../core/services/match_dispute_service.dart';
import '../../core/widgets/match_dispute_dialog.dart';
import '../../core/constants/query_limits.dart';
import '../../core/constants/match_constants.dart';
import '../../core/models/sport_catalog_entry.dart';
import '../../core/services/tournament_registration_service.dart';
import '../../core/services/pricing_tier_service.dart';
import '../../core/widgets/pricing_tier_display.dart';
import '../../core/services/sports_catalog_service.dart';
import '../../core/utils/sport_levels.dart';
import '../../core/utils/tournament_format_utils.dart';
import '../teams/create_team_screen.dart';
import '../teams/team_model.dart';
import '../../core/widgets/stock_image_attribution.dart';
import 'package:cached_network_image/cached_network_image.dart';

class TournamentDetailScreen extends StatefulWidget {
  final Map<String, dynamic> tournament;
  final int initialTabIndex;
  const TournamentDetailScreen({
    super.key,
    required this.tournament,
    this.initialTabIndex = 0,
  });
  @override
  State<TournamentDetailScreen> createState() => _TournamentDetailScreenState();
}

class _TournamentDetailScreenState extends State<TournamentDetailScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  List<dynamic> _participants = [];
  List<dynamic> _matches = [];
  String _matchFormat = "Standard";
  bool _isLoading = true;
  String? _currentUserId;
  bool _isAdmin = false;
  bool _isParticipating = false;
  List<dynamic> _stages = [];
  String? _tournamentStatus;
  bool _forceShowResults = false;
  late final Set<int> _builtTabs = {0, widget.initialTabIndex};

  /// Trumpas cache — greitas antras atidarymas to paties turnyro.
  static final Map<String, _TournamentDetailCache> _detailCache = {};
  static const _cacheTtl = Duration(minutes: 5);

  int _myLevelInThisSport = 1;
  SportCatalogEntry? _sportCatalogEntry;
  List<PricingTier> _pricingTiers = [];
  String? _eventRules;
  bool _rulesAcknowledged = false;

  @override
  void initState() {
    super.initState();
    final user = Supabase.instance.client.auth.currentUser;
    _currentUserId = user?.id;
    _isAdmin = widget.tournament['owner_id'] == _currentUserId;

    _matchFormat = widget.tournament['match_format'] ?? "Standard";

    if (widget.tournament['stages_config'] != null) {
      final raw = widget.tournament['stages_config'] is List
          ? List.from(widget.tournament['stages_config'])
          : [widget.tournament['stages_config']];
      // stages_config kartais saugomas child-first (Finalas → grupės); rodymui
      // rikiuojame: šaltiniai → paguoda → finalas.
      _stages = TournamentStageOrder.sortedForDisplay(raw);
    }

    _tournamentStatus = widget.tournament['status']?.toString();
    _tabController = TabController(
      length: _tabCount,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, _tabCount - 1),
    );
    _tabController.addListener(_onTabChanged);
    _loadAllData();
  }

  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    final i = _tabController.index;
    if (_builtTabs.add(i) && mounted) setState(() {});
  }

  bool get _showResultsTab {
    final s = (_tournamentStatus ?? widget.tournament['status']?.toString() ?? '')
        .toLowerCase();
    return _forceShowResults || s == 'finished' || s == 'completed';
  }

  int get _tabCount => 6 + (_showResultsTab ? 1 : 0);

  int get _resultsTabIndex => 5; // po DALYVIAI

  void _syncTabController({int? preferIndex}) {
    final len = _tabCount;
    if (_tabController.length == len) return;
    final old = _tabController;
    old.removeListener(_onTabChanged);
    final idx = (preferIndex ?? old.index).clamp(0, len - 1);
    _tabController = TabController(length: len, vsync: this, initialIndex: idx);
    _builtTabs.add(idx);
    _tabController.addListener(_onTabChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadAllData() async {
    final sw = Stopwatch()..start();
    final tId = widget.tournament['id'].toString();
    final client = Supabase.instance.client;
    final eventId = widget.tournament['event_id']?.toString();
    final sport = widget.tournament['sport']?.toString() ?? '';

    // Cache → greitas pirmas paint
    final cached = _detailCache[tId];
    final cacheHit = cached != null &&
        DateTime.now().difference(cached.at) < _cacheTtl;
    if (cacheHit && mounted) {
      setState(() {
        _participants = cached.participants;
        _matches = cached.matches;
        _tournamentStatus = cached.status ?? _tournamentStatus;
        _pricingTiers = cached.tiers;
        _eventRules = cached.eventRules;
        _isParticipating = _currentUserId != null &&
            cached.participants.any((p) => p['user_id'] == _currentUserId);
        _isLoading = false;
        _syncTabController();
      });
      debugPrint(
        '[tournament] cache hit ${sw.elapsedMilliseconds}ms id=$tId',
      );
    } else if (mounted) {
      setState(() => _isLoading = true);
    }

    try {
      // CRITICAL PATH — viskas lygiagrečiai (be reconcile/autoConfirm)
      const matchesSelect =
          'id, tournament_id, stage, round, match_num, group_name, '
          'player1_id, player2_id, status, score_p1, score_p2, winner_id, '
          'scheduled_time, venue_name, location_name, match_details, '
          'submitted_at, updated_at, submitter_id';

      final futures = <Future<dynamic>>[
        client
            .from('tournament_participants')
            .select(
              'id, user_id, team_name, division, status, payment_status, '
              'final_place, earned_rp, earned_xp, ladder_position',
            )
            .eq('tournament_id', tId)
            .limit(QueryLimits.tournamentParticipants),
        client
            .from('matches')
            .select(matchesSelect)
            .eq('tournament_id', tId)
            .order('round', ascending: true)
            .order('group_name', ascending: true)
            .order('match_num', ascending: true)
            .limit(QueryLimits.tournamentMatches),
        client
            .from('tournaments')
            .select('status')
            .eq('id', tId)
            .maybeSingle(),
        SportsCatalogService.byName(sport),
        if (_currentUserId != null)
          client
              .from('user_sports')
              .select('level')
              .eq('user_id', _currentUserId!)
              .eq('sport', sport)
              .maybeSingle()
        else
          Future<Map<String, dynamic>?>.value(null),
        if (eventId != null && eventId.isNotEmpty)
          PricingTierService.listByEvent(eventId)
        else
          Future<List<PricingTier>>.value(const []),
        if (eventId != null && eventId.isNotEmpty)
          client
              .from('events')
              .select('rules')
              .eq('id', eventId)
              .maybeSingle()
        else
          Future<Map<String, dynamic>?>.value(null),
      ];

      final results = await Future.wait(futures);
      debugPrint(
        '[tournament] critical Future.wait ${sw.elapsedMilliseconds}ms',
      );

      final pData = results[0] as List<dynamic>;
      final mData = results[1] as List<dynamic>;
      final tStatusRow = results[2] as Map<String, dynamic>?;
      final freshStatus = tStatusRow?['status']?.toString();
      final catalog = results[3] as SportCatalogEntry?;
      final sportRow = results[4] as Map<String, dynamic>?;
      var tiers = results[5] as List<PricingTier>;
      final evRow = results[6] as Map<String, dynamic>?;
      final eventRules = evRow?['rules']?.toString();

      bool amIIn = false;
      if (_currentUserId != null) {
        amIIn = pData.any((p) => p['user_id'] == _currentUserId);
        if (sportRow != null) {
          _myLevelInThisSport =
              int.tryParse(sportRow['level']?.toString() ?? '1') ?? 1;
        }
        _sportCatalogEntry = catalog;
      }

      if (tiers.isEmpty) {
        final fee = (widget.tournament['entry_fee'] as num?)?.toDouble();
        if (fee != null) {
          tiers = [
            PricingTier(
              id: '',
              eventId: eventId ?? '',
              name: 'Įprasta',
              price: fee,
              displayOrder: 0,
            ),
          ];
        }
      }

      _detailCache[tId] = _TournamentDetailCache(
        participants: pData,
        matches: mData,
        status: freshStatus,
        tiers: tiers,
        eventRules: eventRules,
        at: DateTime.now(),
      );

      if (mounted) {
        setState(() {
          _participants = pData;
          _matches = mData;
          if (freshStatus != null && freshStatus.isNotEmpty) {
            _tournamentStatus = freshStatus;
          }
          _isParticipating = amIIn;
          _pricingTiers = tiers;
          _eventRules = eventRules;
          if (!cacheHit) _rulesAcknowledged = false;
          _isLoading = false;
          _syncTabController();
        });
      }
      debugPrint(
        '[tournament] paint-ready ${sw.elapsedMilliseconds}ms '
        'p=${pData.length} m=${mData.length}',
      );

      // BACKGROUND: auto-confirm / activate / reconcile — NEBLOKUOJA UI
      unawaited(_runBackgroundMaintenance(tId));
    } catch (e, st) {
      debugPrint('[tournament] load ERROR: $e\n$st');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _runBackgroundMaintenance(String tId) async {
    final sw = Stopwatch()..start();
    try {
      await _checkAutoConfirmations(tId);
      await MatchAutoActivateService.processForTournament(tId);
      await TournamentEngine.reconcileBracketAdvances(tId);
      debugPrint(
        '[tournament] bg maintenance ${sw.elapsedMilliseconds}ms',
      );

      // Soft refresh mačų po reconcile
      final mData = await Supabase.instance.client
          .from('matches')
          .select(
            'id, tournament_id, stage, round, match_num, group_name, '
            'player1_id, player2_id, status, score_p1, score_p2, winner_id, '
            'scheduled_time, venue_name, location_name, match_details, '
            'submitted_at, updated_at, submitter_id',
          )
          .eq('tournament_id', tId)
          .order('round', ascending: true)
          .order('group_name', ascending: true)
          .order('match_num', ascending: true)
          .limit(QueryLimits.tournamentMatches);

      if (!mounted) return;
      final cached = _detailCache[tId];
      if (cached != null) {
        _detailCache[tId] = _TournamentDetailCache(
          participants: cached.participants,
          matches: mData,
          status: cached.status,
          tiers: cached.tiers,
          eventRules: cached.eventRules,
          at: DateTime.now(),
        );
      }
      setState(() => _matches = mData);
    } catch (e) {
      debugPrint('[tournament] bg maintenance error: $e');
    }
  }

  Widget _lazyTab(int index, Widget Function() builder) {
    if (!_builtTabs.contains(index)) {
      return const SizedBox.shrink();
    }
    return builder();
  }

  Widget _buildLoadingSkeleton() {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      itemCount: 8,
      itemBuilder: (_, i) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        height: i == 0 ? 120 : 64,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white10),
        ),
      ),
    );
  }

  bool get _hasEventRules => (_eventRules?.trim().isNotEmpty ?? false);

  bool get _canRegister =>
      _hasEventRules && _rulesAcknowledged && !_isParticipating;

  Widget _buildRulesPreview(String rules) {
    if (rules.trim().isEmpty) {
      return const Text(
        'Taisyklės nenurodytos',
        style: TextStyle(color: Colors.redAccent, fontSize: 13),
      );
    }

    final isLong = rules.length > 200;
    final preview = isLong ? '${rules.substring(0, 200)}...' : rules;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          preview,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 13,
            height: 1.4,
          ),
        ),
        if (isLong) ...[
          const SizedBox(height: 8),
          InkWell(
            onTap: () => _showFullRules(rules),
            child: Row(
              children: [
                Icon(
                  LucideIcons.maximize2,
                  color: QortModeColors.competition,
                  size: 14,
                ),
                const SizedBox(width: 6),
                Text(
                  'Skaityti pilnas',
                  style: TextStyle(
                    color: QortModeColors.competition,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  void _showFullRules(String rules) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1A1A1A),
        child: Container(
          padding: const EdgeInsets.all(20),
          constraints: BoxConstraints(
            maxWidth: 500,
            maxHeight: MediaQuery.of(ctx).size.height * 0.8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.fileText,
                    color: QortModeColors.competition,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'TURNYRO TAISYKLĖS',
                    style: GoogleFonts.oswald(
                      color: QortModeColors.competition,
                      fontSize: 18,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white70),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(color: Colors.white24),
              Flexible(
                child: SingleChildScrollView(
                  child: Text(
                    rules,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRulesSection() {
    final rules = _eventRules ?? '';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.fileText,
                color: QortModeColors.competition,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                'TURNYRO TAISYKLĖS',
                style: GoogleFonts.oswald(
                  color: QortModeColors.competition,
                  fontSize: 13,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildRulesPreview(rules),
        ],
      ),
    );
  }

  Widget _buildRegistrationBarButton(int rpValue) {
    final currentPrice = PricingTierService.currentPrice(_pricingTiers);
    final priceSuffix = currentPrice != null && currentPrice > 0
        ? ' UŽ ${currentPrice.toStringAsFixed(0)}€'
        : '';
    final isTeam = TournamentFormatUtils.requiresTeamRegistration(
      widget.tournament,
    );

    if (_isParticipating) {
      final closed = widget.tournament['finished_at'] != null ||
          const {'finished', 'cancelled', 'archived'}
              .contains(_tournamentStatus);
      if (closed || _matches.isNotEmpty) return const SizedBox.shrink();
      return ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          side: const BorderSide(color: Colors.red),
          minimumSize: const Size(double.infinity, 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: _leaveTournament,
        child: Text(
          'IŠEITI IŠ TURNYRO',
          style: GoogleFonts.bebasNeue(
            fontSize: 22,
            color: Colors.red,
            letterSpacing: 1,
          ),
        ),
      );
    }

    final canPress = _canRegister;
    String label;
    if (!_hasEventRules) {
      label = 'TAISYKLĖS NENURODYTOS — REGISTRACIJA NEGALIMA';
    } else if (!_rulesAcknowledged) {
      label = 'PATVIRTINK TAISYKLES, KAD REGISTRUOTUM';
    } else if (isTeam) {
      label = 'REGISTRUOTI KOMANDĄ$priceSuffix ($rpValue RP)';
    } else {
      label = 'REGISTRUOTIS$priceSuffix (Kovoti dėl $rpValue RP)';
    }

    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor:
              canPress ? const Color(0xFFEAB308) : Colors.white12,
          foregroundColor: canPress ? Colors.black : Colors.white38,
          disabledBackgroundColor: Colors.white12,
          disabledForegroundColor: Colors.white38,
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: canPress ? _showDivisionSelection : null,
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontFamily: 'Anton',
            fontSize: 13,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }

  void _shareTournament() {
    final t = widget.tournament;
    final startDate = t['start_date'] != null
        ? DateFormat('yyyy-MM-dd').format(DateTime.parse(t['start_date']))
        : "Nenurodyta";

    final currentPrice = PricingTierService.currentPrice(_pricingTiers);
    final priceLabel = currentPrice != null
        ? currentPrice.toStringAsFixed(0)
        : '${t['entry_fee'] ?? '0'}';

    final text =
        "🔥 Kviečiu dalyvauti turnyre: ${t['name']}!\n"
        "📍 Vieta: ${t['location'] ?? '-'}\n"
        "📅 Data: $startDate\n"
        "💶 Kaina: $priceLabel €\n\n"
        "👉 Parsisiųskite programėlę ir registruokitės!";

    Clipboard.setData(ClipboardData(text: text));

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          "Kvietimas nukopijuotas! Galite įklijuoti jį į SMS, Messenger ar kitur.",
        ),
        backgroundColor: Colors.green,
        duration: Duration(seconds: 4),
      ),
    );
  }

  // --- ATNAUJINTA: Išmanus divizionų pasirinkimas su lygio patikrinimu ---
  void _showDivisionSelection() {
    List<Map<String, dynamic>> divisions = [];

    // Saugus duomenų ištraukimas (tvarkome seną ir naują struktūras)
    if (widget.tournament['divisions'] != null) {
      for (var div in widget.tournament['divisions']) {
        if (div is String) {
          // Seni turnyrai, kur divizionas buvo tik tekstas
          divisions.add({'name': div, 'min_level': 1, 'max_level': 5});
        } else if (div is Map) {
          divisions.add(Map<String, dynamic>.from(div));
        }
      }
    }

    if (divisions.isEmpty) {
      _startRegistration(null);
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E293B),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: Colors.grey[700],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  "PASIRINKITE LYGĮ / KATEGORIJĄ",
                  style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 26,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  "Tavo lygis profilyje: ${SportLevels.nameFor(_sportCatalogEntry, _myLevelInThisSport)}",
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: QortModeColors.competition,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 25),
                ...divisions.map((div) {
                  String name = div['name'] ?? "Kategorija";
                  int minLvl = div['min_level'] ?? 1;
                  int maxLvl = div['max_level'] ?? 5;

                  bool isLevelValid =
                      _myLevelInThisSport >= minLvl &&
                      _myLevelInThisSport <= maxLvl;

                  String errorMsg = "";
                  if (_myLevelInThisSport < minLvl) {
                    errorMsg =
                        "Tavo lygis per žemas šiai kategorijai (Min: ${SportLevels.nameFor(_sportCatalogEntry, minLvl)})";
                  }
                  if (_myLevelInThisSport > maxLvl) {
                    errorMsg =
                        "Tavo lygis per aukštas šiai kategorijai (Max: ${SportLevels.nameFor(_sportCatalogEntry, maxLvl)})";
                  }

                  return Container(
                    margin: const EdgeInsets.only(bottom: 15),
                    padding: const EdgeInsets.all(15),
                    decoration: BoxDecoration(
                      color: QortColors.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isLevelValid
                            ? QortModeColors.competition
                            : Colors.red.withOpacity(0.3),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              name,
                              style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
                              ),
                            ),
                            Text(
                              div['min_level_label'] != null
                                  ? "${div['min_level_label']} – ${div['max_level_label']}"
                                  : SportLevels.rangeLabel(
                                      _sportCatalogEntry,
                                      minLvl,
                                      maxLvl,
                                    ),
                              style: const TextStyle(
                                color: QortColors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (!isLevelValid)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Row(
                              children: [
                                const Icon(
                                  LucideIcons.alertCircle,
                                  color: Colors.red,
                                  size: 14,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    errorMsg,
                                    style: const TextStyle(
                                      color: Colors.red,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: isLevelValid
                                  ? QortModeColors.competition
                                  : Colors.grey[800],
                              foregroundColor: isLevelValid
                                  ? Colors.white
                                  : Colors.grey[500],
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: isLevelValid
                                ? () {
                                    Navigator.pop(context);
                                    _startRegistration(name);
                                  }
                                : null,
                            child: Text(
                              isLevelValid
                                  ? "PASIRINKTI ŠIĄ KATEGORIJĄ"
                                  : "NEATITINKA LYGIO",
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  void _startRegistration(String? selectedDivision) {
    if (TournamentFormatUtils.requiresTeamRegistration(widget.tournament)) {
      _showTeamRegistrationPicker(selectedDivision);
    } else {
      _joinTournamentIndividual(selectedDivision);
    }
  }

  Future<void> _showTeamRegistrationPicker(String? selectedDivision) async {
    if (_currentUserId == null) return;

    setState(() => _isLoading = true);
    List<Team> teams = [];
    try {
      teams = await TournamentRegistrationService.fetchEligibleTeams(
        userId: _currentUserId!,
        tournament: widget.tournament,
      );
    } catch (e) {
      debugPrint("Klaida kraunant komandas: $e");
    }
    if (!mounted) return;
    setState(() => _isLoading = false);

    final minRoster = TournamentFormatUtils.minRosterSize(widget.tournament);
    final formatLabel = widget.tournament['team_format'] ?? '2v2';

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E293B),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  "PASIRINKITE KOMANDĄ / PORĄ",
                  style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 24,
                    letterSpacing: 1,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  "Formatas: $formatLabel • reikia bent $minRoster narių",
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: QortColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 16),
                if (teams.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.orange.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.withOpacity(0.4)),
                    ),
                    child: const Text(
                      "Neturite tinkamos komandos šiam turnyrui. "
                      "Sukurkite komandą su tuo pačiu sportu ir formatu (pvz. 2v2), "
                      "pakvieskite partnerį, tada grįžkite registruotis.",
                      style: TextStyle(color: Colors.orange, fontSize: 13, height: 1.4),
                    ),
                  )
                else
                  ...teams.map((team) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: ListTile(
                        tileColor: QortColors.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: const BorderSide(color: QortColors.border),
                        ),
                        title: Text(
                          team.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Text(
                          "${team.memberCount} nariai • ${team.format ?? '-'}",
                          style: const TextStyle(color: QortColors.textSecondary),
                        ),
                        trailing: const Icon(
                          LucideIcons.chevronRight,
                          color: QortModeColors.competition,
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          _joinTournamentWithTeam(team, selectedDivision);
                        },
                      ),
                    );
                  }),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    final created = await Navigator.push<bool>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CreateTeamScreen(),
                      ),
                    );
                    if (created == true && mounted) {
                      _showTeamRegistrationPicker(selectedDivision);
                    }
                  },
                  icon: const Icon(LucideIcons.plus, color: QortColors.textPrimary),
                  label: const Text("SUKURTI NAUJĄ KOMANDĄ"),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: QortColors.navInactive),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _joinTournamentWithTeam(
    Team team,
    String? selectedDivision,
  ) async {
    if (_currentUserId == null) return;
    setState(() => _isLoading = true);
    try {
      final result = await TournamentRegistrationService.registerTeam(
        tournamentId: widget.tournament['id'].toString(),
        userId: _currentUserId!,
        team: team,
        currentParticipants: _participants,
        tournament: widget.tournament,
        division: selectedDivision,
      );
      if (!mounted) return;
      if (!result.success) {
        _showError(result.errorMessage ?? 'Nepavyko užsiregistruoti');
        setState(() => _isLoading = false);
        return;
      }
      await _onRegistrationSuccess(result);
    } catch (e) {
      _showError("Nepavyko užsiregistruoti: $e");
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _joinTournamentIndividual(String? selectedDivision) async {
    if (_currentUserId == null) return;

    setState(() => _isLoading = true);

    try {
      final client = Supabase.instance.client;
      final profile = await client
          .from('profiles')
          .select('nickname, name, surname')
          .eq('id', _currentUserId!)
          .single();
      String displayName = DisplayNames.formatShort(
        firstName: profile['name']?.toString(),
        lastName: profile['surname']?.toString(),
        nickname: profile['nickname']?.toString(),
        fallback: 'Žaidėjas',
      );

      final result = await TournamentRegistrationService.registerIndividual(
        tournamentId: widget.tournament['id'].toString(),
        userId: _currentUserId!,
        displayName: displayName,
        currentParticipants: _participants,
        tournament: widget.tournament,
        division: selectedDivision,
      );

      if (!mounted) return;
      if (!result.success) {
        _showError(result.errorMessage ?? 'Nepavyko užsiregistruoti');
        setState(() => _isLoading = false);
        return;
      }

      await _onRegistrationSuccess(result);
    } catch (e) {
      _showError("Nepavyko užsiregistruoti: $e");
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _onRegistrationSuccess(TournamentRegistrationResult result) async {
    if (!mounted) return;
    if (result.needsPayment) {
      setState(() => _isLoading = false);
      await _loadAllData();
      if (!mounted) return;
      _showPaymentDialog(result.entryFee, result.tournamentName);
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Sėkmingai užsiregistravai'
          '${result.tournamentName != null ? ': ${result.tournamentName}' : ''}',
        ),
        backgroundColor: Colors.green,
      ),
    );
    await _loadAllData();
  }

  void _showPaymentDialog(num? entryFee, String? tournamentName) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Row(
          children: [
            Icon(LucideIcons.euro, color: Color(0xFFEF9F27)),
            SizedBox(width: 8),
            Text(
              'MOKĖJIMAS',
              style: TextStyle(
                color: Color(0xFFEF9F27),
                fontFamily: 'Anton',
                letterSpacing: 2,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Turnyras: ${tournamentName ?? '—'}',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Text(
                  'Suma: ',
                  style: TextStyle(color: Colors.white70),
                ),
                Text(
                  '${entryFee ?? 0} €',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              'Registracija patvirtinta, bet dar reikia sumokėti.',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFEF9F27).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFFEF9F27).withValues(alpha: 0.3),
                ),
              ),
              child: const Row(
                children: [
                  Icon(LucideIcons.info, color: Color(0xFFEF9F27), size: 14),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Sumokėti galima grynais organizatoriui vietoje',
                      style: TextStyle(color: Color(0xFFEF9F27), fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'Supratau',
              style: TextStyle(color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _leaveTournament() async {
    if (_currentUserId == null) return;
    if (_matches.isNotEmpty) {
      _showError("Turnyras jau prasidėjo, pasitraukti negalima.");
      return;
    }

    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client
          .from('tournament_participants')
          .delete()
          .eq('tournament_id', widget.tournament['id'])
          .eq('user_id', _currentUserId!);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Jūs pasitraukėte iš turnyro."),
            backgroundColor: Colors.orange,
          ),
        );
        _loadAllData();
      }
    } catch (e) {
      _showError("Klaida: $e");
      setState(() => _isLoading = false);
    }
  }

  Future<void> _checkAutoConfirmations(String tId) async {
    try {
      final now = DateTime.now().toUtc();
      final pendingMatches = await Supabase.instance.client
          .from('matches')
          .select()
          .eq('tournament_id', tId)
          .eq('status', 'played_waiting')
          .limit(QueryLimits.autoCompleteMatches);

      for (var m in pendingMatches) {
        final match = Map<String, dynamic>.from(m as Map);
        DateTime? enteredAt;
        if (match['submitted_at'] != null) {
          enteredAt = DateTime.parse(match['submitted_at'].toString()).toUtc();
        } else {
          final details = match['match_details'];
          if (details is Map && details['score_entered_at'] != null) {
            enteredAt =
                DateTime.parse(details['score_entered_at'].toString()).toUtc();
          } else if (match['updated_at'] != null) {
            enteredAt = DateTime.parse(match['updated_at'].toString()).toUtc();
          }
        }
        if (enteredAt == null) continue;

        final diff = now.difference(enteredAt);
        if (diff >= MatchConstants.scoreConfirmationTimeout) {
          await _finalizeMatch(match, MatchConstants.autoConfirmCompletionNote);
        }
      }
    } catch (_) {}
  }

  String _findName(dynamic userId) {
    if (userId == null) return "---";
    final cleanId = userId.toString().trim();
    for (var p in _participants) {
      if (p['user_id'].toString().trim() == cleanId) {
        return p['team_name'] ?? "Be vardo";
      }
    }
    return "Žaidėjas";
  }

  void _showScoreDialog(
    Map<String, dynamic> match, {
    bool isAdminOverride = false,
  }) {
    final p1Name = _findName(match['player1_id']);
    final p2Name = _findName(match['player2_id']);

    List<Map<String, TextEditingController>> sets = [
      {
        'p1': TextEditingController(),
        'p2': TextEditingController(),
        'tb': TextEditingController(),
      },
    ];

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setStateDialog) {
          return QortFormDialog.shell(
            title: Center(
              child: Text(
                isAdminOverride ? "ADMIN KOREGAVIMAS" : "ĮVESTI REZULTATĄ",
                style: GoogleFonts.bebasNeue(fontSize: 24),
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const QortHelpBanner(
                    title: 'Rezultato įvedimas',
                    bullets: QortFormHelpTexts.scoreEntry,
                    accentColor: QortModeColors.competition,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          p1Name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const Text("VS", style: TextStyle(color: QortColors.textSecondary)),
                      Expanded(
                        child: Text(
                          p2Name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  ...List.generate(sets.length, (i) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 20,
                            child: Text(
                              "${i + 1}.",
                              style: const TextStyle(
                                color: QortColors.textSecondary,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          _scoreInputBox(sets[i]['p1']!),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 8),
                            child: Text(
                              ":",
                              style: TextStyle(color: QortColors.textSecondary),
                            ),
                          ),
                          _scoreInputBox(sets[i]['p2']!),
                          const SizedBox(width: 10),
                          _tbInputBox(sets[i]['tb']!),

                          if (i > 0)
                            IconButton(
                              icon: const Icon(
                                LucideIcons.minusCircle,
                                color: Colors.red,
                                size: 18,
                              ),
                              onPressed: () =>
                                  setStateDialog(() => sets.removeAt(i)),
                            )
                          else
                            const SizedBox(width: 48),
                        ],
                      ),
                    );
                  }),

                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: () => setStateDialog(() {
                      sets.add({
                        'p1': TextEditingController(),
                        'p2': TextEditingController(),
                        'tb': TextEditingController(),
                      });
                    }),
                    icon: const Icon(
                      LucideIcons.plus,
                      color: Colors.blue,
                      size: 16,
                    ),
                    label: const Text(
                      "Pridėti",
                      style: TextStyle(color: Colors.blue),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              QortFormDialog.cancelButton(context),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isAdminOverride
                      ? Colors.red
                      : QortModeColors.competition,
                ),
                onPressed: () {
                  int p1SetsWon = 0;
                  int p2SetsWon = 0;
                  List<String> formattedSets = [];

                  for (var s in sets) {
                    String v1 = s['p1']!.text.trim();
                    String v2 = s['p2']!.text.trim();
                    String tb = s['tb']!.text.trim();

                    if (v1.isEmpty && v2.isEmpty) continue;

                    int i1 = int.tryParse(v1) ?? 0;
                    int i2 = int.tryParse(v2) ?? 0;

                    if (i1 > i2) {
                      p1SetsWon++;
                    } else if (i2 > i1)
                      p2SetsWon++;

                    String setString = "$v1:$v2";
                    if (tb.isNotEmpty) {
                      setString += " ($tb)";
                    }
                    formattedSets.add(setString);
                  }

                  String finalScoreStr = formattedSets.join(", ");

                  if (isAdminOverride) {
                    _saveScoreAdmin(match, p1SetsWon, p2SetsWon, finalScoreStr);
                  } else {
                    _submitScoreProposal(
                      match,
                      p1SetsWon,
                      p2SetsWon,
                      finalScoreStr,
                    );
                  }
                  Navigator.pop(context);
                },
                child: Text(
                  isAdminOverride ? "PATVIRTINTI (ADMIN)" : "PATEIKTI",
                  style: const TextStyle(color: QortColors.textPrimary),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _scoreInputBox(TextEditingController ctrl) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: QortColors.border),
      ),
      child: TextField(
        controller: ctrl,
        keyboardType: TextInputType.number,
        textAlign: TextAlign.center,
        style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 18),
        decoration: const InputDecoration(
          border: InputBorder.none,
          contentPadding: EdgeInsets.only(bottom: 12),
        ),
      ),
    );
  }

  Widget _tbInputBox(TextEditingController ctrl) {
    return Container(
      width: 60,
      height: 30,
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(6),
      ),
      child: TextField(
        controller: ctrl,
        keyboardType: TextInputType.text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.orange, fontSize: 12),
        decoration: const InputDecoration(
          border: InputBorder.none,
          hintText: "Papildoma",
          hintStyle: TextStyle(fontSize: 10, color: QortColors.textSecondary),
          contentPadding: EdgeInsets.only(bottom: 14),
        ),
      ),
    );
  }

  Future<void> _submitScoreProposal(
    Map<String, dynamic> match,
    int s1,
    int s2,
    String details,
  ) async {
    try {
      await Supabase.instance.client
          .from('matches')
          .update({
            'score_p1': s1,
            'score_p2': s2,
            'status': 'played_waiting',
            'match_details': {'score_str': details},
            'submitter_id': _currentUserId,
            'submitted_at': DateTime.now().toIso8601String(),
          })
          .eq('id', match['id']);
      _loadAllData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "Rezultatas pateiktas! Laukite varžovo patvirtinimo.",
            ),
            backgroundColor: Colors.blue,
          ),
        );
      }
    } catch (e) {
      _showError(e.toString());
    }
  }

  Future<void> _finalizeMatch(Map<String, dynamic> match, String reason) async {
    try {
      final result = await TournamentEngine.finalizeMatchAndAdvance(
        matchId: match['id'].toString(),
        completionNote: reason,
      );
      if (!mounted) return;
      if (result['success'] != true) {
        _showError(result['message']?.toString() ?? 'Nepavyko baigti mačo');
        return;
      }
      _patchLocalMatch(
        match['id'].toString(),
        winnerId: result['success'] == true ? match['winner_id']?.toString() : null,
      );
      if (result['stage_transition_ready'] == true) {
        await _showTransitionPreviewDialog(
          Map<String, dynamic>.from(result['transition_info'] as Map? ?? {}),
        );
      }
      if (result['tournament_complete'] == true) {
        _showTournamentCompleteDialog();
      }
      unawaited(_loadAllData());
    } catch (e) {
      debugPrint("Klaida finalizuojant: $e");
      _showError(e.toString());
    }
  }

  Future<void> _saveScoreAdmin(
    Map<String, dynamic> match,
    int s1,
    int s2,
    String details,
  ) async {
    try {
      final result = await TournamentEngine.finalizeMatchAndAdvance(
        matchId: match['id'].toString(),
        scoreP1: s1,
        scoreP2: s2,
        completionNote: 'Admin override',
        scoreStr: details,
        adminOverride: true,
      );
      if (!mounted) return;
      if (result['success'] != true) {
        _showError(result['message']?.toString() ?? 'Nepavyko išsaugoti');
        return;
      }
      final winnerId = s1 > s2
          ? match['player1_id']?.toString()
          : (s2 > s1 ? match['player2_id']?.toString() : null);
      _patchLocalMatch(
        match['id'].toString(),
        winnerId: winnerId,
        scoreP1: s1,
        scoreP2: s2,
      );
      if (result['next_stage_outdated'] == true) {
        _showError(
          'Rezultatas pataisytas, bet kitas etapas jau sudarytas pagal senąjį. '
          'Jei pasikeitė patekę dalyviai, perduokite juos iš naujo.',
        );
      }
      if (result['stage_transition_ready'] == true) {
        await _showTransitionPreviewDialog(
          Map<String, dynamic>.from(result['transition_info'] as Map? ?? {}),
        );
      }
      if (result['tournament_complete'] == true) {
        _showTournamentCompleteDialog();
      }
      unawaited(_loadAllData());
    } catch (e) {
      _showError(e.toString());
    }
  }

  void _patchLocalMatch(
    String matchId, {
    String? winnerId,
    int? scoreP1,
    int? scoreP2,
  }) {
    final idx = _matches.indexWhere((m) => m['id']?.toString() == matchId);
    if (idx < 0) return;
    final updated = Map<String, dynamic>.from(_matches[idx] as Map);
    updated['status'] = 'completed';
    if (winnerId != null) updated['winner_id'] = winnerId;
    if (scoreP1 != null) updated['score_p1'] = scoreP1;
    if (scoreP2 != null) updated['score_p2'] = scoreP2;
    setState(() => _matches[idx] = updated);
  }

  void _showTournamentCompleteDialog() {
    setState(() {
      _forceShowResults = true;
      _syncTabController(preferIndex: _resultsTabIndex);
    });
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: Row(
          children: [
            const Icon(LucideIcons.trophy, color: Color(0xFFFFD700), size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'TURNYRAS BAIGTAS!',
                style: GoogleFonts.bebasNeue(
                  color: const Color(0xFFFFD700),
                  fontSize: 22,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ],
        ),
        content: const Text(
          'Visi žaidžiami mačai baigti. Peržiūrėkite rezultatus arba baigkite turnyrą admin panelėje (RP/medaliai).',
          style: TextStyle(color: Colors.white70, fontSize: 13),
          textAlign: TextAlign.center,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'Uždaryti',
              style: TextStyle(color: Colors.white54),
            ),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _tabController.animateTo(_resultsTabIndex);
            },
            icon: const Icon(LucideIcons.trophy, size: 16),
            label: const Text('Rezultatai'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFFD700),
              foregroundColor: Colors.black,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showTransitionPreviewDialog(Map<String, dynamic> info) async {
    final qualified = (info['qualified'] as List?) ?? [];
    final eliminated = (info['eliminated'] as List?) ?? [];
    final stageName = info['stage_name']?.toString() ?? 'Etapas';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Row(
          children: [
            Icon(LucideIcons.gitBranch, color: Color(0xFFEF9F27)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'ETAPAS BAIGTAS',
                style: TextStyle(
                  color: Color(0xFFEF9F27),
                  fontFamily: 'Anton',
                  fontSize: 16,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$stageName baigtas. Peržiūrėk kas keliauja toliau:',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 16),
              Text(
                '→ Į ATKRINTAMĄSIAS (${qualified.length})',
                style: const TextStyle(
                  color: Colors.green,
                  fontFamily: 'Anton',
                  fontSize: 11,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 6),
              ...qualified.map((q) {
                final row = q is Map
                    ? Map<String, dynamic>.from(q)
                    : <String, dynamic>{};
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      const Icon(
                        LucideIcons.checkCircle,
                        color: Colors.green,
                        size: 14,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          row['name']?.toString() ??
                              row['display_name']?.toString() ??
                              '—',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      if (row['group'] != null)
                        Text(
                          row['group'].toString(),
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 10,
                          ),
                        ),
                    ],
                  ),
                );
              }),
              if (eliminated.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  '→ Į PAGUODOS (${eliminated.length})',
                  style: const TextStyle(
                    color: Colors.orange,
                    fontFamily: 'Anton',
                    fontSize: 11,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 6),
                ...eliminated.map((e) {
                  final row = e is Map
                      ? Map<String, dynamic>.from(e)
                      : <String, dynamic>{};
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        const Icon(
                          LucideIcons.arrowRight,
                          color: Colors.orange,
                          size: 14,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            row['name']?.toString() ??
                                row['display_name']?.toString() ??
                                '—',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Vėliau',
              style: TextStyle(color: Colors.white54),
            ),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(LucideIcons.check, size: 16),
            label: const Text('Sudėlioti poras'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF9F27),
              foregroundColor: Colors.black,
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final tournamentId =
        info['tournament_id']?.toString() ?? widget.tournament['id'].toString();
    final stageId = info['stage_id']?.toString();
    if (stageId == null) {
      _showError('Trūksta stage_id');
      return;
    }

    try {
      final waiting = await TournamentEngine.transitionToPlayoffs(
        tournamentId,
        stageId,
        qualified,
        eliminated,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            waiting.isEmpty
                ? 'Poros sudėliotos! Playoff / paguoda paruošta.'
                : 'Dalyviai perduoti. Poros bus sudarytos, kai dalyvius '
                    'perduos ir: ${waiting.join(', ')}.',
          ),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      _showError('Klaida sudėliojant poras: $e');
    }
  }

  void _showError(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(msg), backgroundColor: Colors.red));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rpValue = (() {
      final stored =
          int.tryParse(widget.tournament['rp_value']?.toString() ?? '0') ?? 0;
      if (stored > 0) return stored;
      return RpCalculator.recommendedPool(
        int.tryParse(widget.tournament['max_participants']?.toString() ?? '') ??
            16,
      );
    })();
    final palette = context.qortPalette;

    bool isLadder = widget.tournament['format'] == "Ladder (Piramidė)";
    String schedulingType = "Tik Žaidėjai (Patys tariasi)";

    if (_stages.isNotEmpty) {
      if (_stages[0]['format'] == "Ladder (Piramidė)") {
        isLadder = true;
      }
      if (_stages[0]['scheduling_type'] != null) {
        schedulingType = _stages[0]['scheduling_type'];
      }
    }

    // Perėjus į kitą etapą rodomas jo medis.
    if (_matches.any((m) => m['stage'] != 'ladder')) isLadder = false;

    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: palette.surface,
        flexibleSpace: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                palette.surfaceElevated,
                Color.lerp(
                  palette.surface,
                  QortModeColors.competition,
                  0.1,
                )!,
                palette.background,
              ],
            ),
          ),
        ),
        leading: IconButton(
          icon: Icon(LucideIcons.arrowLeft, color: palette.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          (widget.tournament['name'] ?? "TURNYRAS").toString().toUpperCase(),
          style: GoogleFonts.inter(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: palette.textPrimary,
            letterSpacing: 0.4,
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(LucideIcons.share2, color: palette.textPrimary),
            tooltip: "Dalintis",
            onPressed: _shareTournament,
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: QortModeColors.competition,
          labelColor: palette.textPrimary,
          unselectedLabelColor: palette.textSecondary,
          isScrollable: true,
          labelStyle: GoogleFonts.inter(
            fontWeight: FontWeight.w600,
            fontSize: 12,
            letterSpacing: 0.5,
          ),
          tabs: [
            const Tab(text: "INFO"),
            const Tab(text: "LENTELĖ"),
            isLadder ? const Tab(text: "PIRAMIDĖ") : const Tab(text: "MEDIS"),
            const Tab(text: "MAČAI"),
            const Tab(text: "DALYVIAI"),
            if (_showResultsTab) const Tab(text: "REZULTATAI"),
            const Tab(icon: Icon(LucideIcons.messageCircle, size: 18)),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          decoration: const BoxDecoration(
            color: QortColors.surface,
            border: Border(top: BorderSide(color: QortColors.border)),
          ),
          child: _isLoading
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: SizedBox(
                    height: 50,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!_isParticipating) ...[
                        InkWell(
                          onTap: () => setState(
                            () => _rulesAcknowledged = !_rulesAcknowledged,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                Icon(
                                  _rulesAcknowledged
                                      ? Icons.check_box
                                      : Icons.check_box_outline_blank,
                                  color: _rulesAcknowledged
                                      ? const Color(0xFFEAB308)
                                      : Colors.white54,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                const Expanded(
                                  child: Text(
                                    'Susipažinau su turnyro taisyklėmis',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      _buildRegistrationBarButton(rpValue),
                    ],
                  ),
                ),
        ),
      ),
      body: _isLoading
          ? _buildLoadingSkeleton()
          : TabBarView(
              physics: const NeverScrollableScrollPhysics(),
              controller: _tabController,
              children: [
                _lazyTab(0, _buildInfoTab),
                _lazyTab(
                  1,
                  () => StandingsTab(
                    tournamentId: widget.tournament['id'].toString(),
                    stages: _stages,
                  ),
                ),
                _lazyTab(
                  2,
                  () => isLadder
                      ? LadderTab(
                          tournamentId: widget.tournament['id'].toString(),
                          currentUserId: _currentUserId,
                        )
                      : TournamentBracketView(
                          matches: _matches,
                          participants: _participants,
                          stages: _stages,
                        ),
                ),
                _lazyTab(
                  3,
                  () => ScheduleTab(
                    matches: _matches,
                    participants: _participants,
                    stages: _stages,
                    currentUserId: _currentUserId,
                    isAdmin: _isAdmin,
                    venueType: widget.tournament['venue_type'] ?? "Aikštelė",
                    schedulingType: schedulingType,
                    onEnterScore: (m) =>
                        _showScoreDialog(m, isAdminOverride: _isAdmin),
                    onConfirmScore: (m) => _finalizeMatch(m, "Confirmed"),
                    onDisputeScore: (m) async {
                      final myId = _currentUserId;
                      if (myId == null) return;

                      final oppId = m['player1_id'] == myId
                          ? m['player2_id']
                          : m['player1_id'];
                      final reason = await showMatchDisputeDialog(
                        context,
                        opponentName: _findName(oppId),
                      );
                      if (reason == null || !mounted) return;

                      try {
                        await MatchDisputeService.submitDispute(
                          matchId: m['id'].toString(),
                          reason: reason,
                          submittedByUserId: myId,
                        );
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content:
                                  Text('Skundas išsiųstas organizatoriui'),
                              backgroundColor: Colors.orange,
                            ),
                          );
                        }
                        _loadAllData();
                      } catch (e) {
                        _showError('Nepavyko pateikti skundo: $e');
                      }
                    },
                    onMatchesActivated: _loadAllData,
                  ),
                ),
                _lazyTab(4, _buildParticipantsTab),
                if (_showResultsTab)
                  _lazyTab(
                    5,
                    () => ResultsTab(
                      tournamentId: widget.tournament['id'].toString(),
                      tournamentName:
                          widget.tournament['name']?.toString() ?? 'Turnyras',
                      sport: widget.tournament['sport']?.toString() ?? '',
                    ),
                  ),
                _lazyTab(
                  _showResultsTab ? 6 : 5,
                  () => TournamentChatTab(
                    tournamentId: widget.tournament['id'].toString(),
                    isAdmin: _isAdmin,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildInfoTab() {
    final t = widget.tournament;

    String startDate = "Nenurodyta";
    String endDate = "Nenurodyta";
    try {
      if (t['start_date'] != null) {
        startDate = DateFormat('yyyy-MM-dd').format(
          DateTime.parse(t['start_date']),
        );
      }
      if (t['end_date'] != null) {
        endDate = DateFormat('yyyy-MM-dd').format(
          DateTime.parse(t['end_date']),
        );
      }
    } catch (_) {}

    final bool hasOrganizerOrSponsor =
        (t['organizer']?.toString().isNotEmpty == true) ||
        (t['sponsor']?.toString().isNotEmpty == true);

    final coverUrl = t['image_url']?.toString();

    return SingleChildScrollView(
      padding: const EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: 100,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (coverUrl != null && coverUrl.isNotEmpty) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: CachedNetworkImage(
                  imageUrl: coverUrl,
                  fit: BoxFit.cover,
                ),
              ),
            ),
            StockImageAttribution(data: t),
            const SizedBox(height: 20),
          ] else if (StockImageAttribution.shouldShow(t)) ...[
            StockImageAttribution(data: t),
            const SizedBox(height: 12),
          ],
          Container(
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              color: QortColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: const Border(
                top: BorderSide(color: QortColors.border),
                right: BorderSide(color: QortColors.border),
                bottom: BorderSide(color: QortColors.border),
                left: BorderSide(color: QortColors.border),
              ),
            ),
            child: Column(
              children: [
                _infoRow(LucideIcons.calendar, "Pradžia", startDate),
                const Divider(color: QortColors.border, height: 20),
                _infoRow(LucideIcons.flag, "Pabaiga", endDate),
                const Divider(color: QortColors.border, height: 20),
                _infoRow(
                  LucideIcons.mapPin,
                  "Vieta",
                  t['location'] ?? "Nenurodyta",
                ),
                const Divider(color: QortColors.border, height: 20),
                _infoRowWidget(
                  LucideIcons.euro,
                  "Dalyvio mokestis",
                  _pricingTiers.isEmpty
                      ? Text(
                          t['entry_fee'] != null && t['entry_fee'] > 0
                              ? "${t['entry_fee']} €"
                              : "Nemokama",
                          style: const TextStyle(
                            color: QortColors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        )
                      : PricingTierDisplay(
                          tiers: _pricingTiers,
                          onDarkBackground: false,
                        ),
                ),
                const Divider(color: QortColors.border, height: 20),
                if (t['team_format'] != null)
                  ...[
                    _infoRow(
                      LucideIcons.layoutGrid,
                      "Formatas",
                      t['team_format']?.toString() ?? '1v1',
                    ),
                    const Divider(color: QortColors.border, height: 20),
                  ],
                _infoRow(
                  LucideIcons.users,
                  TournamentFormatUtils.requiresTeamRegistration(t)
                      ? "Komandų / porų"
                      : "Dalyvių skaičius",
                  "${TournamentRegistrationService.countOccupiedSlots(_participants, t)} / ${t['max_participants'] ?? '-'}",
                ),
              ],
            ),
          ),

          const SizedBox(height: 30),

          if (hasOrganizerOrSponsor) ...[
            Text(
              "ORGANIZATORIUS IR RĖMĖJAI",
              style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: QortColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: QortColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (t['organizer']?.toString().isNotEmpty == true)
                    Row(
                      children: [
                        const Icon(
                          LucideIcons.building,
                          color: QortColors.textSecondary,
                          size: 16,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          "Organizuoja: ",
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 13,
                          ),
                        ),
                        Text(
                          "${t['organizer']}",
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),

                  if (t['organizer']?.toString().isNotEmpty == true &&
                      t['sponsor']?.toString().isNotEmpty == true)
                    const SizedBox(height: 10),

                  if (t['sponsor']?.toString().isNotEmpty == true)
                    Row(
                      children: [
                        const Icon(
                          LucideIcons.briefcase,
                          color: QortColors.textSecondary,
                          size: 16,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          "Pagrindinis Rėmėjas: ",
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 13,
                          ),
                        ),
                        Text(
                          "${t['sponsor']}",
                          style: const TextStyle(
                            color: QortModeColors.competition,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),

                  if (t['sponsor_image_url']?.toString().isNotEmpty ==
                      true) ...[
                    const SizedBox(height: 15),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        t['sponsor_image_url'],
                        width: double.infinity,
                        height: 120,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) =>
                            const SizedBox(),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 30),
          ],

          if (_stages.isNotEmpty) ...[
            Text(
              "TURNYRO ETAPAI",
              style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 10),
            ..._stages.asMap().entries.map((entry) {
              int idx = entry.key;
              Map<String, dynamic> stage = entry.value;

              Color accentColor = QortModeColors.competition;
              if (stage['format'].toString().contains('Atkrintamosios') ||
                  stage['format'].toString().contains('Elimination')) {
                accentColor = Colors.orangeAccent;
              }

              return ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: QortColors.surface,
                    border: Border.all(color: QortColors.border),
                  ),
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(width: 4, color: accentColor),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(15),
                            child: Row(
                              children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: accentColor.withValues(alpha: 0.2),
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: Text(
                          "${idx + 1}",
                          style: GoogleFonts.bebasNeue(
                            color: accentColor,
                            fontSize: 20,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (stage['name'] ?? 'Etapas')
                                .toString()
                                .toUpperCase(),
                            style: TextStyle(
                              color: accentColor,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            "${stage['format']}",
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                        ],
                      ),
                    ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
            const SizedBox(height: 30),
          ],

          if (t['prize_pool']?.toString().isNotEmpty == true ||
              t['prizes_info']?.toString().isNotEmpty == true) ...[
            Text(
              "PRIZINIS FONDAS IR DOVANOS",
              style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: QortColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: QortColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (t['prize_pool']?.toString().isNotEmpty == true) ...[
                    Text(
                      "Prizinis fondas:",
                      style: TextStyle(color: Colors.grey[400], fontSize: 12),
                    ),
                    Text(
                      "${t['prize_pool']}",
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (t['prizes_info']?.toString().isNotEmpty == true) ...[
                    Text(
                      "Papildoma informacija:",
                      style: TextStyle(color: Colors.grey[400], fontSize: 12),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      "${t['prizes_info']}",
                      style: const TextStyle(
                        color: QortColors.textSecondary,
                        height: 1.5,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 30),
          ],

          Text(
            "APRAŠYMAS",
            style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 22,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            t['description']?.toString().isNotEmpty == true
                ? t['description']
                : "Organizatorius nepateikė aprašymo.",
            style: const TextStyle(color: QortColors.textSecondary, height: 1.5),
          ),

          const SizedBox(height: 16),
          _buildRulesSection(),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, color: QortModeColors.competition, size: 20),
        const SizedBox(width: 15),
        Text(label, style: const TextStyle(color: QortColors.textSecondary, fontSize: 14)),
        const Spacer(),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _infoRowWidget(IconData icon, String label, Widget value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: QortModeColors.competition, size: 20),
            const SizedBox(width: 15),
            Text(
              label,
              style: const TextStyle(
                color: QortColors.textSecondary,
                fontSize: 14,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 35),
          child: value,
        ),
      ],
    );
  }

  Widget _buildParticipantsTab() {
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: _participants.length,
      separatorBuilder: (_, __) => const Divider(color: QortColors.border),
      itemBuilder: (context, index) {
        final p = _participants[index];
        final division = p['division'];

        return ListTile(
          leading: Text(
            "#${index + 1}",
            style: const TextStyle(color: QortColors.textSecondary),
          ),
          title: Text(
            p['team_name'] ?? "-",
            style: const TextStyle(color: QortColors.textPrimary),
          ),
          trailing: division != null
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: QortModeColors.competition.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: QortModeColors.competition),
                  ),
                  child: Text(
                    division,
                    style: const TextStyle(
                      color: QortModeColors.competition,
                      fontSize: 12,
                    ),
                  ),
                )
              : null,
        );
      },
    );
  }
}

class _TournamentDetailCache {
  final List<dynamic> participants;
  final List<dynamic> matches;
  final String? status;
  final List<PricingTier> tiers;
  final String? eventRules;
  final DateTime at;

  _TournamentDetailCache({
    required this.participants,
    required this.matches,
    required this.status,
    required this.tiers,
    required this.eventRules,
    required this.at,
  });
}
