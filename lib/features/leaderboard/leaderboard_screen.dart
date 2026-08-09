import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/constants/query_limits.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/models/sport_catalog_entry.dart';
import '../../core/services/sports_catalog_service.dart';
import '../../core/utils/sport_levels.dart';
import '../../core/utils/display_names.dart';
import '../profile/user_model.dart';
import '../profile/open_user_profile.dart';
import '../../core/utils/sport_icons.dart';

// Speciali klasė, skirta saugiai laikyti išfiltruotus reitingo duomenis
class LeaderboardEntry {
  final String id;
  final String name;
  final String photoUrl;
  final int level;
  final int rollingRp;
  final int globalRp;

  LeaderboardEntry({
    required this.id,
    required this.name,
    required this.photoUrl,
    required this.level,
    required this.rollingRp,
    required this.globalRp,
  });
}

class LeaderboardScreen extends StatefulWidget {
  final AppMode currentMode;
  const LeaderboardScreen({super.key, this.currentMode = AppMode.competition});

  @override
  State<LeaderboardScreen> createState() => _LeaderboardScreenState();
}

class _LeaderboardScreenState extends State<LeaderboardScreen> {
  bool _isLoading = true;

  // Sporto įrašai su profilio duomenimis (user_sports + profiles)
  List<dynamic> _sportRows = [];

  // Apdorotas ir surūšiuotas sąrašas, kurį rodome ekrane
  List<LeaderboardEntry> _rankedUsers = [];

  // Filtrai
  String _selectedScope = "GLOBALUS"; // "GLOBALUS" arba "MANO LYGIS"
  String _selectedSport = "Tenisas";
  int _selectedLevel = 1;
  int? _myLevelForCurrentSport;
  bool _userManuallyChangedLevel = false;

  List<String> _sportsList = ["Tenisas"];
  Map<String, SportCatalogEntry> _catalogBySport = {};

  final ScrollController _scrollController = ScrollController();
  String? _currentUserId;
  int? _myPosition;

  static const _meAccent = Color(0xFFEF9F27);
  static const _approxRowHeight = 72.0;

