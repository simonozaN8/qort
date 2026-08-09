import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/blitz_service.dart';
import '../../core/utils/display_names.dart';
import 'lobby_screen.dart';

/// Vartotojo Blitz istorija + bendra statistika.
class BlitzHistoryScreen extends StatefulWidget {
  final String userId;

  const BlitzHistoryScreen({super.key, required this.userId});

  @override
  State<BlitzHistoryScreen> createState() => _BlitzHistoryScreenState();
}

class _BlitzHistoryScreenState extends State<BlitzHistoryScreen> {
  static const _blitz = Color(0xFFD946EF);

  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _historyLobbies = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);

    try {
      final stats = await BlitzService.getUserBlitzStats(widget.userId);
      final client = Supabase.instance.client;

      final asHost = await client
          .from('blitz_lobbies')
          .select(
            '*, host:host_id(nickname, name, surname), '
            'blitz_participants(count)',
          )
          .eq('host_id', widget.userId)
          .order('created_at', ascending: false);

      final asParticipant = await client
          .from('blitz_participants')
          .select(
            'lobby:lobby_id(*, host:host_id(nickname, name, surname), '
            'blitz_participants(count))',
          )
          .eq('user_id', widget.userId);

      final all = <String, Map<String, dynamic>>{};

      for (final raw in (asHost as List)) {
        final l = Map<String, dynamic>.from(raw as Map);
        final id = l['id']?.toString();
        if (id != null) all[id] = l;
      }

      for (final raw in (asParticipant as List)) {
        final entry = Map<String, dynamic>.from(raw as Map);
        final lobbyRaw = entry['lobby'];
        if (lobbyRaw is Map) {
          final l = Map<String, dynamic>.from(lobbyRaw);
          final id = l['id']?.toString();
          if (id != null) all[id] = l;
        }
      }

      final list = all.values.toList()
        ..sort(
          (a, b) => (b['created_at']?.toString() ?? '')
              .compareTo(a['created_at']?.toString() ?? ''),
        );

      if (!mounted) return;
      setState(() {
        _stats = stats;
        _historyLobbies = list;
        _loading = false;
      });
    } catch (e) {
      debugPrint('BlitzHistory load: $e');
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text(
          'MANO BLITZ',
          style: TextStyle(fontFamily: 'Anton', letterSpacing: 2),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _blitz))
          : RefreshIndicator(
              color: _blitz,
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _buildStatsCard(),
                  const SizedBox(height: 24),
                  const Text(
                    'ISTORIJA',
                    style: TextStyle(
                      color: _blitz,
                      fontFamily: 'Anton',
                      fontSize: 14,
                      letterSpacing: 2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_historyLobbies.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(
                        child: Text(
                          'Dar nėra Blitz istorijos',
                          style: TextStyle(color: Colors.white54),
                        ),
                      ),
                    )
                  else
                    ..._historyLobbies.map(_buildHistoryCard),
                ],
              ),
            ),
    );
  }

  Widget _buildStatsCard() {
    if (_stats == null) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            _blitz.withValues(alpha: 0.15),
            Colors.transparent,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _blitz.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(LucideIcons.zap, color: _blitz, size: 18),
              SizedBox(width: 8),
              Text(
                'BENDRA STATISTIKA',
                style: TextStyle(
                  color: _blitz,
                  fontFamily: 'Anton',
                  fontSize: 13,
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _statBadge(
                '${_stats?['organized'] ?? 0}',
                'Organizuota',
                Colors.orange,
              ),
              _statBadge(
                '${_stats?['matches_won'] ?? 0}',
                'Laimėta',
                Colors.green,
              ),
              _statBadge(
                '${_stats?['matches_lost'] ?? 0}',
                'Pralaimėta',
                Colors.red,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statBadge(String value, String label, Color color) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 28,
            fontFamily: 'Anton',
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 11),
        ),
      ],
    );
  }

  Widget _buildHistoryCard(Map<String, dynamic> lobby) {
    final name = lobby['name']?.toString();
    final sport = lobby['sport']?.toString() ?? '';
    final format = lobby['format']?.toString() ?? '';
    final title =
        (name != null && name.isNotEmpty) ? name : '$sport $format';
    final endDate = lobby['end_date']?.toString();
    final isEnded = endDate != null &&
        (DateTime.tryParse(endDate)?.isBefore(DateTime.now()) ?? false);
    final host = lobby['host'] as Map?;
    final hostName = DisplayNames.shortFromMap(
      host == null ? null : Map<String, dynamic>.from(host),
    );
    final lobbyId = lobby['id']?.toString();

    return InkWell(
      onTap: lobbyId == null
          ? null
          : () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => LobbyScreen(lobbyId: lobbyId),
                ),
              ),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white12),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: _blitz.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(
                isEnded ? LucideIcons.trophy : LucideIcons.play,
                color: _blitz,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$hostName · $sport · $format',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            const Icon(LucideIcons.chevronRight, color: Colors.white38, size: 16),
          ],
        ),
      ),
    );
  }
}
