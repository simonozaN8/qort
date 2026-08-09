import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/user_stats_service.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_design_system.dart';
import '../../core/theme/qort_palette_extension.dart';

/// Vienas rezultatai ekranas — visi mode su filtrais (be tab'ų).
class MyResultsScreen extends StatefulWidget {
  /// Optional: auth user jei null.
  final String? userId;

  /// Pradinis mode filtras: all / training / blitz / tournament / external
  final String initialMode;

  const MyResultsScreen({
    super.key,
    this.userId,
    this.initialMode = 'all',
    @Deprecated('Use initialMode instead') int initialTab = 0,
  }) : _legacyTab = initialTab;

  final int _legacyTab;

  @override
  State<MyResultsScreen> createState() => _MyResultsScreenState();
}

class _MyResultsScreenState extends State<MyResultsScreen> {
  List<UnifiedMatch> _all = [];
  bool _loading = true;

  late String _filterMode;
  String _filterSport = 'all';
  String _filterRange = 'all';

  static const _accent = Color(0xFFEF9F27);
  static const _externalColor = Color(0xFFD85A30);

  @override
  void initState() {
    super.initState();
    _filterMode = _resolveInitialMode();
    UserStatsService.invalidateCache();
    _load();
  }

  String _resolveInitialMode() {
    if (widget.initialMode != 'all') return widget.initialMode;
    // Legacy: initialTab 2 buvo Išoriniai (po Turnyrai pašalinimo)
    // ignore: deprecated_member_use_from_same_package
    if (widget._legacyTab == 2) return 'external';
    // ignore: deprecated_member_use_from_same_package
    if (widget._legacyTab == 1) return 'blitz';
    return 'all';
  }

