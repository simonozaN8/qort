import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/user_stats_service.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_design_system.dart';
import 'h2h_screen.dart';
import 'open_user_profile.dart';

class InsightsScreen extends StatefulWidget {
  const InsightsScreen({super.key});

  @override
  State<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends State<InsightsScreen> {
  List<UnifiedMatch> _allMatches = [];
  String _filterMode = 'all';
  String _filterSport = 'all';
  String _activityRange = '12w'; // '4w' | '12w' | '3m' | '1y' | 'all'
  bool _loading = true;
  List<Offset> _chartPoints = [];
  DateTime? _registrationDate;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData({bool forceRefresh = false}) async {
    if (forceRefresh) UserStatsService.invalidateCache();

    final showSkeleton = _allMatches.isEmpty;
    if (showSkeleton && mounted) setState(() => _loading = true);

    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }

      final matchesFuture = UserStatsService.getAllUserMatches(userId);
      final profileFuture = Supabase.instance.client
          .from('profiles')
          .select('created_at')
          .eq('id', userId)
          .maybeSingle();

      final matches = await matchesFuture;
      final profile = await profileFuture;

      final regDate = profile?['created_at'] != null
          ? DateTime.tryParse(profile!['created_at'].toString())
          : null;

      if (mounted) {
        setState(() {
          _allMatches = matches;
          _registrationDate = regDate?.toLocal();
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('Insights load error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  List<UnifiedMatch> get _filtered {
    return _allMatches.where((m) {
      if (_filterMode != 'all' && m.mode != _filterMode) return false;
      if (_filterSport != 'all' && m.sport != _filterSport) return false;
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        elevation: 0,
        title: const Text(
          'ĮŽVALGOS',
          style: TextStyle(
            fontFamily: 'Anton',
            letterSpacing: 2,
            color: QortColors.textPrimary,
          ),
        ),
      ),
      body: _loading
          ? _buildSkeletonLoader()
          : RefreshIndicator(
              onRefresh: () => _loadData(forceRefresh: true),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _buildModeFilter(),
                  const SizedBox(height: 12),
                  _buildSportFilter(),
                  const SizedBox(height: 20),
                  if (_allMatches.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(
                        child: Text(
                          'Dar nėra mačų.\nSužaisk Blitz, turnyrą ar treniruotę.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: QortColors.textSecondary),
                        ),
                      ),
                    )
                  else ...[
                    _buildOverviewCard(),
                    const SizedBox(height: 20),
                    _buildActivityChart(),
                    const SizedBox(height: 20),
                    _buildWinRateByMode(),
                    const SizedBox(height: 20),
                    _buildTopOpponents(),
                    const SizedBox(height: 20),
                    _buildRecentForm(),
                    const SizedBox(height: 24),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _buildModeFilter() {
    final modes = [
      {'id': 'all', 'label': 'Visi', 'color': Colors.white},
      {
        'id': 'blitz',
        'label': 'Blitz',
        'color': QortDesignSystem.blitz,
      },
      {
        'id': 'tournament',
        'label': 'Turnyrai',
        'color': QortDesignSystem.competition,
      },
      {
        'id': 'training',
        'label': 'Treniruotės',
        'color': QortDesignSystem.training,
      },
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: modes.map((m) {
          final selected = _filterMode == m['id'];
          final color = m['color'] as Color;
          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              label: Text(m['label'] as String),
              selected: selected,
              onSelected: (_) =>
                  setState(() => _filterMode = m['id'] as String),
              backgroundColor: QortColors.surface,
              selectedColor: color.withValues(alpha: 0.3),
              labelStyle: TextStyle(
                color: selected ? color : QortColors.textSecondary,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                fontSize: 12,
              ),
              side: BorderSide(
                color: selected ? color : QortColors.border,
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSportFilter() {
    final sports = _allMatches
        .map((m) => m.sport)
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    if (sports.isEmpty) return const SizedBox.shrink();

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            label: const Text('Visi sportai'),
            selected: _filterSport == 'all',
            onSelected: (_) => setState(() => _filterSport = 'all'),
            backgroundColor: QortColors.surface,
            selectedColor: Colors.white24,
            labelStyle: TextStyle(
              color: _filterSport == 'all'
                  ? Colors.white
                  : QortColors.textSecondary,
              fontSize: 12,
            ),
          ),
          const SizedBox(width: 6),
          ...sports.map(
            (s) => Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(s),
                selected: _filterSport == s,
                onSelected: (_) => setState(() => _filterSport = s),
                backgroundColor: QortColors.surface,
                selectedColor: Colors.white24,
                labelStyle: TextStyle(
                  color: _filterSport == s
                      ? Colors.white
                      : QortColors.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverviewCard() {
    final filtered = _filtered;
    final wins = filtered.where((m) => m.iWon && !m.isBye).length;
    final losses = filtered.where((m) => !m.iWon && !m.isBye).length;
    final total = wins + losses;
    final winRate = total > 0 ? (wins / total * 100).toStringAsFixed(0) : '–';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        children: [
          const Text(
            'BENDRA SUVESTINĖ',
            style: TextStyle(
              color: QortColors.textSecondary,
              fontFamily: 'Anton',
              fontSize: 12,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _statBox('${filtered.length}', 'Mačai', Colors.white),
              _statBox('$wins', 'Laimėta', Colors.green),
              _statBox('$losses', 'Pralaimėta', Colors.red),
              _statBox('$winRate%', 'Win rate', QortDesignSystem.competition),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statBox(String value, String label, Color color) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 24,
            fontFamily: 'Anton',
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          style: const TextStyle(color: QortColors.textSecondary, fontSize: 10),
        ),
      ],
    );
  }

  List<UnifiedMatch> get _activityMatches =>
      _activityRange == 'all' ? _allMatches : _filtered;

  Widget _buildActivityChart() {
    const accent = Color(0xFFEF9F27);
    final config = _getRangeConfig(_activityRange);
    final buckets = config.bucketCount;
    final bucketDays = config.bucketDays;
    final now = DateTime.now();
    final matchesToCount = _activityMatches;

    final counts = List<int>.filled(buckets, 0);
    for (final m in matchesToCount) {
      final daysAgo = now.difference(m.completedAt).inDays;
      final bucketIdx = daysAgo ~/ bucketDays;
      if (bucketIdx >= 0 && bucketIdx < buckets) {
        counts[bucketIdx]++;
      }
    }

    final maxCount = counts.fold(0, (a, b) => a > b ? a : b);
    final totalInRange = counts.fold(0, (a, b) => a + b);
    final chartCounts = counts.reversed.toList(); // seniausias kairėje

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Text(
                'AKTYVUMAS',
                style: TextStyle(
                  color: accent,
                  fontFamily: 'Anton',
                  fontSize: 12,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    children: ['4w', '12w', '3m', '1y', 'all'].map((r) {
                      final selected = _activityRange == r;
                      return Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: InkWell(
                          onTap: () => setState(() => _activityRange = r),
                          borderRadius: BorderRadius.circular(4),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? accent.withValues(alpha: 0.3)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: selected ? accent : Colors.white24,
                              ),
                            ),
                            child: Text(
                              _rangeLabel(r),
                              style: TextStyle(
                                color: selected ? accent : Colors.white54,
                                fontSize: 10,
                                fontWeight: selected
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '$totalInRange',
                style: const TextStyle(
                  color: accent,
                  fontSize: 28,
                  fontFamily: 'Anton',
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  _activityRange == 'all'
                      ? 'mačų ${_rangeFullLabel(_activityRange)}'
                      : 'mačų per ${_rangeFullLabel(_activityRange)}',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 120,
            width: double.infinity,
            child: counts.every((c) => c == 0)
                ? const Center(
                    child: Text(
                      'Nėra mačų šiame intervale',
                      style: TextStyle(color: Colors.white38, fontSize: 12),
                    ),
                  )
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (details) =>
                        _onChartTap(details.localPosition, chartCounts),
                    child: CustomPaint(
                      painter: _ActivityLinePainter(
                        counts: chartCounts,
                        maxValue: maxCount,
                        color: accent,
                        onPointsCalculated: (pts) => _chartPoints = pts,
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _formatBucketDate(now, buckets * bucketDays),
                style: const TextStyle(color: Colors.white38, fontSize: 9),
              ),
              Text(
                _formatBucketDate(now, (buckets * bucketDays) ~/ 2),
                style: const TextStyle(color: Colors.white38, fontSize: 9),
              ),
              const Text(
                'Šiandien',
                style: TextStyle(color: Colors.white38, fontSize: 9),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _onChartTap(Offset localPos, List<int> chartCounts) {
    if (_chartPoints.isEmpty) return;

    final config = _getRangeConfig(_activityRange);
    final buckets = config.bucketCount;
    final bucketDays = config.bucketDays;
    final now = DateTime.now();

    var minDist = double.infinity;
    var selectedIdx = -1;
    for (var i = 0; i < _chartPoints.length; i++) {
      final d = (_chartPoints[i] - localPos).distance;
      if (d < minDist) {
        minDist = d;
        selectedIdx = i;
      }
    }

    if (selectedIdx < 0 || minDist > 40) return;
    if (selectedIdx >= chartCounts.length || chartCounts[selectedIdx] == 0) {
      return;
    }

    final actualBucket = buckets - 1 - selectedIdx;
    final bucketMatches = _activityMatches.where((m) {
      final daysAgo = now.difference(m.completedAt).inDays;
      final b = daysAgo ~/ bucketDays;
      return b == actualBucket;
    }).toList();

    if (bucketMatches.isEmpty) return;
    _showBucketMatchesSheet(bucketMatches, actualBucket, bucketDays);
  }

  void _showBucketMatchesSheet(
    List<UnifiedMatch> matches,
    int bucket,
    int bucketDays,
  ) {
    final now = DateTime.now();
    final startDate =
        now.subtract(Duration(days: (bucket + 1) * bucketDays));
    final endDate = now.subtract(Duration(days: bucket * bucketDays));

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.7,
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      LucideIcons.calendar,
                      color: Color(0xFFEF9F27),
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatBucketRange(startDate, endDate),
                      style: const TextStyle(
                        color: Color(0xFFEF9F27),
                        fontFamily: 'Anton',
                        fontSize: 14,
                        letterSpacing: 1.5,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${matches.length} mačų',
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(color: Colors.white24),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: matches.length,
                    itemBuilder: (_, i) => _buildMatchListItem(matches[i]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatBucketRange(DateTime start, DateTime end) {
    const months = [
      '',
      'sau',
      'vas',
      'kov',
      'bal',
      'geg',
      'birž',
      'liep',
      'rugp',
      'rugs',
      'spa',
      'lap',
      'gr',
    ];
    return '${months[start.month]} ${start.day} – ${months[end.month]} ${end.day}';
  }

  Widget _buildMatchListItem(UnifiedMatch m) {
    return InkWell(
      onTap: () {
        Navigator.pop(context);
        _showMatchDetail(m);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: Colors.white.withValues(alpha: 0.05)),
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: m.modeColor.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                m.modeLabel.toUpperCase(),
                style: TextStyle(
                  color: m.modeColor,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'vs ${m.opponentName}',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  Text(
                    m.scoreStr,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            if (m.isBye)
              const Text(
                'BYE',
                style: TextStyle(color: Colors.grey, fontSize: 11),
              )
            else if (m.iWon)
              const Text(
                'W',
                style: TextStyle(
                  color: Colors.green,
                  fontWeight: FontWeight.bold,
                ),
              )
            else
              const Text(
                'L',
                style: TextStyle(
                  color: Colors.red,
                  fontWeight: FontWeight.bold,
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _showMatchDetail(UnifiedMatch m) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1A1A1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: m.modeColor.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        m.modeLabel.toUpperCase(),
                        style: TextStyle(
                          color: m.modeColor,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(
                        LucideIcons.x,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: m.isBye
                          ? Colors.grey.withValues(alpha: 0.15)
                          : (m.iWon ? Colors.green : Colors.red)
                              .withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: m.isBye
                            ? Colors.grey
                            : (m.iWon ? Colors.green : Colors.red),
                      ),
                    ),
                    child: Text(
                      m.isBye
                          ? 'BYE (praeita)'
                          : (m.iWon ? 'LAIMĖTA' : 'PRALAIMĖTA'),
                      style: TextStyle(
                        color: m.isBye
                            ? Colors.grey
                            : (m.iWon ? Colors.green : Colors.red),
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Anton',
                        fontSize: 14,
                        letterSpacing: 2,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (m.myTeamName != null)
                  _detailRow(LucideIcons.users, 'Mano komanda', m.myTeamName!),
                _detailRow(LucideIcons.user, 'Varžovas', m.opponentName),
                if (m.sport != null)
                  _detailRow(LucideIcons.trophy, 'Sportas', m.sport!),
                if (m.tournamentName != null)
                  _detailRow(LucideIcons.medal, 'Turnyras', m.tournamentName!),
                _detailRow(LucideIcons.hash, 'Rezultatas', m.scoreStr),
                _detailRow(
                  LucideIcons.calendar,
                  'Data',
                  _formatFullDate(m.completedAt),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, color: Colors.white54, size: 14),
          const SizedBox(width: 10),
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatFullDate(DateTime d) {
    final local = d.toLocal();
    const months = [
      '',
      'sausio',
      'vasario',
      'kovo',
      'balandžio',
      'gegužės',
      'birželio',
      'liepos',
      'rugpjūčio',
      'rugsėjo',
      'spalio',
      'lapkričio',
      'gruodžio',
    ];
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '${local.day} ${months[local.month]}, $hh:$mm';
  }

  Widget _buildSkeletonLoader() {
    Widget block({double height = 28, double? width}) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(12),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SizedBox(
          height: 32,
          child: Row(
            children: List.generate(
              5,
              (i) => Padding(
                padding: const EdgeInsets.only(right: 6),
                child: block(width: 60, height: 28),
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Container(
          height: 120,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Center(
            child: CircularProgressIndicator(
              color: Color(0xFFEF9F27),
              strokeWidth: 2,
            ),
          ),
        ),
        const SizedBox(height: 16),
        block(height: 200),
        const SizedBox(height: 16),
        block(height: 140),
      ],
    );
  }

  _RangeConfig _getRangeConfig(String range) {
    switch (range) {
      case '4w':
        return const _RangeConfig(bucketCount: 4, bucketDays: 7);
      case '12w':
        return const _RangeConfig(bucketCount: 12, bucketDays: 7);
      case '3m':
        return const _RangeConfig(bucketCount: 12, bucketDays: 8);
      case '1y':
        return const _RangeConfig(bucketCount: 12, bucketDays: 30);
      case 'all':
        return _getAllTimeConfig();
      default:
        return const _RangeConfig(bucketCount: 12, bucketDays: 7);
    }
  }

  _RangeConfig _getAllTimeConfig() {
    final now = DateTime.now();

    DateTime? startDate = _registrationDate;
    if (startDate == null && _allMatches.isNotEmpty) {
      startDate = _allMatches
          .map((m) => m.completedAt)
          .reduce((a, b) => a.isBefore(b) ? a : b);
    }

    if (startDate == null) {
      debugPrint('[getAllTimeConfig] nėra startDate - fallback (12, 30)');
      return const _RangeConfig(bucketCount: 12, bucketDays: 30);
    }

    final totalDays = now.difference(startDate).inDays;
    debugPrint(
      '[getAllTimeConfig] registration=$startDate totalDays=$totalDays',
    );

    if (totalDays <= 12) {
      final count = totalDays > 0 ? totalDays : 1;
      return _RangeConfig(bucketCount: count, bucketDays: 1);
    }
    if (totalDays <= 84) {
      return _RangeConfig(
        bucketCount: (totalDays / 7).ceil(),
        bucketDays: 7,
      );
    }
    if (totalDays <= 365) {
      return const _RangeConfig(bucketCount: 12, bucketDays: 30);
    }

    final bucketDays = (totalDays / 12).ceil();
    return _RangeConfig(bucketCount: 12, bucketDays: bucketDays);
  }

  String _rangeLabel(String range) {
    switch (range) {
      case '4w':
        return '4 sav';
      case '12w':
        return '12 sav';
      case '3m':
        return '3 mėn';
      case '1y':
        return 'Metai';
      case 'all':
        return 'Visas';
      default:
        return range;
    }
  }

  String _rangeFullLabel(String range) {
    switch (range) {
      case '4w':
        return 'paskutines 4 sav.';
      case '12w':
        return 'paskutines 12 sav.';
      case '3m':
        return 'paskutinius 3 mėn.';
      case '1y':
        return 'paskutinius metus';
      case 'all':
        if (_registrationDate == null) return 'visą laikotarpį';
        final days = DateTime.now().difference(_registrationDate!).inDays;
        if (days < 30) return 'nuo registracijos ($days d.)';
        if (days < 365) {
          return 'nuo registracijos (${(days / 30).round()} mėn.)';
        }
        return 'nuo registracijos (${(days / 365).toStringAsFixed(1)} m.)';
      default:
        return range;
    }
  }

  String _formatBucketDate(DateTime from, int daysAgo) {
    final target = from.subtract(Duration(days: daysAgo));
    const months = [
      '',
      'sau',
      'vas',
      'kov',
      'bal',
      'geg',
      'birž',
      'liep',
      'rugp',
      'rugs',
      'spa',
      'lap',
      'gr',
    ];
    return '${months[target.month]} ${target.day}';
  }

  Widget _buildWinRateByMode() {
    final byMode = <String, Map<String, int>>{
      'blitz': {'wins': 0, 'losses': 0},
      'tournament': {'wins': 0, 'losses': 0},
      'training': {'wins': 0, 'losses': 0},
    };

    for (final m in _allMatches) {
      if (m.isBye) continue;
      if (!byMode.containsKey(m.mode)) continue;
      if (m.iWon) {
        byMode[m.mode]!['wins'] = byMode[m.mode]!['wins']! + 1;
      } else {
        byMode[m.mode]!['losses'] = byMode[m.mode]!['losses']! + 1;
      }
    }

    final entries = byMode.entries
        .where((e) => (e.value['wins']! + e.value['losses']!) > 0)
        .toList();

    if (entries.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'WIN RATE PAGAL MODE',
            style: TextStyle(
              color: QortColors.textSecondary,
              fontFamily: 'Anton',
              fontSize: 12,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          ...entries.map((e) {
            final wins = e.value['wins']!;
            final losses = e.value['losses']!;
            final total = wins + losses;
            final rate = total > 0 ? (wins / total * 100).round() : 0;

            late Color color;
            late String label;
            switch (e.key) {
              case 'blitz':
                color = QortDesignSystem.blitz;
                label = 'Blitz';
              case 'tournament':
                color = QortDesignSystem.competition;
                label = 'Turnyrai';
              case 'training':
                color = QortDesignSystem.training;
                label = 'Treniruotės';
              default:
                color = Colors.white;
                label = e.key;
            }

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 80,
                    child: Text(
                      label,
                      style: TextStyle(
                        color: color,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Container(
                      height: 8,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: rate / 100,
                        child: Container(
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$rate%',
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '($wins/$total)',
                    style: const TextStyle(
                      color: QortColors.textSecondary,
                      fontSize: 10,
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

  Widget _buildTopOpponents() {
    final opponents = <String, Map<String, dynamic>>{};

    for (final m in _filtered) {
      if (m.isBye) continue;

      opponents.putIfAbsent(
        m.opponentName,
        () => {
          'wins': 0,
          'losses': 0,
          'total': 0,
          'matches': <UnifiedMatch>[],
        },
      );

      (opponents[m.opponentName]!['matches'] as List<UnifiedMatch>).add(m);
      opponents[m.opponentName]!['total'] =
          (opponents[m.opponentName]!['total'] as int) + 1;

      if (m.iWon) {
        opponents[m.opponentName]!['wins'] =
            (opponents[m.opponentName]!['wins'] as int) + 1;
      } else {
        opponents[m.opponentName]!['losses'] =
            (opponents[m.opponentName]!['losses'] as int) + 1;
      }
    }

    final totalMatches = _filtered.where((m) => !m.isBye).length;
    final minMeetings = totalMatches >= 5 ? 2 : 1;

    final ranked = opponents.entries
        .where((e) => (e.value['total'] as int) >= minMeetings)
        .toList()
      ..sort(
        (a, b) => (b.value['total'] as int).compareTo(a.value['total'] as int),
      );

    if (ranked.isEmpty) return const SizedBox.shrink();

    const accent = Color(0xFFEF9F27);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'TOP VARŽOVAI',
                style: TextStyle(
                  color: QortColors.textSecondary,
                  fontFamily: 'Anton',
                  fontSize: 12,
                  letterSpacing: 1.5,
                ),
              ),
              const Spacer(),
              if (minMeetings > 1)
                Text(
                  'bent $minMeetings susitikimai',
                  style: const TextStyle(color: Colors.white38, fontSize: 9),
                ),
            ],
          ),
          const SizedBox(height: 12),
          ...ranked.map((e) {
            final wins = e.value['wins'] as int;
            final losses = e.value['losses'] as int;
            final total = e.value['total'] as int;
            final matches = e.value['matches'] as List<UnifiedMatch>;
            String? opponentId;
            for (final m in matches) {
              final id = m.opponentUserId;
              if (id != null && id.isNotEmpty) {
                opponentId = id;
                break;
              }
            }

            return InkWell(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => H2HScreen(
                    opponentName: e.key,
                    matches: matches,
                    opponentUserId: opponentId,
                  ),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Center(
                        child: Text(
                          '$total',
                          style: const TextStyle(
                            color: accent,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            fontFamily: 'Anton',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e.key,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$total susitikim${total == 1 ? 'as' : 'ai'}',
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      'W $wins',
                      style: const TextStyle(
                        color: Colors.green,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'L $losses',
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                    if (opponentId != null) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Profilis',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        icon: const Icon(
                          LucideIcons.user,
                          color: accent,
                          size: 16,
                        ),
                        onPressed: () => openUserProfile(context, opponentId),
                      ),
                    ],
                    const SizedBox(width: 4),
                    const Icon(
                      LucideIcons.chevronRight,
                      color: Colors.white38,
                      size: 14,
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildRecentForm() {
    final recent = _filtered.take(10).toList();
    if (recent.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: QortColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'PASKUTINIŲ 10 FORMA',
            style: TextStyle(
              color: QortColors.textSecondary,
              fontFamily: 'Anton',
              fontSize: 12,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: recent.map((m) {
              late Color c;
              late String letter;
              if (m.isBye) {
                c = Colors.grey;
                letter = 'B';
              } else if (m.iWon) {
                c = Colors.green;
                letter = 'W';
              } else {
                c = Colors.red;
                letter = 'L';
              }
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: InkWell(
                    onTap: () => _showMatchDetail(m),
                    borderRadius: BorderRadius.circular(4),
                    child: Container(
                      height: 30,
                      decoration: BoxDecoration(
                        color: c.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: c),
                      ),
                      child: Center(
                        child: Text(
                          letter,
                          style: TextStyle(
                            color: c,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

class _RangeConfig {
  final int bucketCount;
  final int bucketDays;

  const _RangeConfig({required this.bucketCount, required this.bucketDays});
}

class _ActivityLinePainter extends CustomPainter {
  final List<int> counts;
  final int maxValue;
  final Color color;
  final void Function(List<Offset>)? onPointsCalculated;

  _ActivityLinePainter({
    required this.counts,
    required this.maxValue,
    required this.color,
    this.onPointsCalculated,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (counts.isEmpty || maxValue == 0) return;

    final n = counts.length;
    if (n < 2) {
      final center = Offset(size.width / 2, size.height / 2);
      canvas.drawCircle(center, 6, Paint()..color = color);
      onPointsCalculated?.call([center]);
      return;
    }

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.05)
      ..strokeWidth = 0.5;
    for (var i = 1; i < 4; i++) {
      final y = (size.height / 4) * i;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: 0.4),
          color.withValues(alpha: 0.05),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height))
      ..style = PaintingStyle.fill;

    final fillPath = Path()..moveTo(0, size.height);
    final linePath = Path();
    final points = <Offset>[];

    for (var i = 0; i < n; i++) {
      final x = (i / (n - 1)) * size.width;
      final y = size.height - (counts[i] / maxValue) * size.height * 0.9;
      points.add(Offset(x, y));
    }

    onPointsCalculated?.call(List<Offset>.from(points));

    linePath.moveTo(points[0].dx, points[0].dy);
    fillPath.lineTo(points[0].dx, points[0].dy);

    for (var i = 0; i < points.length - 1; i++) {
      final p0 = points[i];
      final p1 = points[i + 1];
      final cp1 = Offset(p0.dx + (p1.dx - p0.dx) / 2, p0.dy);
      final cp2 = Offset(p0.dx + (p1.dx - p0.dx) / 2, p1.dy);
      linePath.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p1.dx, p1.dy);
      fillPath.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p1.dx, p1.dy);
    }

    fillPath
      ..lineTo(size.width, size.height)
      ..close();

    canvas.drawPath(fillPath, fillPaint);

    final linePaint = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(linePath, linePaint);

    final hitPaint = Paint()..color = color.withValues(alpha: 0.15);
    final dotPaint = Paint()..color = color;
    const labelStyle = TextStyle(
      color: Colors.white,
      fontSize: 9,
      fontWeight: FontWeight.bold,
    );

    for (var i = 0; i < n; i++) {
      if (counts[i] == 0) continue;

      // Didesnė liečiama / vizuali zona
      canvas.drawCircle(points[i], 10, hitPaint);
      canvas.drawCircle(points[i], 4, dotPaint);

      final tp = TextPainter(
        text: TextSpan(text: '${counts[i]}', style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(points[i].dx - tp.width / 2, points[i].dy - tp.height - 4),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ActivityLinePainter oldDelegate) {
    return oldDelegate.counts != counts ||
        oldDelegate.maxValue != maxValue ||
        oldDelegate.color != color;
  }
}
