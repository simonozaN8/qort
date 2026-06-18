import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/blitz_service.dart';

class LobbyScreen extends StatefulWidget {
  final String lobbyId;

  const LobbyScreen({super.key, required this.lobbyId});

  @override
  State<LobbyScreen> createState() => _LobbyScreenState();
}

class _LobbyScreenState extends State<LobbyScreen> {
  static const Color _blitz = Color(0xFFD946EF);

  Map<String, dynamic>? _lobby;
  bool _loading = true;

  RealtimeChannel? _participantsChannel;
  RealtimeChannel? _matchesChannel;

  @override
  void initState() {
    super.initState();
    _loadLobby();
    _subscribeToChanges();
  }

  @override
  void dispose() {
    _participantsChannel?.unsubscribe();
    _matchesChannel?.unsubscribe();
    super.dispose();
  }

  Future<void> _loadLobby() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final data = await BlitzService.loadLobbyDetail(widget.lobbyId);
      if (!mounted) return;
      setState(() {
        _lobby = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Klaida: $e')),
      );
    }
  }

  void _subscribeToChanges() {
    final client = Supabase.instance.client;

    _participantsChannel = client
        .channel('lobby_participants_${widget.lobbyId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'blitz_participants',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'lobby_id',
            value: widget.lobbyId,
          ),
          callback: (_) => _loadLobby(),
        )
        .subscribe();

    _matchesChannel = client
        .channel('lobby_matches_${widget.lobbyId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'matches',
          callback: (payload) {
            final newRecord = payload.newRecord;
            final matchDetails = newRecord['match_details'];
            if (matchDetails is Map &&
                matchDetails['lobby_id']?.toString() == widget.lobbyId) {
              _loadLobby();
            }
          },
        )
        .subscribe();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || _lobby == null) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator(color: _blitz)),
      );
    }

    final lobby = _lobby!;
    final participants = (lobby['participants'] as List?) ?? [];
    final matches = (lobby['matches'] as List?) ?? [];
    final maxTeams = (lobby['max_teams'] as num?)?.toInt() ?? 0;
    final status = lobby['status']?.toString() ?? 'open';
    final myId = Supabase.instance.client.auth.currentUser?.id;
    final isHost = lobby['host_id']?.toString() == myId;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          lobby['name']?.toString() ??
              '${lobby['sport']} · ${lobby['format']}',
          style: const TextStyle(fontFamily: 'Anton', letterSpacing: 1.2),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeaderCard(lobby, status),
            const SizedBox(height: 16),
            _buildJoinCodeCard(lobby['join_code']?.toString() ?? ''),
            const SizedBox(height: 24),
            _buildSection('DALYVIAI (${participants.length}/$maxTeams)'),
            const SizedBox(height: 8),
            ...participants.map(
              (p) => _buildParticipantRow(
                Map<String, dynamic>.from(p as Map),
                lobby['host_id'],
              ),
            ),
            if (participants.length < maxTeams)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Laukiama ${maxTeams - participants.length} dalyvių...',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
              ),
            const SizedBox(height: 24),
            if (isHost &&
                (status == 'open' || status == 'in_progress') &&
                participants.length >= 2)
              _buildStartMatchesButton(participants),
            const SizedBox(height: 24),
            if (matches.isNotEmpty) ...[
              _buildSection('MAČAI'),
              const SizedBox(height: 8),
              ...matches.map(
                (m) => _buildMatchCard(
                  Map<String, dynamic>.from(m as Map),
                  myId,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderCard(Map<String, dynamic> lobby, String status) {
    final statusColor = status == 'open'
        ? Colors.green
        : status == 'in_progress'
            ? Colors.orange
            : Colors.grey;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _blitz.withValues(alpha: 0.1),
        border: Border.all(color: _blitz.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  status.toUpperCase(),
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 10,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      lobby['visibility']?.toString() == 'closed'
                          ? LucideIcons.lock
                          : LucideIcons.eye,
                      color: Colors.white70,
                      size: 12,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      (lobby['visibility'] ?? 'open').toString().toUpperCase(),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontWeight: FontWeight.bold,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Text(
                '${lobby['sport']} · ${lobby['format']}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Iki ${lobby['matches_to_win']} laimėjimų',
            style: const TextStyle(color: Colors.white, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildJoinCodeCard(String joinCode) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.keyRound, color: _blitz),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'PRISIJUNGIMO KODAS',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 11,
                letterSpacing: 1.2,
              ),
            ),
          ),
          Text(
            joinCode,
            style: const TextStyle(
              color: _blitz,
              fontWeight: FontWeight.bold,
              fontSize: 22,
              fontFamily: 'monospace',
              letterSpacing: 2,
            ),
          ),
          IconButton(
            icon: const Icon(LucideIcons.copy, color: _blitz, size: 16),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: joinCode));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Kodas nukopijuotas')),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSection(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontFamily: 'Anton',
        color: _blitz,
        fontSize: 13,
        letterSpacing: 1.2,
      ),
    );
  }

  Widget _buildParticipantRow(Map<String, dynamic> p, dynamic hostId) {
    final user = (p['user'] as Map?) ?? {};
    final isHost = p['user_id']?.toString() == hostId?.toString();

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundImage: user['photo_url'] != null
                ? NetworkImage(user['photo_url'].toString())
                : null,
            backgroundColor: _blitz.withValues(alpha: 0.3),
            child: user['photo_url'] == null
                ? const Icon(LucideIcons.user, color: _blitz, size: 16)
                : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user['nickname']?.toString() ?? 'Anonimas',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  'BP: ${user['blitz_points'] ?? 0}',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ),
          if (isHost)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: _blitz.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                'HOST',
                style: TextStyle(
                  color: _blitz,
                  fontWeight: FontWeight.bold,
                  fontSize: 10,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStartMatchesButton(List participants) {
    return ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: _blitz,
        foregroundColor: Colors.black,
        padding: const EdgeInsets.symmetric(vertical: 14),
      ),
      icon: const Icon(LucideIcons.play),
      label: const Text(
        'PRADĖTI MAČUS',
        style: TextStyle(fontFamily: 'Anton', letterSpacing: 1.5),
      ),
      onPressed: () => _showMatchPicker(participants),
    );
  }

  Future<void> _showMatchPicker(List participants) async {
    String? p1Id;
    String? p2Id;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: const Text(
            'NAUJAS MAČAS',
            style: TextStyle(color: Colors.white),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButton<String>(
                value: p1Id,
                isExpanded: true,
                hint: const Text(
                  'Žaidėjas 1',
                  style: TextStyle(color: Colors.white54),
                ),
                dropdownColor: const Color(0xFF1A1A1A),
                items: participants.map<DropdownMenuItem<String>>((p) {
                  final row = Map<String, dynamic>.from(p as Map);
                  final user = (row['user'] as Map?) ?? {};
                  return DropdownMenuItem(
                    value: row['user_id']?.toString(),
                    child: Text(
                      user['nickname']?.toString() ?? '—',
                      style: const TextStyle(color: Colors.white),
                    ),
                  );
                }).toList(),
                onChanged: (v) => setSt(() => p1Id = v),
              ),
              const SizedBox(height: 12),
              DropdownButton<String>(
                value: p2Id,
                isExpanded: true,
                hint: const Text(
                  'Žaidėjas 2',
                  style: TextStyle(color: Colors.white54),
                ),
                dropdownColor: const Color(0xFF1A1A1A),
                items: participants.map<DropdownMenuItem<String>>((p) {
                  final row = Map<String, dynamic>.from(p as Map);
                  final user = (row['user'] as Map?) ?? {};
                  return DropdownMenuItem(
                    value: row['user_id']?.toString(),
                    child: Text(
                      user['nickname']?.toString() ?? '—',
                      style: const TextStyle(color: Colors.white),
                    ),
                  );
                }).toList(),
                onChanged: (v) => setSt(() => p2Id = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text(
                'Atšaukti',
                style: TextStyle(color: Colors.white70),
              ),
            ),
            ElevatedButton(
              onPressed: p1Id != null && p2Id != null && p1Id != p2Id
                  ? () async {
                      Navigator.pop(ctx);
                      await BlitzService.createBlitzMatch(
                        lobbyId: widget.lobbyId,
                        player1Id: p1Id!,
                        player2Id: p2Id!,
                      );
                      await _loadLobby();
                    }
                  : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: _blitz,
                foregroundColor: Colors.black,
              ),
              child: const Text('Pradėti'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMatchCard(Map<String, dynamic> match, String? myId) {
    final p1 = (match['player1'] as Map?) ?? {};
    final p2 = (match['player2'] as Map?) ?? {};
    final status = match['status']?.toString() ?? 'scheduled';
    final winnerId = match['winner_id']?.toString();
    final score1 = match['score_p1']?.toString();
    final score2 = match['score_p2']?.toString();
    final player1Id = match['player1_id']?.toString();
    final player2Id = match['player2_id']?.toString();

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: status == 'completed' ? Colors.green : Colors.orange,
          width: 0.5,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  p1['nickname']?.toString() ?? '—',
                  style: TextStyle(
                    color: winnerId == player1Id ? Colors.green : Colors.white,
                    fontWeight: winnerId == player1Id
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ),
              if (status == 'completed')
                Text(
                  '$score1 - $score2',
                  style: const TextStyle(
                    color: _blitz,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  p2['nickname']?.toString() ?? '—',
                  style: TextStyle(
                    color: winnerId == player2Id ? Colors.green : Colors.white,
                    fontWeight: winnerId == player2Id
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
          if (status != 'completed' &&
              myId != null &&
              (player1Id == myId || player2Id == myId))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextButton.icon(
                icon: const Icon(LucideIcons.check, size: 14, color: _blitz),
                label: const Text(
                  'Įvesti rezultatą',
                  style: TextStyle(color: _blitz, fontSize: 12),
                ),
                onPressed: () => _showResultDialog(match),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showResultDialog(Map<String, dynamic> match) async {
    final p1Score = TextEditingController();
    final p2Score = TextEditingController();
    final p1 = (match['player1'] as Map?) ?? {};
    final p2 = (match['player2'] as Map?) ?? {};

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text('REZULTATAS', style: TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    p1['nickname']?.toString() ?? '—',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                SizedBox(
                  width: 60,
                  child: TextField(
                    controller: p1Score,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(color: Colors.white, fontSize: 20),
                    textAlign: TextAlign.center,
                    decoration:
                        const InputDecoration(border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    p2['nickname']?.toString() ?? '—',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                SizedBox(
                  width: 60,
                  child: TextField(
                    controller: p2Score,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(color: Colors.white, fontSize: 20),
                    textAlign: TextAlign.center,
                    decoration:
                        const InputDecoration(border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'Atšaukti',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          ElevatedButton(
            onPressed: () async {
              final s1 = int.tryParse(p1Score.text) ?? 0;
              final s2 = int.tryParse(p2Score.text) ?? 0;
              if (s1 == s2) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Negali būti lygiosios')),
                );
                return;
              }
              final winnerId =
                  s1 > s2 ? match['player1_id'] : match['player2_id'];
              Navigator.pop(ctx);

              try {
                await BlitzService.submitBlitzMatchResult(
                  matchId: match['id'].toString(),
                  winnerId: winnerId.toString(),
                  scoreP1: s1.toString(),
                  scoreP2: s2.toString(),
                );
                await _loadLobby();
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Klaida: $e')),
                );
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: _blitz,
              foregroundColor: Colors.black,
            ),
            child: const Text('Patvirtinti'),
          ),
        ],
      ),
    );
  }
}
