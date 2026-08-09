import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/user_stats_service.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_design_system.dart';
import 'open_user_profile.dart';

/// Head-to-head istorija prieš konkretų varžovą.
class H2HScreen extends StatefulWidget {
  final String opponentName;
  final List<UnifiedMatch> matches;
  final String? opponentUserId;

  const H2HScreen({
    super.key,
    required this.opponentName,
    required this.matches,
    this.opponentUserId,
  });

  @override
  State<H2HScreen> createState() => _H2HScreenState();
}

class _H2HScreenState extends State<H2HScreen> {
  String? _profileId;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _profileId = _resolveFromProps();
    if (_profileId == null) {
      _lookupByNickname();
    }
  }

  String? _resolveFromProps() {
    if (widget.opponentUserId != null && widget.opponentUserId!.isNotEmpty) {
      return widget.opponentUserId;
    }
    for (final m in widget.matches) {
      if (m.opponentUserId != null && m.opponentUserId!.isNotEmpty) {
        return m.opponentUserId;
      }
    }
    return null;
  }

  Future<void> _lookupByNickname() async {
    final nick = widget.opponentName.trim();
    if (nick.isEmpty || nick == 'Nežinomas') return;
    setState(() => _resolving = true);
    try {
      final row = await Supabase.instance.client
          .from('profiles')
          .select('id')
          .eq('nickname', nick)
          .maybeSingle();
      if (!mounted) return;
      final id = row?['id']?.toString();
      if (id != null && id.isNotEmpty) {
        setState(() => _profileId = id);
      }
    } catch (e) {
      debugPrint('H2H nickname lookup failed: $e');
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _openProfile() async {
    if (_profileId != null) {
      await openUserProfile(context, _profileId);
      return;
    }
    if (_resolving) return;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Nepavyko rasti šio varžovo profilio')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sortedMatches = List<UnifiedMatch>.from(widget.matches)
      ..sort((a, b) => b.completedAt.compareTo(a.completedAt));

    final wins = sortedMatches.where((m) => m.iWon && !m.isBye).length;
    final losses = sortedMatches.where((m) => !m.iWon && !m.isBye).length;
    final total = wins + losses;
    final winRate = total > 0 ? (wins / total * 100).round() : 0;

    String? currentStreak;
    if (sortedMatches.isNotEmpty) {
      final firstWon = sortedMatches.first.iWon;
      var streakLen = 1;
      for (var i = 1; i < sortedMatches.length; i++) {
        if (sortedMatches[i].isBye) continue;
        if (sortedMatches[i].iWon == firstWon) {
          streakLen++;
        } else {
          break;
        }
      }
      currentStreak = firstWon
          ? '$streakLen laimėjimai iš eilės'
          : '$streakLen pralaimėjimai iš eilės';
    }

    const accent = Color(0xFFEF9F27);

    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        elevation: 0,
        title: GestureDetector(
          onTap: _profileId != null ? _openProfile : null,
          behavior: HitTestBehavior.opaque,
          child: Text(
            'VS ${widget.opponentName.toUpperCase()}',
            style: TextStyle(
              fontFamily: 'Anton',
              letterSpacing: 2,
              fontSize: 16,
              color: _profileId != null
                  ? const Color(0xFFEF9F27)
                  : QortColors.textPrimary,
              decoration: _profileId != null
                  ? TextDecoration.underline
                  : TextDecoration.none,
              decorationColor: const Color(0xFFEF9F27).withValues(alpha: 0.5),
            ),
          ),
        ),
        actions: [
          if (_resolving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              tooltip: _profileId != null
                  ? 'Peržiūrėti profilį'
                  : 'Profilis nerastas',
              icon: Icon(
                LucideIcons.user,
                color: _profileId != null
                    ? const Color(0xFFEF9F27)
                    : Colors.white38,
              ),
              onPressed: _openProfile,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_profileId != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: OutlinedButton.icon(
                onPressed: _openProfile,
                icon: const Icon(LucideIcons.user, size: 16),
                label: Text('Profilis: ${widget.opponentName}'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFEF9F27),
                  side: BorderSide(
                    color: const Color(0xFFEF9F27).withValues(alpha: 0.5),
                  ),
                ),
              ),
            ),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  accent.withValues(alpha: 0.15),
                  Colors.transparent,
                ],
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: accent.withValues(alpha: 0.4)),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _statBox('$total', 'Susitikimai', Colors.white),
                    _statBox('$wins', 'Laimėta', Colors.green),
                    _statBox('$losses', 'Pralaimėta', Colors.red),
                    _statBox('$winRate%', 'Win rate', accent),
                  ],
                ),
                if (currentStreak != null && sortedMatches.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: sortedMatches.first.iWon
                          ? Colors.green.withValues(alpha: 0.15)
                          : Colors.red.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: sortedMatches.first.iWon
                            ? Colors.green
                            : Colors.red,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          sortedMatches.first.iWon
                              ? LucideIcons.flame
                              : LucideIcons.trendingDown,
                          color: sortedMatches.first.iWon
                              ? Colors.green
                              : Colors.red,
                          size: 14,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          currentStreak,
                          style: TextStyle(
                            color: sortedMatches.first.iWon
                                ? Colors.green
                                : Colors.red,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          _buildModeBreakdown(sortedMatches),
          const SizedBox(height: 20),
          const Text(
            'ISTORIJA',
            style: TextStyle(
              color: accent,
              fontFamily: 'Anton',
              fontSize: 14,
              letterSpacing: 2,
            ),
          ),
          const SizedBox(height: 12),
          ...sortedMatches.map(_buildMatchCard),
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
          style: const TextStyle(color: Colors.white54, fontSize: 10),
        ),
      ],
    );
  }

  Widget _buildModeBreakdown(List<UnifiedMatch> matches) {
    final byMode = <String, Map<String, int>>{};

    for (final m in matches) {
      if (m.isBye) continue;
      byMode.putIfAbsent(m.mode, () => {'wins': 0, 'losses': 0});
      if (m.iWon) {
        byMode[m.mode]!['wins'] = byMode[m.mode]!['wins']! + 1;
      } else {
        byMode[m.mode]!['losses'] = byMode[m.mode]!['losses']! + 1;
      }
    }

    if (byMode.isEmpty) return const SizedBox.shrink();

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
            'PAGAL MODĄ',
            style: TextStyle(
              color: QortColors.textSecondary,
              fontFamily: 'Anton',
              fontSize: 12,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          ...byMode.entries.map((e) {
            final wins = e.value['wins']!;
            final losses = e.value['losses']!;
            final total = wins + losses;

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
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Container(width: 4, height: 24, color: color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: color,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Text(
                    '$total mačai',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'W $wins',
                    style: const TextStyle(
                      color: Colors.green,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'L $losses',
                    style: const TextStyle(color: Colors.red, fontSize: 12),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildMatchCard(UnifiedMatch m) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: m.modeColor.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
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
                    letterSpacing: 1.0,
                  ),
                ),
              ),
              if (m.tournamentName != null) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    m.tournamentName!,
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ] else
                const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: (m.isBye
                          ? Colors.grey
                          : (m.iWon ? Colors.green : Colors.red))
                      .withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  m.isBye ? 'B' : (m.iWon ? 'W' : 'L'),
                  style: TextStyle(
                    color: m.isBye
                        ? Colors.grey
                        : (m.iWon ? Colors.green : Colors.red),
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (m.myTeamName != null)
            Text(
              '${m.myTeamName} vs varžovai',
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 11,
                fontStyle: FontStyle.italic,
              ),
            ),
          const SizedBox(height: 2),
          Text(
            m.scoreStr,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              if (m.sport != null) ...[
                Text(
                  m.sport!,
                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                ),
                const SizedBox(width: 8),
                const Text(
                  '·',
                  style: TextStyle(color: Colors.white38, fontSize: 10),
                ),
                const SizedBox(width: 8),
              ],
              Text(
                _formatDate(m.completedAt),
                style: const TextStyle(color: Colors.white54, fontSize: 10),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime d) {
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
    return '${local.day} ${months[local.month]} ${local.year}';
  }
}
