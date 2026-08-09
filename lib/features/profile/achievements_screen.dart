import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/services/achievement_service.dart';

class AchievementsScreen extends StatefulWidget {
  final String userId;
  const AchievementsScreen({super.key, required this.userId});

  @override
  State<AchievementsScreen> createState() => _AchievementsScreenState();
}

class _AchievementsScreenState extends State<AchievementsScreen> {
  List<Map<String, dynamic>> _achievements = [];
  bool _loading = true;
  String _filter = 'all'; // all / unlocked / locked

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await AchievementService.checkAndUnlock(widget.userId);
      final all = await AchievementService.getAllAchievements(widget.userId);
      if (!mounted) return;
      setState(() {
        _achievements = all;
        _loading = false;
      });
    } catch (e) {
      debugPrint('Achievements load error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _filtered {
    if (_filter == 'all') return _achievements;
    if (_filter == 'unlocked') {
      return _achievements.where((a) => a['out_unlocked'] == true).toList();
    }
    return _achievements.where((a) => a['out_unlocked'] != true).toList();
  }

  Map<String, List<Map<String, dynamic>>> get _byCategory {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final a in _filtered) {
      final cat = a['out_category']?.toString() ?? 'other';
      grouped.putIfAbsent(cat, () => []).add(a);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final unlockedCount =
        _achievements.where((a) => a['out_unlocked'] == true).length;
    final total = _achievements.length;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text(
          'APDOVANOJIMAI',
          style: TextStyle(
            fontFamily: 'Anton',
            letterSpacing: 2,
            fontSize: 16,
            color: Colors.white,
          ),
        ),
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: Color(0xFFEF9F27)),
            )
          : Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _statBox(
                        '$unlockedCount',
                        'Atrakinti',
                        const Color(0xFFEF9F27),
                      ),
                      _statBox(
                        '${total - unlockedCount}',
                        'Užrakinti',
                        Colors.white54,
                      ),
                      _statBox(
                        '${total > 0 ? (unlockedCount / total * 100).round() : 0}%',
                        'Progresas',
                        Colors.green,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      _filterChip('Visi', 'all'),
                      const SizedBox(width: 6),
                      _filterChip('Atrakinti', 'unlocked'),
                      const SizedBox(width: 6),
                      _filterChip('Užrakinti', 'locked'),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _load,
                    color: const Color(0xFFEF9F27),
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: _byCategory.entries.expand((entry) {
                        return [
                          Padding(
                            padding: const EdgeInsets.only(top: 8, bottom: 8),
                            child: Text(
                              _categoryLabel(entry.key),
                              style: const TextStyle(
                                color: Colors.white54,
                                fontFamily: 'Anton',
                                fontSize: 12,
                                letterSpacing: 1.5,
                              ),
                            ),
                          ),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final int cross;
                              if (constraints.maxWidth < 400) {
                                cross = 3;
                              } else if (constraints.maxWidth < 600) {
                                cross = 4;
                              } else if (constraints.maxWidth < 900) {
                                cross = 5;
                              } else {
                                cross = 6;
                              }

                              return GridView.count(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                crossAxisCount: cross,
                                childAspectRatio: 0.85,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                                children: entry.value
                                    .map(_buildAchievementCard)
                                    .toList(),
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                        ];
                      }).toList(),
                    ),
                  ),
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
            fontSize: 28,
            fontFamily: 'Anton',
          ),
        ),
        Text(
          label,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
      ],
    );
  }

  Widget _filterChip(String label, String id) {
    final selected = _filter == id;
    return InkWell(
      onTap: () => setState(() => _filter = id),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFEF9F27).withValues(alpha: 0.3)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? const Color(0xFFEF9F27) : Colors.white24,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? const Color(0xFFEF9F27) : Colors.white70,
            fontSize: 11,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  String _categoryLabel(String cat) {
    switch (cat) {
      case 'onboarding':
        return 'PRADŽIA';
      case 'milestones':
        return 'MILESTONES';
      case 'volume':
        return 'AKTYVUMAS';
      case 'streaks':
        return 'STREAK';
      case 'tournaments':
        return 'TURNYRAI';
      case 'blitz':
        return 'BLITZ';
      case 'variety':
        return 'ĮVAIROVĖ';
      case 'points':
        return 'TAŠKAI';
      case 'level':
        return 'LYGIS';
      default:
        return cat.toUpperCase();
    }
  }

  IconData _iconForName(String name) {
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

  Color _tierColor(String tier) {
    switch (tier) {
      case 'gold':
        return const Color(0xFFFFD700);
      case 'silver':
        return const Color(0xFFC0C0C0);
      case 'bronze':
        return const Color(0xFFCD7F32);
      default:
        return Colors.grey;
    }
  }

  Widget _buildAchievementCard(Map<String, dynamic> a) {
    final unlocked = a['out_unlocked'] == true;
    final tier = a['out_tier']?.toString() ?? 'bronze';
    final tierColor = _tierColor(tier);
    final iconName = a['out_icon']?.toString() ?? 'award';

    final progressCurrent = _asInt(a['out_progress_current']);
    final progressNeeded = _asInt(a['out_progress_needed'], 1);
    final progressPercent = progressNeeded > 0
        ? (progressCurrent / progressNeeded).clamp(0.0, 1.0)
        : 0.0;

    return InkWell(
      onTap: () => _showAchievementDetail(a),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: unlocked
              ? tierColor.withValues(alpha: 0.1)
              : Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: unlocked ? tierColor : Colors.white12,
            width: unlocked ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: unlocked
                    ? tierColor.withValues(alpha: 0.2)
                    : Colors.white.withValues(alpha: 0.05),
                shape: BoxShape.circle,
              ),
              child: Icon(
                _iconForName(iconName),
                color: unlocked ? tierColor : Colors.white38,
                size: 18,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              a['out_name']?.toString() ?? '',
              style: TextStyle(
                color: unlocked ? Colors.white : Colors.white54,
                fontSize: 9,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (!unlocked && progressNeeded > 1) ...[
              const SizedBox(height: 4),
              Container(
                height: 3,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(2),
                ),
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: progressPercent,
                  child: Container(
                    decoration: BoxDecoration(
                      color: progressPercent > 0
                          ? tierColor.withValues(alpha: 0.6)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '$progressCurrent / $progressNeeded',
                style: const TextStyle(color: Colors.white54, fontSize: 8),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showAchievementDetail(Map<String, dynamic> a) {
    final unlocked = a['out_unlocked'] == true;
    final tier = a['out_tier']?.toString() ?? 'bronze';
    final tierColor = _tierColor(tier);
    final rewardXp = _asInt(a['out_reward_xp']);

    final progressCurrent = _asInt(a['out_progress_current']);
    final progressNeeded = _asInt(a['out_progress_needed'], 1);
    final progressPercent = progressNeeded > 0
        ? (progressCurrent / progressNeeded).clamp(0.0, 1.0)
        : 0.0;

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
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: unlocked
                      ? tierColor.withValues(alpha: 0.2)
                      : Colors.white.withValues(alpha: 0.05),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _iconForName(a['out_icon']?.toString() ?? 'award'),
                  color: unlocked ? tierColor : Colors.white38,
                  size: 48,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                a['out_name']?.toString() ?? '',
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'Anton',
                  fontSize: 20,
                  letterSpacing: 1.5,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: tierColor.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _tierLabel(tier),
                  style: TextStyle(
                    color: tierColor,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.0,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                a['out_description']?.toString() ?? '',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              if (!unlocked && progressNeeded > 1) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'PROGRESAS',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 10,
                              fontFamily: 'Anton',
                              letterSpacing: 1.2,
                            ),
                          ),
                          Text(
                            '$progressCurrent / $progressNeeded',
                            style: TextStyle(
                              color: tierColor,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: progressPercent,
                          child: Container(
                            decoration: BoxDecoration(
                              color: tierColor,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        progressPercent >= 1.0
                            ? 'Pasiektas - atrakinama tuoj pat!'
                            : 'Liko: ${progressNeeded - progressCurrent}',
                        style: TextStyle(
                          color: progressPercent >= 1.0
                              ? Colors.green
                              : Colors.white54,
                          fontSize: 10,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (rewardXp > 0) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF9F27).withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFFEF9F27).withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        LucideIcons.star,
                        color: Color(0xFFEF9F27),
                        size: 14,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '+$rewardXp XP',
                        style: const TextStyle(
                          color: Color(0xFFEF9F27),
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (unlocked && a['out_unlocked_at'] != null)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(LucideIcons.check, color: Colors.green, size: 14),
                    const SizedBox(width: 6),
                    Text(
                      'Atrakinta ${_formatDate(a['out_unlocked_at'].toString())}',
                      style:
                          const TextStyle(color: Colors.green, fontSize: 11),
                    ),
                  ],
                )
              else if (progressPercent >= 1.0)
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(LucideIcons.gift, color: Colors.orange, size: 14),
                    SizedBox(width: 6),
                    Text(
                      'Pasiektas - atrakinama',
                      style: TextStyle(color: Colors.orange, fontSize: 11),
                    ),
                  ],
                )
              else
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(LucideIcons.lock, color: Colors.white38, size: 14),
                    SizedBox(width: 6),
                    Text(
                      'Užrakinta',
                      style: TextStyle(color: Colors.white38, fontSize: 11),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  int _asInt(dynamic v, [int fallback = 0]) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  String _tierLabel(String tier) {
    switch (tier) {
      case 'gold':
        return 'AUKSAS';
      case 'silver':
        return 'SIDABRAS';
      case 'bronze':
        return 'BRONZA';
      default:
        return tier.toUpperCase();
    }
  }

  String _formatDate(String iso) {
    try {
      final d = DateTime.parse(iso).toLocal();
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
      return '${d.day} ${months[d.month]} ${d.year}';
    } catch (_) {
      return '';
    }
  }
}
