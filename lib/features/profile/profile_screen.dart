import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants/app_shell_layout.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/widgets/qort_ambient_background.dart';
import '../../core/theme/qort_theme.dart';
import '../../core/models/sport_catalog_entry.dart';
import '../../core/services/sports_catalog_service.dart';
import '../../core/services/achievement_service.dart';
import '../../core/services/user_profile_loader.dart';
import '../../core/services/user_stats_service.dart';
import '../../core/utils/sport_levels.dart';
import '../../core/utils/sport_icons.dart';
import 'user_model.dart';
import 'achievements_screen.dart';
import 'edit_profile_screen.dart';
import 'settings_screen.dart';
import 'status_avatar.dart';
import 'my_results_screen.dart';
import 'insights_screen.dart';
import 'points_chart_screen.dart';
import '../teams/my_teams_screen.dart';
import 'my_tournaments_screen.dart';
import '../blitz/blitz_history_screen.dart';
import '../admin/admin_dashboard_screen.dart';
import '../admin/partner_codes_screen.dart';
import '../leaderboard/leaderboard_screen.dart';

class ProfileScreen extends StatefulWidget {
  final UserProfile user;
  final Function(UserProfile) onUserUpdate;
  final AppMode currentMode;

  const ProfileScreen({
    super.key,
    required this.user,
    required this.onUserUpdate,
    this.currentMode = AppMode.competition,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _isUploading = false;
  bool _isSuperAdmin = false;
  String _selectedSportName = "";
  Map<String, SportCatalogEntry> _catalogBySport = {};
  Map<String, int> _sportWinRates = {};
  bool _loadingWinRates = false;

  /// 'country' | 'city'
  String _scope = 'country';
  Map<String, Map<String, dynamic>> _positions = {};

  int _winStreak = 0;
  String? _streakSport;
  List<Map<String, dynamic>> _activeBadges = [];

  @override
  void initState() {
    super.initState();
    _checkSelectedSport();
    _loadSportCatalog();
    _loadIsSuperAdmin();
    _loadAllWinRates();
    _loadPositions();
    _loadStreakAndBadges();
    _checkNewAchievements();
  }

  Future<void> _loadStreakAndBadges() async {
    try {
      if (_selectedSportName.isNotEmpty) {
        final streak = await AchievementService.getWinStreakForSport(
          widget.user.id,
          _selectedSportName,
        );
        if (mounted) {
          setState(() {
            _winStreak = streak;
            _streakSport = _selectedSportName;
          });
        }
      } else if (mounted) {
        setState(() {
          _winStreak = 0;
          _streakSport = null;
        });
      }

      final badges =
          await AchievementService.getActiveBadges(widget.user.id);
      if (mounted) setState(() => _activeBadges = badges);
    } catch (e) {
      debugPrint('Klaida kraunant streak/badges: $e');
    }
  }

  Future<void> _checkNewAchievements() async {
    try {
      final newAchievements =
          await AchievementService.checkAndUnlock(widget.user.id);
      if (!mounted || newAchievements.isEmpty) return;

      for (final _ in newAchievements) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                Icon(LucideIcons.award, color: Color(0xFFFFD700)),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Naujas apdovanojimas!',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            backgroundColor: Colors.black,
            duration: Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      debugPrint('Klaida tikrinant achievements: $e');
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

  Future<void> _loadSportCatalog() async {
    try {
      final all = await SportsCatalogService.fetchActive();
      if (!mounted) return;
      setState(() {
        _catalogBySport = {for (final e in all) e.name: e};
      });
    } catch (e) {
      debugPrint("Klaida kraunant sportų katalogą: $e");
    }
  }

  @override
  void didUpdateWidget(ProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _checkSelectedSport();
  }

  void _checkSelectedSport() {
    if (widget.user.sportsList.isNotEmpty) {
      bool hasSelected = widget.user.sportsList.any(
        (s) => s.name == _selectedSportName,
      );
      if (!hasSelected) {
        _selectedSportName = widget.user.sportsList.first.name;
      }
    } else {
      _selectedSportName = "";
    }
  }

  Future<void> _refreshProfile() async {
    try {
      final profile = await UserProfileLoader.loadById(widget.user.id);
      if (mounted && profile != null) {
        widget.onUserUpdate(profile);
        setState(_checkSelectedSport);
      }
      await _loadAllWinRates();
      await _loadPositions();
      await _loadStreakAndBadges();
      await _checkNewAchievements();
    } catch (e) {
      debugPrint("Klaida atnaujinant profilį: $e");
    }
  }

  Future<void> _loadPositions() async {
    final client = Supabase.instance.client;
    final sport = _selectedSportName.isNotEmpty ? _selectedSportName : null;
    final myCity = widget.user.city;
    final scopeValue = _scope == 'city' && myCity.isNotEmpty ? myCity : 'Lietuva';

    Future<Map<String, dynamic>> fetchPos({
      required String metric,
      String? sportArg,
    }) async {
      try {
        final pos = await client.rpc('get_user_position', params: {
          'p_user_id': widget.user.id,
          'p_metric_type': metric,
          'p_sport': sportArg,
          'p_scope': _scope == 'city' && myCity.isNotEmpty ? 'city' : 'country',
          'p_scope_value': scopeValue,
        });
        final change = await client.rpc('get_position_change', params: {
          'p_user_id': widget.user.id,
          'p_metric_type': metric,
          'p_sport': sportArg,
          'p_scope': _scope == 'city' && myCity.isNotEmpty ? 'city' : 'country',
          'p_scope_value': scopeValue,
        });
        final posMap = pos is Map
            ? Map<String, dynamic>.from(pos)
            : <String, dynamic>{};
        final changeMap = change is Map
            ? Map<String, dynamic>.from(change)
            : <String, dynamic>{};
        return {
          ...posMap,
          'change': (changeMap['change'] as num?)?.toInt() ?? 0,
        };
      } catch (e) {
        debugPrint('[positions] $metric failed: $e');
        return {'position': null, 'total': 0, 'value': 0, 'change': 0};
      }
    }

    final results = await Future.wait([
      fetchPos(metric: 'rp', sportArg: sport),
      fetchPos(metric: 'xp'),
      fetchPos(metric: 'bp', sportArg: sport),
    ]);

    if (!mounted) return;
    setState(() {
      _positions = {
        'rp': results[0],
        'xp': results[1],
        'bp': results[2],
      };
    });
  }

  /// Win rate per sportą — ta pati unifikuota logika kaip Insights / Mano rezultatai
  /// (Blitz individual + team via winner_team_id, sport iš blitz_lobbies).
  Future<void> _loadAllWinRates() async {
    setState(() => _loadingWinRates = true);

    try {
      UserStatsService.invalidateCache();
      final allMatches =
          await UserStatsService.getAllUserMatches(widget.user.id);

      final perSport = <String, Map<String, int>>{};

      for (final m in allMatches) {
        final sport = m.sport;
        if (sport == null || sport.isEmpty) continue;
        if (m.isBye) continue;

        perSport.putIfAbsent(sport, () => {'wins': 0, 'losses': 0});
        if (m.iWon) {
          perSport[sport]!['wins'] = perSport[sport]!['wins']! + 1;
        } else {
          perSport[sport]!['losses'] = perSport[sport]!['losses']! + 1;
        }
      }

      final rates = <String, int>{};
      for (final entry in perSport.entries) {
        final wins = entry.value['wins']!;
        final losses = entry.value['losses']!;
        final total = wins + losses;
        final rate = total > 0 ? ((wins / total) * 100).round() : 0;
        rates[entry.key] = rate;
        debugPrint(
          '[winRate] sport=${entry.key} matches=$total W=$wins L=$losses rate=$rate%',
        );
      }

      if (mounted) {
        setState(() {
          _sportWinRates = rates;
          _loadingWinRates = false;
        });
      }
    } catch (e) {
      debugPrint('Load win rates failed: $e');
      if (mounted) setState(() => _loadingWinRates = false);
    }
  }

  int _getSportWinRate(String sportName) {
    if (sportName.isEmpty) return 0;
    return _sportWinRates[sportName] ?? 0;
  }

  SportDetails? get _currentSport {
    if (widget.user.sportsList.isEmpty) return null;
    return widget.user.sportsList.firstWhere(
      (s) => s.name == _selectedSportName,
      orElse: () => widget.user.sportsList.first,
    );
  }

  Future<void> _uploadImage() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 800,
    );
    if (image == null) return;

    setState(() => _isUploading = true);
    try {
      final bytes = await image.readAsBytes();
      final ext = image.name.split('.').last;
      final fileName =
          '${widget.user.id}_${DateTime.now().millisecondsSinceEpoch}.$ext';

      await Supabase.instance.client.storage
          .from('avatars')
          .uploadBinary(fileName, bytes);
      final url = Supabase.instance.client.storage
          .from('avatars')
          .getPublicUrl(fileName);

      await Supabase.instance.client
          .from('profiles')
          .update({'photo_url': url})
          .eq('id', widget.user.id);
      widget.onUserUpdate(widget.user.copyWith(photoUrl: url));
    } catch (e) {
      debugPrint("Klaida įkeliant nuotrauką: $e");
    } finally {
      setState(() => _isUploading = false);
    }
  }

  SportCatalogEntry? _entryForSport(String? sportName) {
    if (sportName == null || sportName.isEmpty) return null;
    return _catalogBySport[sportName];
  }

  String _getLevelName(String sportName, int level) {
    return SportLevels.nameFor(_entryForSport(sportName), level).toUpperCase();
  }

  // =======================================================
  // MATEMATINĖ LOGIKA (Pasaulinio lygio RP)
  // =======================================================

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final sport = _currentSport;

    // EINAMASIS = official_rp (SportDetails.rp) — tas pats šaltinis kaip Leaderboard
    final int officialRp = sport?.rp ?? 0;

    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(
        backgroundColor: p.surface,
        elevation: 0,
        iconTheme: IconThemeData(color: p.textPrimary),
        actions: [
          if (_isSuperAdmin)
            IconButton(
              icon: const Icon(LucideIcons.shieldAlert, color: Colors.redAccent),
              tooltip: 'Super Admin skydelis',
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const AdminDashboardScreen(),
                  ),
                );
              },
            ),
          IconButton(
            icon: const Icon(LucideIcons.settings, color: QortColors.textSecondary),
            onPressed: () async {
              final result = await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => SettingsScreen(user: widget.user),
                ),
              );
              if (result == true) {
                SportsCatalogService.invalidateCache();
                _loadSportCatalog();
                _refreshProfile();
              }
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          QortAmbientBackground(palette: p),
          SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.only(
          bottom: AppShellLayout.scrollBottomPadding(context),
        ),
        child: Column(
          children: [
            Center(
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  GestureDetector(
                    onTap: _uploadImage,
                    child: _isUploading
                        ? const CircleAvatar(
                            radius: 50,
                            backgroundColor: QortColors.border,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : StatusAvatar(
                            imageUrl: widget.user.photoUrl,
                            displayName: widget.user.displayName,
                            radius: 50,
                            xp: widget.user.xp,
                            // Sport-specific streak drives fire glow;
                            // count badge is drawn separately below.
                            winStreak: _winStreak,
                            isVerified: true,
                          ),
                  ),
                  if (_winStreak >= 3)
                    Positioned(
                      top: -8,
                      right: -8,
                      child: Tooltip(
                        message: _streakSport != null
                            ? '$_winStreak W iš eilės · $_streakSport'
                            : '$_winStreak W iš eilės',
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orange,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.black, width: 2),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.orange.withValues(alpha: 0.6),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                LucideIcons.flame,
                                color: Colors.white,
                                size: 14,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '$_winStreak',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ..._buildAchievementBadgeStack(),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: const BoxDecoration(
                        color: Color(0xFF3B82F6),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        LucideIcons.camera,
                        color: Colors.white,
                        size: 16,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 15),
            Text(
              widget.user.displayName,
              style: const TextStyle(
                color: QortColors.textPrimary,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
              ),
            ),
            if (widget.user.city.isNotEmpty)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(LucideIcons.mapPin, color: QortColors.textSecondary, size: 14),
                  const SizedBox(width: 5),
                  Text(
                    widget.user.city,
                    style: const TextStyle(
                      color: QortColors.textSecondary,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),

            const SizedBox(height: 20),

            // --- 3 TAŠKŲ KORTELĖS: EINAMASIS / XP / BP ---
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: _buildPointsCard(
                      'EINAMASIS',
                      officialRp.toString(),
                      const Color(0xFFEAB308),
                      position: _positions['rp'],
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PointsChartScreen(
                            userId: widget.user.id,
                            type: 'rp_current',
                            sport: sport?.name,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildPointsCard(
                      'XP',
                      widget.user.xp.toString(),
                      const Color(0xFFEF9F27),
                      position: _positions['xp'],
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PointsChartScreen(
                            userId: widget.user.id,
                            type: 'xp',
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildPointsCard(
                      'BP',
                      ((_positions['bp']?['value'] as num?)?.toInt() ??
                              (sport == null
                                  ? widget.user.blitzPoints
                                  : 0))
                          .toString(),
                      const Color(0xFFD946EF),
                      position: _positions['bp'],
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PointsChartScreen(
                            userId: widget.user.id,
                            type: 'bp',
                            sport: sport?.name,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),
            _buildScopeToggle(),
            const SizedBox(height: 16),

            if (widget.user.sportsList.isNotEmpty)
              SizedBox(
                height: 45,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: widget.user.sportsList.length,
                  itemBuilder: (context, index) {
                    final s = widget.user.sportsList[index];
                    final isSel = s.name == _selectedSportName;
                    return GestureDetector(
                      onTap: () {
                        setState(() => _selectedSportName = s.name);
                        _loadPositions();
                        _loadStreakAndBadges();
                      },
                      child: Container(
                        margin: const EdgeInsets.only(right: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: isSel ? QortColors.primary : QortColors.surface,
                          borderRadius: BorderRadius.circular(25),
                          border: Border.all(
                            color: isSel ? QortColors.primary : QortColors.border,
                          ),
                          boxShadow: isSel
                              ? null
                              : [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.04),
                                    blurRadius: 4,
                                    offset: const Offset(0, 1),
                                  ),
                                ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SportIcons.icon(
                              s.name,
                              size: 16,
                              color: isSel ? Colors.white : QortColors.primary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              s.name.toUpperCase(),
                              style: TextStyle(
                                color: isSel
                                    ? Colors.white
                                    : QortColors.textPrimary,
                                fontWeight: FontWeight.w600,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),

            if (sport != null) ...[
              const SizedBox(height: 25),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: QortColors.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: QortColors.border),
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _getLevelName(sport.name, sport.level),
                                style: GoogleFonts.bebasNeue(
                                  color: const Color(0xFFEAB308),
                                  fontSize: 28,
                                ),
                              ),
                              Row(
                                children: [
                                  SportIcons.icon(
                                    sport.name,
                                    size: 16,
                                    color: QortColors.primary,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    sport.name,
                                    style: const TextStyle(
                                      color: QortColors.textSecondary,
                                      fontSize: 13,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 15,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: QortColors.primaryLight,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: QortColors.border),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  "WIN RATE",
                                  style: GoogleFonts.oswald(
                                    color: QortColors.textSecondary,
                                    fontSize: 10,
                                  ),
                                ),
                                Text(
                                  _loadingWinRates
                                      ? '...'
                                      : '${_getSportWinRate(_selectedSportName)}%',
                                  style: const TextStyle(
                                    color: QortColors.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 18,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      if (_isSuperAdmin) ...[
                        _buildSuperAdminSection(context),
                        const SizedBox(height: 20),
                      ],
                      _buildProfileZoneSection(context),
                    ],
                  ),
                ),
              ),
            ],

            const SizedBox(height: 24),
          ],
        ),
          ),
        ],
      ),
    );
  }

  Widget _buildScopeToggle() {
    final myCity = widget.user.city;
    final hasCity = myCity.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(LucideIcons.mapPin, color: QortColors.textSecondary, size: 12),
          const SizedBox(width: 6),
          const Text(
            'Palyginti:',
            style: TextStyle(color: QortColors.textSecondary, fontSize: 11),
          ),
          const SizedBox(width: 8),
          if (hasCity) ...[
            _scopeChip(myCity, 'city'),
            const SizedBox(width: 4),
          ],
          _scopeChip('Lietuva', 'country'),
        ],
      ),
    );
  }

  Widget _scopeChip(String label, String scopeId) {
    final selected = _scope == scopeId;
    return InkWell(
      onTap: () {
        setState(() => _scope = scopeId);
        _loadPositions();
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFEF9F27).withValues(alpha: 0.3)
              : QortColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? const Color(0xFFEF9F27) : QortColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? const Color(0xFFEF9F27) : QortColors.textSecondary,
            fontSize: 10,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  // KORTELĖS
  Widget _buildPointsCard(
    String title,
    String value,
    Color color, {
    VoidCallback? onTap,
    Map<String, dynamic>? position,
  }) {
    final pos = (position?['position'] as num?)?.toInt();
    final total = (position?['total'] as num?)?.toInt();
    final change = (position?['change'] as num?)?.toInt() ?? 0;
    final numericValue = int.tryParse(value) ?? 0;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            color: QortColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.35)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            children: [
              Text(
                title,
                style: TextStyle(
                  color: color,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.0,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(
                  color: QortColors.textPrimary,
                  fontSize: 22,
                  fontFamily: 'Anton',
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              if (pos != null && total != null && total > 0)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '#$pos',
                      style: TextStyle(
                        color: color,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Text(
                      'iš $total',
                      style: const TextStyle(
                        color: QortColors.textSecondary,
                        fontSize: 9,
                      ),
                    ),
                    if (change != 0) ...[
                      const SizedBox(width: 4),
                      Icon(
                        change > 0
                            ? LucideIcons.trendingUp
                            : LucideIcons.trendingDown,
                        color: change > 0 ? Colors.green : Colors.red,
                        size: 10,
                      ),
                      Text(
                        '${change.abs()}',
                        style: TextStyle(
                          color: change > 0 ? Colors.green : Colors.red,
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ],
                )
              else if (title == 'BP' && numericValue == 0)
                const Text(
                  'nėra istorijos',
                  style: TextStyle(
                    color: QortColors.textSecondary,
                    fontSize: 8,
                    fontStyle: FontStyle.italic,
                  ),
                )
              else
                const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSuperAdminSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'SUPER ADMIN',
          style: QortTheme.sectionTitle(context.qortPalette).copyWith(
            color: const Color(0xFFEAB308),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: QortColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: QortColors.border),
          ),
          child: Column(
            children: [
              ListTile(
                leading: const Icon(
                  LucideIcons.key,
                  color: Color(0xFFEAB308),
                ),
                title: const Text(
                  'Partnerių kodai',
                  style: TextStyle(
                    color: QortColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: const Text(
                  'Generuoti kodus organizatoriams',
                  style: TextStyle(
                    color: QortColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                trailing: const Icon(
                  LucideIcons.chevronRight,
                  color: QortColors.textSecondary,
                  size: 18,
                ),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const PartnerCodesScreen(),
                  ),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 56),
              ListTile(
                leading: const Icon(
                  LucideIcons.shieldAlert,
                  color: Colors.redAccent,
                ),
                title: const Text(
                  'Admin skydelis',
                  style: TextStyle(
                    color: QortColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: const Text(
                  'Paraiškos, turnyrai, statusai',
                  style: TextStyle(
                    color: QortColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                trailing: const Icon(
                  LucideIcons.chevronRight,
                  color: QortColors.textSecondary,
                  size: 18,
                ),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const AdminDashboardScreen(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Kompaktiškos nuorodos — ne konkuruoja su apatiniu meniu.
  Widget _buildProfileZoneSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'MANO ZONA',
          style: QortTheme.sectionTitle(context.qortPalette),
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: QortColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: QortColors.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            children: [
              _profileZoneRow(
                context,
                icon: LucideIcons.zap,
                iconColor: const Color(0xFFD946EF),
                title: 'Mano Blitz',
                subtitle: 'Istorija, statistika, laimėjimai',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        BlitzHistoryScreen(userId: widget.user.id),
                  ),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.award,
                iconColor: const Color(0xFFEF9F27),
                title: 'Apdovanojimai',
                subtitle: 'Pasiekimai, medaliai, badges',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        AchievementsScreen(userId: widget.user.id),
                  ),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.layoutGrid,
                iconColor: const Color(0xFFEAB308),
                title: 'Mano turnyrai',
                subtitle: 'Sukurti, draft\'ai, statusas',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MyTournamentsScreen()),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.shield,
                iconColor: Colors.redAccent,
                title: 'Mano komandos',
                subtitle: 'Kurk komandas ir kviesk narius',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MyTeamsScreen()),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.barChart3,
                iconColor: const Color(0xFF3B82F6),
                title: 'Įžvalgos',
                subtitle: 'Statistika ir tendencijos',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const InsightsScreen()),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.trophy,
                iconColor: const Color(0xFFEAB308),
                title: 'Mano rezultatai',
                subtitle: 'Turnyrai, mačai, išoriniai įrašai',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MyResultsScreen()),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.award,
                iconColor: const Color(0xFFEAB308),
                title: 'Reitingai',
                subtitle: 'Lentelės pagal sportą ir miestą',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => LeaderboardScreen(currentMode: widget.currentMode),
                  ),
                ),
              ),
              const Divider(height: 1, color: QortColors.border, indent: 44),
              _profileZoneRow(
                context,
                icon: LucideIcons.edit3,
                iconColor: QortColors.textSecondary,
                title: 'Redaguoti profilį',
                subtitle: 'Vardas, nuotrauka, miestas, sportai',
                onTap: () async {
                  final result = await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const EditProfileScreen(),
                    ),
                  );
                  if (result == true) _refreshProfile();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _buildAchievementBadgeStack() {
    final achievementBadges = _activeBadges
        .where((b) => b['badge_type'] == 'achievement')
        .toList();
    final medalBadges = _activeBadges
        .where((b) => b['badge_type'] == 'tournament_medal')
        .toList();

    final widgets = <Widget>[];

    // Turnyro medalis — bottom-right (jei yra)
    if (medalBadges.isNotEmpty) {
      widgets.add(
        Positioned(
          bottom: -4,
          right: -4,
          child: _buildMedalBadge(medalBadges.first),
        ),
      );
    }

    if (achievementBadges.isEmpty) return widgets;

    final visibleCount =
        achievementBadges.length > 3 ? 3 : achievementBadges.length;
    final hasMedal = medalBadges.isNotEmpty;

    for (var i = 0; i < visibleCount; i++) {
      final badge = achievementBadges[i];
      final raw = badge['badge_data'];
      final data = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      final tier = data['tier']?.toString() ?? 'bronze';
      final iconName = data['icon']?.toString() ?? 'award';

      final Color color;
      switch (tier) {
        case 'gold':
          color = const Color(0xFFFFD700);
        case 'silver':
          color = const Color(0xFFC0C0C0);
        default:
          color = const Color(0xFFCD7F32);
      }

      // bottom-right / bottom-left / top-left
      // Jei yra turnyro medalis bottom-right — i==0 eina į bottom-left
      double? bottom;
      double? right;
      double? left;
      double? top;

      if (i == 0) {
        if (hasMedal) {
          bottom = -4;
          left = -4;
        } else {
          bottom = -4;
          right = -4;
        }
      } else if (i == 1) {
        if (hasMedal) {
          // bottom-left užimtas i==0 → stumiam aukščiau
          bottom = 28;
          left = -4;
        } else {
          bottom = -4;
          left = -4;
        }
      } else {
        top = -4;
        left = -4;
      }

      widgets.add(
        Positioned(
          bottom: bottom,
          right: right,
          left: left,
          top: top,
          child: Tooltip(
            message: data['name']?.toString() ?? '',
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.black, width: 2),
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: 0.6),
                    blurRadius: 6,
                  ),
                ],
              ),
              child: Icon(
                _iconForBadgeName(iconName),
                color: Colors.black,
                size: 12,
              ),
            ),
          ),
        ),
      );
    }

    if (achievementBadges.length > 3) {
      widgets.add(
        Positioned(
          top: -8,
          left: 20,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFFEF9F27),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.black, width: 2),
            ),
            child: Text(
              '+${achievementBadges.length - 3}',
              style: const TextStyle(
                color: Colors.black,
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      );
    }

    return widgets;
  }

  IconData _iconForBadgeName(String name) {
    switch (name) {
      case 'sparkles':
        return LucideIcons.sparkles;
      case 'user-check':
        return LucideIcons.userCheck;
      case 'play':
        return LucideIcons.play;
      case 'trophy':
        return LucideIcons.trophy;
      case 'medal':
        return LucideIcons.medal;
      case 'zap':
        return LucideIcons.zap;
      case 'flame':
        return LucideIcons.flame;
      case 'trending-up':
        return LucideIcons.trendingUp;
      case 'crown':
        return LucideIcons.crown;
      case 'shuffle':
        return LucideIcons.shuffle;
      case 'grid':
        return LucideIcons.grid;
      case 'star':
        return LucideIcons.star;
      case 'award':
        return LucideIcons.award;
      default:
        return LucideIcons.award;
    }
  }

  Widget _buildMedalBadge(Map<String, dynamic> badge) {
    final raw = badge['badge_data'];
    final data = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    final medal = data['medal']?.toString() ?? 'bronze';

    late final Color color;
    late final IconData icon;
    switch (medal) {
      case 'gold':
        color = const Color(0xFFFFD700);
        icon = LucideIcons.crown;
      case 'silver':
        color = const Color(0xFFC0C0C0);
        icon = LucideIcons.medal;
      default:
        color = const Color(0xFFCD7F32);
        icon = LucideIcons.medal;
    }

    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.black, width: 2),
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 8),
        ],
      ),
      child: Icon(icon, color: Colors.black, size: 14),
    );
  }

  Widget _profileZoneRow(
    BuildContext context, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Icon(icon, color: iconColor, size: 18),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: QortColors.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: QortColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                LucideIcons.chevronRight,
                color: QortColors.navInactive,
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