  Future<void> _load({bool forceRefresh = false}) async {
    if (forceRefresh) UserStatsService.invalidateCache();
    if (_all.isEmpty && mounted) setState(() => _loading = true);

    try {
      final userId = widget.userId ??
          Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final all = await UserStatsService.getAllUserMatches(userId);
      if (mounted) {
        setState(() {
          _all = all;
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('MyResults load error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  List<UnifiedMatch> get _filtered {
    final now = DateTime.now();
    return _all.where((m) {
      if (_filterMode != 'all' && m.mode != _filterMode) return false;
      if (_filterSport != 'all' && m.sport != _filterSport) return false;
      if (_filterRange != 'all') {
        final days = now.difference(m.completedAt).inDays;
        if (_filterRange == '30d' && days > 30) return false;
        if (_filterRange == '90d' && days > 90) return false;
        if (_filterRange == '1y' && days > 365) return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;

    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(
        backgroundColor: p.surface,
        elevation: 0,
        iconTheme: IconThemeData(color: p.textPrimary),
        title: const Text(
          'MANO REZULTATAI',
          style: TextStyle(
            fontFamily: 'Anton',
            letterSpacing: 2,
            fontSize: 16,
            color: QortColors.textPrimary,
          ),
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: _accent),
            )
          : Column(
              children: [
                _buildFiltersBar(),
                _buildMiniStats(),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => _load(forceRefresh: true),
                    child: _filtered.isEmpty
                        ? ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [
                              SizedBox(
                                height:
                                    MediaQuery.of(context).size.height * 0.4,
                                child: const Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        LucideIcons.inbox,
                                        color: Colors.white24,
                                        size: 48,
                                      ),
                                      SizedBox(height: 12),
                                      Text(
                                        'Nėra rezultatų pagal filtrus',
                                        style: TextStyle(color: Colors.white54),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            itemCount: _filtered.length,
                            itemBuilder: (_, i) => _MatchRow(
                              match: _filtered[i],
                              onTap: () => _showMatchDetail(_filtered[i]),
                            ),
                          ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildFiltersBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _filterChip(
              'Visi',
              'all',
              _filterMode,
              (v) => setState(() => _filterMode = v),
              null,
            ),
            _filterChip(
              'Treniruotės',
              'training',
              _filterMode,
              (v) => setState(() => _filterMode = v),
              QortDesignSystem.training,
            ),
            _filterChip(
              'Blitz',
              'blitz',
              _filterMode,
              (v) => setState(() => _filterMode = v),
              QortDesignSystem.blitz,
            ),
            _filterChip(
              'Turnyrai',
              'tournament',
              _filterMode,
              (v) => setState(() => _filterMode = v),
              QortDesignSystem.competition,
            ),
            _filterChip(
              'Išoriniai',
              'external',
              _filterMode,
              (v) => setState(() => _filterMode = v),
              _externalColor,
            ),
            Container(
              width: 1,
              height: 20,
              color: Colors.white12,
              margin: const EdgeInsets.symmetric(horizontal: 8),
            ),
            ..._buildSportChips(),
            Container(
              width: 1,
              height: 20,
              color: Colors.white12,
              margin: const EdgeInsets.symmetric(horizontal: 8),
            ),
            _filterChip(
              'Visi laikai',
              'all',
              _filterRange,
              (v) => setState(() => _filterRange = v),
              null,
            ),
            _filterChip(
              '30 d.',
              '30d',
              _filterRange,
              (v) => setState(() => _filterRange = v),
              null,
            ),
            _filterChip(
              '90 d.',
              '90d',
              _filterRange,
              (v) => setState(() => _filterRange = v),
              null,
            ),
            _filterChip(
              'Metai',
              '1y',
              _filterRange,
              (v) => setState(() => _filterRange = v),
              null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(
    String label,
    String id,
    String current,
    ValueChanged<String> onTap,
    Color? color,
  ) {
    final selected = current == id;
    final activeColor = color ?? _accent;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: InkWell(
        onTap: () => onTap(id),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? activeColor.withValues(alpha: 0.3)
                : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? activeColor : Colors.white24,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? activeColor : Colors.white70,
              fontSize: 11,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildSportChips() {
    final sports = _all
        .map((m) => m.sport)
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final result = <Widget>[
      _filterChip(
        'Visi sportai',
        'all',
        _filterSport,
        (v) => setState(() => _filterSport = v),
        null,
      ),
    ];
    for (final s in sports) {
      result.add(
        _filterChip(
          s,
          s,
          _filterSport,
          (v) => setState(() => _filterSport = v),
          null,
        ),
      );
    }
    return result;
  }

  Widget _buildMiniStats() {
    final filtered = _filtered;
    final wins = filtered.where((m) => m.iWon && !m.isBye).length;
    final losses = filtered.where((m) => !m.iWon && !m.isBye).length;
    final total = wins + losses;
    final winRate = total > 0 ? (wins / total * 100).round() : 0;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _statMini('${filtered.length}', 'Mačų', Colors.white),
          _statMini('$wins', 'Laimėta', Colors.green),
          _statMini('$losses', 'Pralaimėta', Colors.red),
          _statMini('$winRate%', 'Win rate', _accent),
        ],
      ),
    );
  }

  Widget _statMini(String value, String label, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 20,
            fontWeight: FontWeight.bold,
            fontFamily: 'Anton',
          ),
        ),
        Text(
          label,
          style: const TextStyle(color: Colors.white54, fontSize: 10),
        ),
      ],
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
                      icon: const Icon(
                        LucideIcons.x,
                        color: Colors.white54,
                        size: 20,
                      ),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: (m.isBye
                              ? Colors.grey
                              : (m.iWon ? Colors.green : Colors.red))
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
                          ? 'BYE'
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
                _detailRow(LucideIcons.user, 'Varžovas', m.opponentName),
                if (m.myTeamName != null)
                  _detailRow(
                    LucideIcons.users,
                    'Mano komanda',
                    m.myTeamName!,
                  ),
                if (m.sport != null)
                  _detailRow(LucideIcons.trophy, 'Sportas', m.sport!),
                if (m.tournamentName != null)
                  _detailRow(
                    LucideIcons.medal,
                    'Turnyras',
                    m.tournamentName!,
                  ),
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
    return '${local.day} ${months[local.month]} ${local.year}';
  }
}

class _MatchRow extends StatelessWidget {
  final UnifiedMatch match;
  final VoidCallback onTap;

  const _MatchRow({required this.match, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final m = match;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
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
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
                const SizedBox(width: 6),
                if (m.sport != null)
                  Text(
                    m.sport!,
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                const Spacer(),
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
                      fontSize: 14,
                    ),
                  )
                else
                  const Text(
                    'L',
                    style: TextStyle(
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
              ],
            ),
            if (m.tournamentName != null) ...[
              const SizedBox(height: 4),
              Text(
                m.tournamentName!,
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 10,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
            const SizedBox(height: 6),
            if (m.myTeamName != null)
              Text(
                '${m.myTeamName} vs ${m.opponentName}',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                ),
              )
            else
              Text(
                'vs ${m.opponentName}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            const SizedBox(height: 4),
            Text(
              m.scoreStr,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 4),
            Text(
              _formatDate(m.completedAt),
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime d) {
    final local = d.toLocal();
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
    return '${local.day} ${months[local.month]}. ${local.year}';
  }
}