  @override
  void initState() {
    super.initState();
    _currentUserId = Supabase.instance.client.auth.currentUser?.id;
    _loadSportsThenLeaderboard();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadSportsThenLeaderboard() async {
    try {
      final entries = await SportsCatalogService.fetchActive(force: true);
      if (mounted) {
        setState(() {
          _catalogBySport = {for (final e in entries) e.name: e};
          _sportsList = entries.map((e) => e.name).toList();
          if (_sportsList.isNotEmpty &&
              !_sportsList.contains(_selectedSport)) {
            _selectedSport = _sportsList.first;
          }
        });
      }
    } catch (e) {
      debugPrint("Klaida kraunant sportų katalogą: $e");
    }
    await _fetchLeaderboard();
  }

  Future<void> _fetchLeaderboard() async {
    setState(() => _isLoading = true);
    try {
      final client = Supabase.instance.client;
      dynamic response;
      try {
        response = await client
            .from('user_sports')
            .select(
              'sport, level, official_rp, rp_history, user_id, '
              'profiles!inner(id, name, surname, nickname, photo_url)',
            )
            .limit(QueryLimits.leaderboardRows);
      } on PostgrestException catch (e) {
        if (e.code != '42703' || !e.message.contains('rp_history')) rethrow;
        response = await client
            .from('user_sports')
            .select(
              'sport, level, official_rp, user_id, '
              'profiles!inner(id, name, surname, nickname, photo_url)',
            )
            .limit(QueryLimits.leaderboardRows);
      }

      if (mounted) {
        _sportRows = response;
        _isLoading = false;
        _processAndSortUsers(autoScroll: true);
      }
    } catch (e) {
      debugPrint("Klaida kraunant reitingus: $e");
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // --- MATEMATIKA IR RŪŠIAVIMAS ---

  int _getLevelMaxRp(int level) {
    switch (level) {
      case 1:
        return 1000;
      case 2:
        return 1500;
      case 3:
        return 2000;
      case 4:
        return 2500;
      case 5:
        return 3000;
      default:
        return 1000;
    }
  }

  int _calculateRollingRp(List<dynamic> history) {
    try {
      int activeRpDelta = 0;
      DateTime oneYearAgo = DateTime.now().subtract(const Duration(days: 365));
      int previousRp = 1000;

      for (var entry in history) {
        if (entry == null) continue;
        int entryRp = 1000;
        if (entry['rp'] != null) {
          entryRp = int.tryParse(entry['rp'].toString()) ?? previousRp;
        }

        DateTime entryDate = DateTime.now();
        if (entry['date'] != null) {
          entryDate =
              DateTime.tryParse(entry['date'].toString()) ?? DateTime.now();
        }

        int delta = entryRp - previousRp;
        if (entryDate.isAfter(oneYearAgo)) {
          activeRpDelta += delta;
        }
        previousRp = entryRp;
      }

      int finalRp = 1000 + activeRpDelta;
      return finalRp < 0 ? 0 : finalRp;
    } catch (e) {
      return 1000;
    }
  }

  int _calculateGlobalRp(int localRp, int level) {
    int maxRp = _getLevelMaxRp(level);
    return (localRp * (maxRp / 3000.0)).round();
  }

  void _updateMyPosition({bool autoScroll = false}) {
    if (_currentUserId == null) {
      _myPosition = null;
      return;
    }
    final idx = _rankedUsers.indexWhere((e) => e.id == _currentUserId);
    _myPosition = idx >= 0 ? idx : null;
    if (autoScroll && _myPosition != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToMe();
      });
    }
  }

  void _scrollToMe() {
    if (_myPosition == null || _myPosition! < 0) return;
    if (!_scrollController.hasClients) return;

    final offset = (_myPosition! * _approxRowHeight) - 200;
    _scrollController.animateTo(
      offset.clamp(0.0, _scrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOut,
    );
  }

  /// Randa vartotojo lygį pagal pasirinktą sportą ir auto-parenka MANO LYGIS.
  void _syncMyLevelForCurrentSport() {
    _myLevelForCurrentSport = null;
    if (_currentUserId == null) return;

    for (final row in _sportRows) {
      final rowUserId = row['user_id']?.toString();
      if (rowUserId != _currentUserId) continue;

      final rowSport = row['sport']?.toString() ?? '';
      if (rowSport.toLowerCase() != _selectedSport.toLowerCase()) continue;

      final level = int.tryParse(row['level']?.toString() ?? '') ??
          (row['level'] as num?)?.toInt();
      if (level == null || level < 1 || level > 5) continue;

      _myLevelForCurrentSport = level;
      if (_selectedScope == 'MANO LYGIS' && !_userManuallyChangedLevel) {
        _selectedLevel = level;
      }
      return;
    }
  }

  void _processAndSortUsers({bool autoScroll = false}) {
    _syncMyLevelForCurrentSport();

    List<LeaderboardEntry> tempList = [];

    for (var row in _sportRows) {
      try {
        final sportName = row['sport']?.toString() ?? '';
        if (sportName.toLowerCase() != _selectedSport.toLowerCase()) continue;

        final profile = row['profiles'];
        if (profile == null) continue;

        final level = int.tryParse(row['level']?.toString() ?? '1') ?? 1;
        final history = row['rp_history'] is List
            ? row['rp_history'] as List
            : <dynamic>[];

        // Prefer official_rp (same source as Profile EINAMASIS)
        final storedRp = (row['official_rp'] as num?)?.toInt();
        final rollingRp = storedRp ?? _calculateRollingRp(history);
        final globalRp = _calculateGlobalRp(rollingRp, level);

        final shortName = DisplayNames.shortFromMap(
          Map<String, dynamic>.from(profile as Map),
          fallback: 'Žaidėjas',
        );

        tempList.add(
          LeaderboardEntry(
            id: profile['id'].toString(),
            name: shortName,
            photoUrl: profile['photo_url']?.toString() ?? '',
            level: level,
            rollingRp: rollingRp,
            globalRp: globalRp,
          ),
        );
      } catch (e) {
        debugPrint("Klaida apdorojant reitingą: $e");
      }
    }

    // Filtravimas pagal rėžimą (Scope)
    if (_selectedScope == "MANO LYGIS") {
      tempList = tempList.where((e) => e.level == _selectedLevel).toList();
      // Rūšiuojame pagal tikrąjį (Vietinį) RP
      tempList.sort((a, b) => b.rollingRp.compareTo(a.rollingRp));
    } else {
      // GLOBALUS - Rūšiuojame pagal konvertuotą (Svorio) RP
      tempList.sort((a, b) => b.globalRp.compareTo(a.globalRp));
    }

    setState(() {
      _rankedUsers = tempList;
      _updateMyPosition(autoScroll: autoScroll);
    });
  }

  // --- UI DALIS ---

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        elevation: 0,
        title: Text(
          "REITINGAI",
          style: GoogleFonts.bebasNeue(
            color: QortColors.textPrimary,
            fontSize: 28,
            letterSpacing: 1,
          ),
        ),
        leading: IconButton(
          icon: const Icon(LucideIcons.arrowLeft, color: QortColors.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          if (_myPosition != null && _myPosition! >= 0)
            IconButton(
              icon: const Icon(LucideIcons.mapPin, color: _meAccent),
              onPressed: _scrollToMe,
              tooltip: 'Rasti mane',
            ),
        ],
      ),
      body: Column(
        children: [
          // 1. REŽIMO PASIRINKIMAS (GLOBALUS vs MANO LYGIS)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 20),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: QortColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: QortColors.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _buildScopeToggle("GLOBALUS")),
                      if (_selectedScope == "GLOBALUS")
                        InkWell(
                          onTap: _showGlobalRpInfoDialog,
                          borderRadius: BorderRadius.circular(12),
                          child: const Padding(
                            padding: EdgeInsets.only(right: 6),
                            child: Icon(
                              LucideIcons.info,
                              color: Colors.white54,
                              size: 14,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(child: _buildScopeToggle("MANO LYGIS")),
              ],
            ),
          ),
          const SizedBox(height: 15),

          // 2. SPORTO ŠAKOS FILTRAS
          SizedBox(
            height: 40,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: _sportsList.length,
              itemBuilder: (context, index) {
                final sport = _sportsList[index];
                final isSel = _selectedSport == sport;
                return GestureDetector(
                  onTap: () {
                    setState(() {
                      _selectedSport = sport;
                      _userManuallyChangedLevel = false;
                    });
                    _processAndSortUsers(autoScroll: true);
                  },
                  child: Container(
                    margin: const EdgeInsets.only(right: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isSel
                          ? QortColors.primary
                          : QortColors.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: isSel ? QortColors.primary : QortColors.border,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SportIcons.icon(
                          sport,
                          size: 14,
                          color: isSel ? Colors.white : QortColors.primary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          sport.toUpperCase(),
                          style: TextStyle(
                            color: isSel ? Colors.white : QortColors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 15),

          // 3. LYGIO FILTRAS (Rodomas tik jei pasirinkta "MANO LYGIS")
          if (_selectedScope == "MANO LYGIS")
            Container(
              height: 40,
              margin: const EdgeInsets.only(bottom: 15),
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: 5,
                itemBuilder: (context, index) {
                  return _buildLevelChip(index + 1);
                },
              ),
            ),

          // INFO TEKSTAS
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 5),
            child: InkWell(
              onTap: _selectedScope == "GLOBALUS"
                  ? _showGlobalRpInfoDialog
                  : null,
              borderRadius: BorderRadius.circular(6),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.info,
                    color: _selectedScope == "GLOBALUS"
                        ? const Color(0xFFEF9F27)
                        : Colors.grey,
                    size: 14,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      _selectedScope == "GLOBALUS"
                          ? "Rodomi konvertuoti taškai · bakstelėk (i) detaliau"
                          : "Rodomi jūsų lygio varžovai su tikraisiais RP taškais.",
                      style: const TextStyle(color: Colors.grey, fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Divider(color: QortColors.border),

          // 4. SĄRAŠAS
          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF3B82F6)),
                  )
                : _rankedUsers.isEmpty
                ? const Center(
                    child: Text(
                      "Šioje kategorijoje žaidėjų dar nėra.",
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : RefreshIndicator(
                    color: const Color(0xFF3B82F6),
                    backgroundColor: QortColors.surface,
                    onRefresh: _fetchLeaderboard,
                    child: ListView.builder(
                      controller: _scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.only(top: 10, bottom: 40),
                      itemCount: _rankedUsers.length,
                      itemBuilder: (context, index) {
                        return _buildUserRow(_rankedUsers[index], index + 1);
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildScopeToggle(String title) {
    bool isSelected = _selectedScope == title;
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedScope = title;
          if (title == 'MANO LYGIS') {
            _userManuallyChangedLevel = false;
            if (_myLevelForCurrentSport != null) {
              _selectedLevel = _myLevelForCurrentSport!;
            }
          }
        });
        _processAndSortUsers(autoScroll: true);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF3B82F6) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        alignment: Alignment.center,
        child: Text(
          title,
          style: TextStyle(
            color: isSelected ? Colors.white : QortColors.textPrimary,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _buildLevelChip(int level) {
    final isMyLevel = level == _myLevelForCurrentSport;
    final isSelected = level == _selectedLevel;
    final levelName =
        SportLevels.nameFor(_catalogBySport[_selectedSport], level);

    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: InkWell(
        onTap: () {
          setState(() {
            _selectedLevel = level;
            _userManuallyChangedLevel = true;
          });
          _processAndSortUsers(autoScroll: true);
        },
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isSelected
                ? _meAccent.withValues(alpha: 0.3)
                : QortColors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected
                  ? _meAccent
                  : (isMyLevel
                      ? _meAccent.withValues(alpha: 0.5)
                      : QortColors.border),
              width: isSelected || isMyLevel ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                levelName,
                style: TextStyle(
                  color: isSelected ? _meAccent : Colors.grey,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              if (isMyLevel) ...[
                const SizedBox(width: 4),
                Icon(
                  LucideIcons.user,
                  color: isSelected
                      ? _meAccent
                      : _meAccent.withValues(alpha: 0.7),
                  size: 11,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _showGlobalRpInfoDialog() {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1A1A1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Container(
          padding: const EdgeInsets.all(20),
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    LucideIcons.info,
                    color: Color(0xFFEF9F27),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'KAS YRA GLOBAL RP?',
                    style: TextStyle(
                      color: Color(0xFFEF9F27),
                      fontFamily: 'Anton',
                      fontSize: 14,
                      letterSpacing: 1.5,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(
                      LucideIcons.x,
                      color: Colors.white54,
                      size: 18,
                    ),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                'GLOBAL RP leidžia palyginti visų lygių žaidėjus vienoje lentelėje. '
                'Aukštesnio lygio žaidėjai turi didesnį svertą — jų RP vertingesnis.',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'FORMULĖ',
                style: TextStyle(
                  color: Colors.white54,
                  fontFamily: 'Anton',
                  fontSize: 11,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'Global RP = tavo RP × (level_max / 3000)',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'LYGIO SVORIAI',
                style: TextStyle(
                  color: Colors.white54,
                  fontFamily: 'Anton',
                  fontSize: 11,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 8),
              ..._buildWeightRows(),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFEF9F27).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: const Color(0xFFEF9F27).withValues(alpha: 0.3),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(
                      LucideIcons.lightbulb,
                      color: Color(0xFFEF9F27),
                      size: 14,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Kelti lygį = daugiau svarba globaliame reitinge!',
                        style: TextStyle(
                          color: Color(0xFFEF9F27),
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildWeightRows() {
    const weights = [
      {'level': 1, 'weight': 0.33},
      {'level': 2, 'weight': 0.50},
      {'level': 3, 'weight': 0.67},
      {'level': 4, 'weight': 0.83},
      {'level': 5, 'weight': 1.00},
    ];

    return weights.map((w) {
      final level = w['level'] as int;
      final weight = w['weight'] as double;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Container(
              width: 40,
              padding: const EdgeInsets.symmetric(vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFFEF9F27).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'L$level',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFEF9F27),
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              'svoris ${weight.toStringAsFixed(2)}x',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const Spacer(),
            Text(
              '1000 RP → ${(1000 * weight).round()}',
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      );
    }).toList();
  }

  Widget _buildUserRow(LeaderboardEntry user, int rank) {
    final isMe = user.id == _currentUserId;

    Color rankColor;
    if (isMe) {
      rankColor = _meAccent;
    } else if (rank == 1) {
      rankColor = const Color(0xFFFFD700); // Gold
    } else if (rank == 2) {
      rankColor = const Color(0xFFC0C0C0); // Silver
    } else if (rank == 3) {
      rankColor = const Color(0xFFCD7F32); // Bronze
    } else {
      rankColor = Colors.grey.shade700;
    }

    // Pasirenkame, kurį skaičių rodyti
    String displayedScore = _selectedScope == "GLOBALUS"
        ? "~${user.globalRp}"
        : "${user.rollingRp}";

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: isMe ? null : () => openUserProfile(context, user.id),
        borderRadius: BorderRadius.circular(16),
        child: Container(
      margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        color: isMe
            ? _meAccent.withValues(alpha: 0.15)
            : (rank <= 3
                ? rankColor.withValues(alpha: 0.05)
                : QortColors.surface),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isMe
              ? _meAccent
              : (rank <= 3
                  ? rankColor.withValues(alpha: 0.3)
                  : QortColors.border),
          width: isMe ? 2 : 1,
        ),
      ),
      child: Row(
        children: [
          // VIETA
          SizedBox(
            width: 30,
            child: Text(
              "#$rank",
              style: GoogleFonts.bebasNeue(
                color: rankColor,
                fontSize: rank <= 3 || isMe ? 24 : 18,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(width: 10),

          // NUOTRAUKA
          CircleAvatar(
            radius: 20,
            backgroundColor: QortColors.background,
            backgroundImage: user.photoUrl.isNotEmpty
                ? NetworkImage(user.photoUrl)
                : null,
            child: user.photoUrl.isEmpty
                ? Text(
                    user.name.isNotEmpty ? user.name[0].toUpperCase() : "?",
                    style: const TextStyle(color: QortColors.textPrimary),
                  )
                : null,
          ),
          const SizedBox(width: 15),

          // VARDAS IR LYGIS
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        user.name,
                        style: TextStyle(
                          color: QortColors.textPrimary,
                          fontWeight: isMe || rank <= 3
                              ? FontWeight.bold
                              : FontWeight.normal,
                          fontSize: 15,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (isMe) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _meAccent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          'TU',
                          style: TextStyle(
                            color: Colors.black,
                            fontSize: 8,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.0,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.orangeAccent.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    SportLevels.nameFor(
                      _catalogBySport[_selectedSport],
                      user.level,
                    ),
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // TAŠKAI
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                displayedScore,
                style: GoogleFonts.bebasNeue(
                  color: isMe ? _meAccent : Colors.white,
                  fontSize: 22,
                  letterSpacing: 1,
                ),
              ),
              Text(
                _selectedScope == "GLOBALUS" ? "Global RP" : "Einamieji RP",
                style: const TextStyle(color: Colors.grey, fontSize: 9),
              ),
            ],
          ),
        ],
      ),
        ),
      ),
    );
  }
}
