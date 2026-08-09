import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/blitz_service.dart';
import '../../core/services/points_award_service.dart';
import '../../core/utils/display_names.dart';
import '../profile/open_user_profile.dart';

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
  bool _isSuperAdmin = false;
  bool _generatingMatches = false;

  RealtimeChannel? _participantsChannel;
  RealtimeChannel? _matchesChannel;
  RealtimeChannel? _teamsChannel;

  bool get _isBeforeStart {
    final startStr = _lobby?['start_date']?.toString();
    if (startStr == null || startStr.isEmpty) return false;
    final start = DateTime.parse(startStr).toLocal();
    return DateTime.now().isBefore(start);
  }

  Duration? get _timeUntilStart {
    final startStr = _lobby?['start_date']?.toString();
    if (startStr == null || startStr.isEmpty) return null;
    final start = DateTime.parse(startStr).toLocal();
    final now = DateTime.now();
    if (!now.isBefore(start)) return null;
    return start.difference(now);
  }

  @override
  void initState() {
    super.initState();
    _checkSuperAdmin();
    _loadLobby();
    _subscribeToChanges();
  }

  @override
  void dispose() {
    _participantsChannel?.unsubscribe();
    _matchesChannel?.unsubscribe();
    _teamsChannel?.unsubscribe();
    super.dispose();
  }

  Future<void> _checkSuperAdmin() async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) {
      debugPrint('checkSuperAdmin: nėra auth user');
      return;
    }

    try {
      final result = await Supabase.instance.client
          .from('profiles')
          .select('is_super_admin')
          .eq('id', userId)
          .maybeSingle();

      final isSuperAdmin = result?['is_super_admin'] == true;
      debugPrint(
        'checkSuperAdmin: user=$userId raw=${result?['is_super_admin']} → $isSuperAdmin',
      );

      if (!mounted) return;
      setState(() {
        _isSuperAdmin = isSuperAdmin;
      });
    } catch (e) {
      debugPrint('checkSuperAdmin failed: $e');
    }
  }

  Future<void> _loadLobby() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final data = await BlitzService.loadLobbyDetail(widget.lobbyId);

      // Super admin flag – tame pačiame render'yje kaip lobby
      bool? adminFlag;
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId != null) {
        try {
          final profile = await Supabase.instance.client
              .from('profiles')
              .select('is_super_admin')
              .eq('id', userId)
              .maybeSingle();
          adminFlag = profile?['is_super_admin'] == true;
          debugPrint(
            'loadLobby admin: raw=${profile?['is_super_admin']} → $adminFlag',
          );
        } catch (e) {
          debugPrint('loadLobby admin check failed: $e');
        }
      }

      if (!mounted) return;
      setState(() {
        _lobby = data;
        _loading = false;
        if (adminFlag != null) _isSuperAdmin = adminFlag;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _showError('Klaida: $e');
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

    _teamsChannel = client
        .channel('lobby_teams_${widget.lobbyId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'blitz_teams',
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

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red),
    );
  }

  List<Map<String, dynamic>> _asMaps(List? raw) {
    return (raw ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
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
    final format = lobby['format']?.toString() ?? '1v1';
    final isTeamLobby = !_isSinglesFormat(format);

    final participants = _asMaps(lobby['participants'] as List?);
    final teams = _asMaps(lobby['teams'] as List?);
    final matches = _asMaps(lobby['matches'] as List?);
    final maxTeams = (lobby['max_teams'] as num?)?.toInt() ?? 0;
    final status = lobby['status']?.toString() ?? 'open';

    final myId = Supabase.instance.client.auth.currentUser?.id;
    final hostId = lobby['host_id']?.toString() ??
        (lobby['host'] as Map?)?['id']?.toString();
    final isHost = myId != null && hostId != null && hostId == myId;

    // Host mato "PRADĖTI MAČUS" TIK kol mačų dar nėra ir po start_date
    final canShowGenerate = isHost &&
        matches.isEmpty &&
        !_generatingMatches &&
        !_isBeforeStart;
    // Super admin — gali generuoti prieš start_date (TEST MODE)
    final canShowEarlyTest = isHost &&
        matches.isEmpty &&
        !_generatingMatches &&
        _isBeforeStart &&
        _isSuperAdmin;

    final unassignedParticipants = isTeamLobby
        ? participants.where((p) => _isUnassigned(p, teams)).toList()
        : <Map<String, dynamic>>[];

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          lobby['name']?.toString() ?? '${lobby['sport']} · $format',
          style: const TextStyle(fontFamily: 'Anton', letterSpacing: 1.2),
        ),
      ),
      bottomNavigationBar: canShowGenerate
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: _buildGenerateMatchesButton(
                  isTeamLobby,
                  teams,
                  participants,
                ),
              ),
            )
          : canShowEarlyTest
              ? SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: _buildEarlyStartTestButton(
                      isTeamLobby,
                      teams,
                      participants,
                    ),
                  ),
                )
              : null,
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeaderCard(lobby, status),
            if (matches.isNotEmpty &&
                matches.every(
                  (m) => m['status']?.toString() == 'completed',
                )) ...[
              const SizedBox(height: 16),
              _buildFinalSummary(matches),
            ],
            if (_hasLocation(lobby)) ...[
              const SizedBox(height: 12),
              _buildLocationCard(lobby),
            ],
            const SizedBox(height: 16),
            if (lobby['visibility'] == 'closed' &&
                lobby['join_code'] != null) ...[
              _buildJoinCodeCard(lobby['join_code']?.toString() ?? ''),
              const SizedBox(height: 24),
            ],
            if (_isBeforeStart) ...[
              _buildWaitingCard(),
              const SizedBox(height: 20),
            ],
            if (_isSuperAdmin) ...[
              _buildTestModeCard(),
              const SizedBox(height: 20),
            ],
            if (isTeamLobby) ...[
              _buildSectionWithAction(
                'KOMANDOS (${teams.length})',
                isHost
                    ? TextButton.icon(
                        icon: const Icon(LucideIcons.plus, size: 14, color: _blitz),
                        label: const Text(
                          'Pridėti',
                          style: TextStyle(color: _blitz, fontSize: 12),
                        ),
                        onPressed: _showCreateTeamDialog,
                      )
                    : null,
              ),
              const SizedBox(height: 8),
              if (teams.isEmpty)
                _buildEmptyTeams(isHost)
              else
                ...teams.map(
                  (t) => _buildTeamCard(t, participants, isHost, myId),
                ),
              const SizedBox(height: 16),
              if (isHost && participants.isNotEmpty)
                OutlinedButton.icon(
                  icon: const Icon(LucideIcons.shuffle, color: _blitz),
                  label: const Text(
                    'AUTO PASKIRSTYTI',
                    style: TextStyle(color: _blitz),
                  ),
                  onPressed: _autoDistribute,
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: _blitz),
                  ),
                ),
              const SizedBox(height: 24),
              if (unassignedParticipants.isNotEmpty) ...[
                _buildSection('BE KOMANDOS (${unassignedParticipants.length})'),
                const SizedBox(height: 8),
                ...unassignedParticipants.map(
                  (p) => _buildUnassignedRow(
                    p,
                    teams,
                    isHost,
                    myId,
                    lobby['host_id'],
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ] else ...[
              _buildSection('DALYVIAI (${participants.length}/$maxTeams)'),
              const SizedBox(height: 8),
              ...participants.map(
                (p) => _buildParticipantRow(p, lobby['host_id']),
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
            ],
            if (lobby['match_format']?.toString() == 'groups_playoff' &&
                matches.any(
                  (m) => ((m['round'] as num?)?.toInt() ?? -1) == 0,
                )) ...[
              _buildGroupStandings(matches),
              const SizedBox(height: 20),
            ],
            if (matches.any(
              (m) => ((m['round'] as num?)?.toInt() ?? -1) >= 1,
            )) ...[
              _buildBracketTree(matches),
              const SizedBox(height: 20),
            ],
            if (matches.isNotEmpty) ...[
              _buildSection('MAČAI (${matches.length})'),
              const SizedBox(height: 12),
              ..._buildGroupedMatches(matches, myId, isHost),
            ],
          ],
        ),
      ),
    );
  }

  bool _isSinglesFormat(String format) {
    final f = format.toLowerCase().trim();
    return f == '1v1' || f == '1x1' || f == 'singles';
  }

  bool _hasLocation(Map<String, dynamic> lobby) {
    final city = lobby['city']?.toString();
    final venue = lobby['venue']?.toString();
    return (city != null && city.isNotEmpty) ||
        (venue != null && venue.isNotEmpty);
  }

  Widget _buildLocationCard(Map<String, dynamic> lobby) {
    final city = lobby['city']?.toString();
    final venue = lobby['venue']?.toString();
    final notes = lobby['location_notes']?.toString();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(LucideIcons.mapPin, color: _blitz, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (city != null && city.isNotEmpty)
                  Text(
                    city,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                if (venue != null && venue.isNotEmpty)
                  Text(
                    venue,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                if (notes != null && notes.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    notes,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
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
                  color: _blitz.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  (lobby['match_format'] ?? 'round_robin')
                      .toString()
                      .toUpperCase()
                      .replaceAll('_', ' '),
                  style: const TextStyle(
                    color: _blitz,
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

  Widget _buildTestModeCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(LucideIcons.testTube, color: Colors.orange, size: 18),
              SizedBox(width: 8),
              Text(
                'TEST MODE (Super Admin)',
                style: TextStyle(
                  color: Colors.orange,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  letterSpacing: 1.1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(
                    LucideIcons.bot,
                    color: Colors.orange,
                    size: 14,
                  ),
                  label: const Text(
                    '+ Botus',
                    style: TextStyle(color: Colors.orange, fontSize: 11),
                  ),
                  onPressed: _showAddBotsDialog,
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: Colors.orange.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(
                    LucideIcons.play,
                    color: Colors.orange,
                    size: 14,
                  ),
                  label: const Text(
                    'Auto žaisti',
                    style: TextStyle(color: Colors.orange, fontSize: 11),
                  ),
                  onPressed: _autoPlayMatches,
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: Colors.orange.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(
                    LucideIcons.trash2,
                    color: Colors.red,
                    size: 14,
                  ),
                  label: const Text(
                    'Valyti',
                    style: TextStyle(color: Colors.red, fontSize: 11),
                  ),
                  onPressed: _cleanupBots,
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: Colors.red.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _showAddBotsDialog() async {
    final ctrl = TextEditingController(text: '4');

    final count = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'PRIDĖTI BOTUS',
          style: TextStyle(color: Colors.orange),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: const TextStyle(color: Colors.white, fontSize: 24),
          textAlign: TextAlign.center,
          decoration: const InputDecoration(
            labelText: 'Kiek botų?',
            labelStyle: TextStyle(color: Colors.orange),
          ),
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
            onPressed: () =>
                Navigator.pop(ctx, int.tryParse(ctrl.text) ?? 4),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.black,
            ),
            child: const Text('Pridėti'),
          ),
        ],
      ),
    );

    if (count != null && count > 0 && count <= 32) {
      try {
        final bots = await BlitzService.addTestBotsToLobby(
          lobbyId: widget.lobbyId,
          count: count,
        );

        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${bots.length} botų pridėta'),
            backgroundColor: Colors.orange,
          ),
        );
        await _loadLobby();
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Klaida: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _autoPlayMatches() async {
    if (_isBeforeStart && !_isSuperAdmin) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Negalima žaisti prieš pradžios datą'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    try {
      final completed = await BlitzService.autoPlayMatches(widget.lobbyId);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$completed mačų automatiškai baigta'),
          backgroundColor: Colors.orange,
        ),
      );
      await _loadLobby();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Klaida: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _cleanupBots() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'IŠVALYTI VISUS BOTUS?',
          style: TextStyle(color: Colors.red),
        ),
        content: const Text(
          'Ištrins VISUS test botus iš DB (per profile is_test_bot=true).',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Atšaukti',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Išvalyti',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        final count = await BlitzService.cleanupTestBots();

        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$count botų ištrinta'),
            backgroundColor: Colors.orange,
          ),
        );
        await _loadLobby();
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Klaida: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Widget _botBadge() {
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        'BOT',
        style: TextStyle(
          color: Colors.orange,
          fontSize: 9,
          fontWeight: FontWeight.bold,
        ),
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

  Widget _buildSectionWithAction(String title, Widget? action) {
    return Row(
      children: [
        Expanded(child: _buildSection(title)),
        if (action != null) action,
      ],
    );
  }

  Widget _buildParticipantRow(Map<String, dynamic> p, dynamic hostId) {
    final user = (p['user'] as Map?) ?? {};
    final isHost = p['user_id']?.toString() == hostId?.toString();
    final isBot = user['is_test_bot'] == true;
    final userId = p['user_id']?.toString() ?? user['id']?.toString();
    final myId = Supabase.instance.client.auth.currentUser?.id;
    final canOpenProfile =
        !isBot && userId != null && userId.isNotEmpty && userId != myId;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: canOpenProfile ? () => openUserProfile(context, userId) : null,
        borderRadius: BorderRadius.circular(8),
        child: Container(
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
                    ? Icon(
                        isBot ? LucideIcons.bot : LucideIcons.user,
                        color: isBot ? Colors.orange : _blitz,
                        size: 16,
                      )
                    : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            DisplayNames.shortFromMap(Map<String, dynamic>.from(user)),
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              decoration: canOpenProfile
                                  ? TextDecoration.underline
                                  : TextDecoration.none,
                              decorationColor:
                                  _blitz.withValues(alpha: 0.5),
                            ),
                          ),
                        ),
                        if (isBot) _botBadge(),
                      ],
                    ),
                    Text(
                      'BP: ${user['blitz_points'] ?? 0}',
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (isHost)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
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
        ),
      ),
    );
  }

  Widget _buildTeamCard(
    Map<String, dynamic> team,
    List<Map<String, dynamic>> participants,
    bool isHost,
    String? myId,
  ) {
    final teamId = team['id']?.toString();
    final teamPlayers = participants
        .where((p) => p['team_id']?.toString() == teamId)
        .toList();

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _blitz.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: _blitz.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '#${team['team_number']}',
                  style: const TextStyle(
                    color: _blitz,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  team['name']?.toString() ?? '',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              Text(
                '${teamPlayers.length}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              if (isHost)
                PopupMenuButton<String>(
                  icon: const Icon(
                    LucideIcons.moreVertical,
                    color: Colors.white54,
                    size: 16,
                  ),
                  color: const Color(0xFF1A1A1A),
                  onSelected: (value) async {
                    if (value == 'rename') {
                      await _showRenameTeamDialog(team);
                    } else if (value == 'delete') {
                      await _confirmDeleteTeam(team);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'rename',
                      child: Text(
                        'Pervadinti',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(
                        'Pašalinti',
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (teamPlayers.isEmpty)
            const Text(
              '— tuščia —',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            )
          else
            ...teamPlayers.map((p) {
              final user = (p['user'] as Map?) ?? {};
              final isBot = user['is_test_bot'] == true;
              final canRemove =
                  isHost || p['user_id']?.toString() == myId?.toString();
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 14,
                      backgroundImage: user['photo_url'] != null
                          ? NetworkImage(user['photo_url'].toString())
                          : null,
                      backgroundColor: _blitz.withValues(alpha: 0.3),
                      child: user['photo_url'] == null
                          ? Icon(
                              isBot ? LucideIcons.bot : LucideIcons.user,
                              color: isBot ? Colors.orange : _blitz,
                              size: 12,
                            )
                          : null,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              DisplayNames.shortFromMap(Map<String, dynamic>.from(user)),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          if (isBot) _botBadge(),
                        ],
                      ),
                    ),
                    Text(
                      '${user['blitz_points'] ?? 0} BP',
                      style: const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    if (canRemove)
                      IconButton(
                        icon: const Icon(
                          LucideIcons.x,
                          color: Colors.white38,
                          size: 14,
                        ),
                        onPressed: () => _removeFromTeam(p['id'].toString()),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 24,
                          minHeight: 24,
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

  bool _isUnassigned(
    Map<String, dynamic> p,
    List<Map<String, dynamic>> teams,
  ) {
    final teamId = p['team_id'];
    if (teamId == null || teamId.toString().isEmpty) return true;

    // team_id nurodo į neegzistuojančią komandą — laikom be komandos
    final hasTeam = teams.any(
      (t) => t['id']?.toString() == teamId.toString(),
    );
    return !hasTeam;
  }

  Widget _buildUnassignedRow(
    Map<String, dynamic> participant,
    List<Map<String, dynamic>> teams,
    bool isHost,
    String? myId,
    dynamic lobbyHostId,
  ) {
    final user = (participant['user'] as Map?) ?? {};
    final participantUserId = participant['user_id']?.toString();
    final isSelf = participantUserId == myId?.toString();
    final isLobbyHost = participantUserId == lobbyHostId?.toString();
    final isBot = user['is_test_bot'] == true;
    final canAssign = teams.isNotEmpty && (isHost || isSelf);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 16,
            backgroundImage: user['photo_url'] != null
                ? NetworkImage(user['photo_url'].toString())
                : null,
            backgroundColor: _blitz.withValues(alpha: 0.3),
            child: user['photo_url'] == null
                ? Icon(
                    isBot ? LucideIcons.bot : LucideIcons.user,
                    color: isBot ? Colors.orange : _blitz,
                    size: 14,
                  )
                : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    DisplayNames.shortFromMap(Map<String, dynamic>.from(user)),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (isBot) _botBadge(),
                if (isLobbyHost)
                  Container(
                    margin: const EdgeInsets.only(left: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: _blitz.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'HOST',
                      style: TextStyle(
                        color: _blitz,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (canAssign)
            PopupMenuButton<String>(
              icon: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: _blitz.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'Priskirti ▼',
                  style: TextStyle(
                    color: _blitz,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              color: const Color(0xFF1A1A1A),
              onSelected: (teamId) =>
                  _assignToTeam(participant['id'].toString(), teamId),
              itemBuilder: (_) => teams
                  .map(
                    (t) => PopupMenuItem<String>(
                      value: t['id'].toString(),
                      child: Text(
                        t['name']?.toString() ?? '',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  )
                  .toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyTeams(bool isHost) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        children: [
          const Icon(LucideIcons.users, color: Colors.white24, size: 32),
          const SizedBox(height: 8),
          const Text(
            'NĖRA KOMANDŲ',
            style: TextStyle(
              color: Colors.white54,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          if (isHost)
            const Text(
              'Pridėk komandas ranka arba spauk "AUTO PASKIRSTYTI"',
              style: TextStyle(color: Colors.white38, fontSize: 11),
              textAlign: TextAlign.center,
            ),
        ],
      ),
    );
  }

  Widget _buildWaitingCard() {
    final duration = _timeUntilStart;
    if (duration == null) return const SizedBox.shrink();

    final String label;
    if (duration.inDays > 0) {
      label = 'Prasidės po ${duration.inDays} d.';
    } else if (duration.inHours > 0) {
      label = 'Prasidės po ${duration.inHours} val.';
    } else if (duration.inMinutes > 0) {
      label = 'Prasidės po ${duration.inMinutes} min.';
    } else {
      label = 'Netrukus prasidės';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.clock, color: Colors.orange, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'LAUKIMAS PRIEŠ PRADŽIĄ',
                      style: TextStyle(
                        color: Colors.orange,
                        fontFamily: 'Anton',
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        letterSpacing: 1.2,
                      ),
                    ),
                    Text(
                      label,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Kol lobby nepradėtas - galima kviesti dalyvius, tvarkyti komandas. '
            'Mačų generavimas prasidės po pradžios datos.',
            style: TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildEarlyStartTestButton(
    bool isTeamLobby,
    List<Map<String, dynamic>> teams,
    List<Map<String, dynamic>> participants,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange, width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Row(
            children: [
              Icon(LucideIcons.testTube, color: Colors.orange, size: 16),
              SizedBox(width: 6),
              Text(
                'SUPER ADMIN TEST MODE',
                style: TextStyle(
                  color: Colors.orange,
                  fontFamily: 'Anton',
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Įprasti vartotojai negalėtų dabar pradėti - prieš start_date',
            style: TextStyle(
              color: Colors.orange.withValues(alpha: 0.7),
              fontSize: 10,
            ),
          ),
          const SizedBox(height: 8),
          _buildGenerateMatchesButton(isTeamLobby, teams, participants),
        ],
      ),
    );
  }

  Widget _buildGenerateMatchesButton(
    bool isTeamLobby,
    List<Map<String, dynamic>> teams,
    List<Map<String, dynamic>> participants,
  ) {
    bool canGenerate;
    String? reason;

    if (isTeamLobby) {
      final teamsWithPlayers = teams.where((t) {
        final count = participants
            .where(
              (p) =>
                  p['team_id']?.toString() == t['id']?.toString() &&
                  !_isUnassigned(p, teams),
            )
            .length;
        return count > 0;
      }).length;

      canGenerate = teamsWithPlayers >= 2;
      if (!canGenerate) reason = 'Reikia bent 2 komandų su dalyviais';
    } else {
      canGenerate = participants.length >= 2;
      if (!canGenerate) reason = 'Reikia bent 2 dalyvių';
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ElevatedButton.icon(
          icon: const Icon(LucideIcons.play),
          label: Text(
            isTeamLobby ? 'GENERUOTI MAČUS' : 'PRADĖTI MAČUS',
            style: const TextStyle(fontFamily: 'Anton', letterSpacing: 1.5),
          ),
          onPressed: canGenerate ? _generateMatches : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: _blitz,
            foregroundColor: Colors.black,
            disabledBackgroundColor: _blitz.withValues(alpha: 0.3),
            disabledForegroundColor: Colors.black54,
            padding: const EdgeInsets.symmetric(vertical: 14),
            minimumSize: const Size(double.infinity, 0),
          ),
        ),
        if (!canGenerate && reason != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              reason,
              style: const TextStyle(color: Colors.orange, fontSize: 11),
              textAlign: TextAlign.center,
            ),
          ),
      ],
    );
  }

  Widget _buildFinalSummary(List<Map<String, dynamic>> matches) {
    final allDone = matches.isNotEmpty &&
        matches.every((m) => m['status']?.toString() == 'completed');
    if (!allDone) return const SizedBox.shrink();

    final myId = Supabase.instance.client.auth.currentUser?.id;
    if (myId == null) return const SizedBox.shrink();

    var wins = 0;
    var losses = 0;
    var byeCount = 0;

    for (final m in matches) {
      final details = (m['match_details'] as Map?) ?? {};
      final isBye = details['is_bye'] == true;
      final isTeamMatch = details['team1_id'] != null;

      var iAmParticipant = false;
      var iAmWinner = false;

      if (isTeamMatch) {
        final t1Players = _asStringList(details['team1_players']);
        final t2Players = _asStringList(details['team2_players']);
        iAmParticipant =
            t1Players.contains(myId) || t2Players.contains(myId);

        final winnerTeamId = details['winner_team_id']?.toString();
        if (iAmParticipant && winnerTeamId != null) {
          iAmWinner = (t1Players.contains(myId) &&
                  winnerTeamId == details['team1_id']?.toString()) ||
              (t2Players.contains(myId) &&
                  winnerTeamId == details['team2_id']?.toString());
        }
      } else {
        iAmParticipant = m['player1_id']?.toString() == myId ||
            m['player2_id']?.toString() == myId;
        iAmWinner = m['winner_id']?.toString() == myId;
      }

      if (!iAmParticipant) continue;
      if (isBye) {
        byeCount++;
        wins++;
        continue;
      }
      if (iAmWinner) {
        wins++;
      } else {
        losses++;
      }
    }

    final totalPlayed = wins + losses;
    if (totalPlayed == 0 && byeCount == 0) return const SizedBox.shrink();

    final actualWins = wins - byeCount;
    final xpEarned = actualWins * 25 + losses * 10;
    final bpEarned = actualWins * 50 + losses * 10;

    int? finalPlace;
    final matchFormat = _lobby?['match_format']?.toString();
    if (matchFormat == 'single_elimination' ||
        matchFormat == 'groups_playoff') {
      final playoffMatches = matches.where((m) {
        return ((m['round'] as num?)?.toInt() ?? -1) >= 1;
      }).toList();

      if (playoffMatches.isNotEmpty) {
        final maxRound = playoffMatches
            .map((m) => (m['round'] as num?)?.toInt() ?? 0)
            .reduce((a, b) => a > b ? a : b);

        Map<String, dynamic>? myLastMatch;
        for (final m in playoffMatches) {
          final details = (m['match_details'] as Map?) ?? {};
          var isMyMatch = false;

          if (details['team1_id'] != null) {
            final t1p = _asStringList(details['team1_players']);
            final t2p = _asStringList(details['team2_players']);
            isMyMatch = t1p.contains(myId) || t2p.contains(myId);
          } else {
            isMyMatch = m['player1_id']?.toString() == myId ||
                m['player2_id']?.toString() == myId;
          }

          if (!isMyMatch) continue;
          final round = (m['round'] as num?)?.toInt() ?? 0;
          final lastRound =
              (myLastMatch?['round'] as num?)?.toInt() ?? -1;
          if (myLastMatch == null || round > lastRound) {
            myLastMatch = m;
          }
        }

        if (myLastMatch != null) {
          final myRound = (myLastMatch['round'] as num?)?.toInt() ?? 0;
          final details = (myLastMatch['match_details'] as Map?) ?? {};
          final isTeam = details['team1_id'] != null;

          var iWonLast = false;
          if (isTeam) {
            final winnerTeam = details['winner_team_id']?.toString();
            final t1p = _asStringList(details['team1_players']);
            iWonLast = (t1p.contains(myId) &&
                    winnerTeam == details['team1_id']?.toString()) ||
                (!t1p.contains(myId) &&
                    winnerTeam == details['team2_id']?.toString());
          } else {
            iWonLast = myLastMatch['winner_id']?.toString() == myId;
          }

          if (myRound == maxRound && iWonLast) {
            finalPlace = 1;
          } else if (myRound == maxRound && !iWonLast) {
            finalPlace = 2;
          } else if (myRound == maxRound - 1 && !iWonLast) {
            finalPlace = 3;
          }
        }
      }
    }

    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            _blitz.withValues(alpha: 0.2),
            _blitz.withValues(alpha: 0.05),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _blitz.withValues(alpha: 0.5),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(LucideIcons.trophy, color: _blitz, size: 20),
              SizedBox(width: 8),
              Text(
                'LOBBY BAIGTAS',
                style: TextStyle(
                  color: _blitz,
                  fontFamily: 'Anton',
                  fontSize: 16,
                  letterSpacing: 2,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Tavo rezultatai:',
            style: TextStyle(color: Colors.white70, fontSize: 12),
          ),
          const SizedBox(height: 16),
          if (finalPlace != null) ...[
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              decoration: BoxDecoration(
                color: _placeColor(finalPlace).withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _placeColor(finalPlace)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    finalPlace == 1
                        ? LucideIcons.crown
                        : LucideIcons.medal,
                    color: _placeColor(finalPlace),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _placeName(finalPlace),
                    style: TextStyle(
                      color: _placeColor(finalPlace),
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Anton',
                      fontSize: 18,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _summaryStat('$actualWins', 'Laimėta', Colors.green),
              _summaryStat('$losses', 'Pralaimėta', Colors.red),
              if (byeCount > 0) _summaryStat('$byeCount', 'BYE', Colors.grey),
            ],
          ),
          const SizedBox(height: 16),
          const Divider(color: Colors.white24, height: 1),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _rewardBadge(
                '+$xpEarned',
                'XP uždirbta',
                const Color(0xFFEF9F27),
                LucideIcons.star,
              ),
              _rewardBadge(
                '+$bpEarned',
                'BP uždirbta',
                const Color(0xFFD946EF),
                LucideIcons.zap,
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<String> _asStringList(dynamic raw) {
    if (raw is! List) return [];
    return raw.map((e) => e.toString()).toList();
  }

  Color _placeColor(int place) {
    switch (place) {
      case 1:
        return const Color(0xFFFFD700);
      case 2:
        return const Color(0xFFC0C0C0);
      case 3:
        return const Color(0xFFCD7F32);
      default:
        return Colors.white70;
    }
  }

  String _placeName(int place) {
    switch (place) {
      case 1:
        return 'ČEMPIONAS';
      case 2:
        return '2 vieta';
      case 3:
        return '3 vieta';
      default:
        return '$place vieta';
    }
  }

  Widget _summaryStat(String value, String label, Color color) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 32,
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

  Widget _rewardBadge(
    String value,
    String label,
    Color color,
    IconData icon,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  fontFamily: 'Anton',
                ),
              ),
              Text(
                label,
                style: const TextStyle(color: Colors.white54, fontSize: 10),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGroupStandings(List<Map<String, dynamic>> matches) {
    final groupMatches = matches.where((m) {
      return ((m['round'] as num?)?.toInt() ?? -1) == 0;
    }).toList();
    if (groupMatches.isEmpty) return const SizedBox.shrink();

    final groups = <int, List<Map<String, dynamic>>>{};
    for (final m in groupMatches) {
      final details = (m['match_details'] as Map?) ?? {};
      final gNum = (details['group_num'] as num?)?.toInt() ?? 1;
      groups.putIfAbsent(gNum, () => []).add(m);
    }

    final sortedGroupNums = groups.keys.toList()..sort();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(LucideIcons.listOrdered, color: _blitz, size: 16),
            SizedBox(width: 8),
            Text(
              'GRUPIŲ LENTELĖS',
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
        const SizedBox(height: 12),
        ...sortedGroupNums.map(
          (gNum) => _buildSingleGroupTable(gNum, groups[gNum]!),
        ),
      ],
    );
  }

  int _scoreAsInt(dynamic raw) {
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 0;
  }

  Widget _buildSingleGroupTable(
    int gNum,
    List<Map<String, dynamic>> matches,
  ) {
    final stats = <String, Map<String, dynamic>>{};

    for (final m in matches) {
      final details = (m['match_details'] as Map?) ?? {};
      final t1Id = details['team1_id']?.toString();
      final t2Id = details['team2_id']?.toString();
      final isTeam = t1Id != null;

      late final String? e1;
      late final String? e2;
      late final String e1Name;
      late final String e2Name;

      if (isTeam) {
        e1 = t1Id;
        e2 = t2Id;
        e1Name = details['team1_name']?.toString() ?? '?';
        e2Name = details['team2_name']?.toString() ?? '?';
      } else {
        e1 = m['player1_id']?.toString();
        e2 = m['player2_id']?.toString();
        e1Name = DisplayNames.shortFromMap(
          (m['player1'] as Map?)?.cast<String, dynamic>(),
          fallback: '?',
        );
        e2Name = DisplayNames.shortFromMap(
          (m['player2'] as Map?)?.cast<String, dynamic>(),
          fallback: '?',
        );
      }

      if (e1 == null || e2 == null) continue;

      stats.putIfAbsent(e1, () => {
            'name': e1Name,
            'wins': 0,
            'losses': 0,
            'sets_won': 0,
            'sets_lost': 0,
          });
      stats.putIfAbsent(e2, () => {
            'name': e2Name,
            'wins': 0,
            'losses': 0,
            'sets_won': 0,
            'sets_lost': 0,
          });

      if (m['status']?.toString() != 'completed') continue;

      final s1 = _scoreAsInt(m['score_p1']);
      final s2 = _scoreAsInt(m['score_p2']);

      final String? winnerEntity = isTeam
          ? details['winner_team_id']?.toString()
          : m['winner_id']?.toString();

      stats[e1]!['sets_won'] = (stats[e1]!['sets_won'] as int) + s1;
      stats[e1]!['sets_lost'] = (stats[e1]!['sets_lost'] as int) + s2;
      stats[e2]!['sets_won'] = (stats[e2]!['sets_won'] as int) + s2;
      stats[e2]!['sets_lost'] = (stats[e2]!['sets_lost'] as int) + s1;

      if (winnerEntity == e1) {
        stats[e1]!['wins'] = (stats[e1]!['wins'] as int) + 1;
        stats[e2]!['losses'] = (stats[e2]!['losses'] as int) + 1;
      } else if (winnerEntity == e2) {
        stats[e2]!['wins'] = (stats[e2]!['wins'] as int) + 1;
        stats[e1]!['losses'] = (stats[e1]!['losses'] as int) + 1;
      }
    }

    final ranked = stats.entries.toList()
      ..sort((a, b) {
        final aw = a.value['wins'] as int;
        final bw = b.value['wins'] as int;
        if (aw != bw) return bw.compareTo(aw);
        final aDiff =
            (a.value['sets_won'] as int) - (a.value['sets_lost'] as int);
        final bDiff =
            (b.value['sets_won'] as int) - (b.value['sets_lost'] as int);
        return bDiff.compareTo(aDiff);
      });

    final advanceCount =
        (_lobby?['group_advance_count'] as num?)?.toInt() ?? 2;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.blue.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              'GRUPĖ $gNum',
              style: const TextStyle(
                color: Colors.blue,
                fontWeight: FontWeight.bold,
                fontSize: 11,
                letterSpacing: 1.2,
              ),
            ),
          ),
          const SizedBox(height: 8),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  child: Text(
                    '#',
                    style: TextStyle(color: Colors.white54, fontSize: 10),
                  ),
                ),
                Expanded(
                  child: Text(
                    'Vardas',
                    style: TextStyle(color: Colors.white54, fontSize: 10),
                  ),
                ),
                SizedBox(
                  width: 30,
                  child: Text(
                    'W',
                    style: TextStyle(color: Colors.green, fontSize: 10),
                    textAlign: TextAlign.center,
                  ),
                ),
                SizedBox(
                  width: 30,
                  child: Text(
                    'L',
                    style: TextStyle(color: Colors.red, fontSize: 10),
                    textAlign: TextAlign.center,
                  ),
                ),
                SizedBox(
                  width: 50,
                  child: Text(
                    'Setai',
                    style: TextStyle(color: Colors.white54, fontSize: 10),
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: Colors.white12, height: 1),
          ...ranked.asMap().entries.map((entry) {
            final pos = entry.key + 1;
            final e = entry.value;
            final wins = e.value['wins'] as int;
            final losses = e.value['losses'] as int;
            final setsWon = e.value['sets_won'] as int;
            final setsLost = e.value['sets_lost'] as int;
            final advances = pos <= advanceCount;

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: advances
                      ? Colors.green.withValues(alpha: 0.08)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 20,
                      child: Text(
                        '$pos',
                        style: TextStyle(
                          color: advances ? Colors.green : Colors.white70,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        e.value['name'] as String,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    SizedBox(
                      width: 30,
                      child: Text(
                        '$wins',
                        style: const TextStyle(
                          color: Colors.green,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    SizedBox(
                      width: 30,
                      child: Text(
                        '$losses',
                        style: const TextStyle(
                          color: Colors.red,
                          fontSize: 12,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    SizedBox(
                      width: 50,
                      child: Text(
                        '$setsWon:$setsLost',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                        textAlign: TextAlign.right,
                      ),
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

  Widget _buildBracketTree(List<Map<String, dynamic>> matches) {
    final playoffMatches = matches.where((m) {
      final r = (m['round'] as num?)?.toInt() ?? -1;
      return r >= 1;
    }).toList();

    if (playoffMatches.isEmpty) return const SizedBox.shrink();

    final rounds = <int, List<Map<String, dynamic>>>{};
    for (final m in playoffMatches) {
      final r = (m['round'] as num?)?.toInt() ?? 1;
      rounds.putIfAbsent(r, () => []).add(m);
    }

    final sortedRounds = rounds.keys.toList()..sort();
    final maxRound = sortedRounds.last;

    for (final r in sortedRounds) {
      rounds[r]!.sort((a, b) {
        final an = (a['match_num'] as num?)?.toInt() ?? 0;
        final bn = (b['match_num'] as num?)?.toInt() ?? 0;
        return an.compareTo(bn);
      });
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _blitz.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _blitz.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(LucideIcons.gitBranch, color: _blitz, size: 16),
              SizedBox(width: 8),
              Text(
                'TURNYRINIS MEDIS',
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
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: sortedRounds.map((round) {
                final roundMatches = rounds[round]!;
                return Padding(
                  padding: const EdgeInsets.only(right: 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _bracketRoundLabel(round, maxRound),
                        style: const TextStyle(
                          color: _blitz,
                          fontFamily: 'Anton',
                          fontSize: 11,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ...roundMatches.map(_buildBracketMatchNode),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBracketMatchNode(Map<String, dynamic> match) {
    final details = (match['match_details'] as Map?) ?? {};
    final isBye = details['is_bye'] == true;
    final isCompleted = match['status']?.toString() == 'completed';
    final winnerId = match['winner_id']?.toString();
    final winnerTeamId = details['winner_team_id']?.toString();

    final t1Name = details['team1_name']?.toString();
    final t2Name = details['team2_name']?.toString();
    final isTeam = t1Name != null || details['team1_id'] != null;

    String p1Label = 'TBD';
    String p2Label = 'TBD';

    if (isTeam) {
      p1Label = t1Name ?? 'TBD';
      p2Label = t2Name ?? 'TBD';
    } else {
      p1Label = DisplayNames.shortFromMap(
        (match['player1'] as Map?)?.cast<String, dynamic>(),
        fallback: 'TBD',
      );
      p2Label = DisplayNames.shortFromMap(
        (match['player2'] as Map?)?.cast<String, dynamic>(),
        fallback: 'TBD',
      );
    }

    final finalScore1 =
        isCompleted && !isBye ? (match['score_p1']?.toString() ?? '') : '';
    final finalScore2 =
        isCompleted && !isBye ? (match['score_p2']?.toString() ?? '') : '';

    final p1IsWinner = !isBye &&
        isCompleted &&
        (isTeam
            ? winnerTeamId != null &&
                winnerTeamId == details['team1_id']?.toString()
            : winnerId != null &&
                winnerId == match['player1_id']?.toString());
    final p2IsWinner = !isBye &&
        isCompleted &&
        (isTeam
            ? winnerTeamId != null &&
                winnerTeamId == details['team2_id']?.toString()
            : winnerId != null &&
                winnerId == match['player2_id']?.toString());

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      width: 160,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: isBye
            ? Colors.grey.withValues(alpha: 0.1)
            : Colors.black.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: isCompleted
              ? Colors.green.withValues(alpha: 0.4)
              : _blitz.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  p1Label,
                  style: TextStyle(
                    color: p1IsWinner ? Colors.green : Colors.white,
                    fontWeight:
                        p1IsWinner ? FontWeight.bold : FontWeight.normal,
                    fontSize: 11,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (finalScore1.isNotEmpty)
                Text(
                  finalScore1,
                  style: TextStyle(
                    color: p1IsWinner ? Colors.green : Colors.white70,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
            ],
          ),
          const Divider(color: Colors.white24, height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  isBye ? 'BYE' : p2Label,
                  style: TextStyle(
                    color: p2IsWinner ? Colors.green : Colors.white,
                    fontWeight:
                        p2IsWinner ? FontWeight.bold : FontWeight.normal,
                    fontSize: 11,
                    fontStyle: isBye ? FontStyle.italic : FontStyle.normal,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (finalScore2.isNotEmpty)
                Text(
                  finalScore2,
                  style: TextStyle(
                    color: p2IsWinner ? Colors.green : Colors.white70,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _bracketRoundLabel(int round, int maxRound) {
    if (round == maxRound) return 'FINALAS';
    if (round == maxRound - 1) return 'PUSFINALIS';
    if (round == maxRound - 2) return 'KETVIRTFINALIS';
    return 'RUNDA $round';
  }

  List<Widget> _buildGroupedMatches(
    List<Map<String, dynamic>> matches,
    String? myId,
    bool isHost,
  ) {
    final groupStageMatches = <Map<String, dynamic>>[];
    final otherMatches = <Map<String, dynamic>>[];

    for (final m in matches) {
      final r = (m['round'] as num?)?.toInt();
      final details = (m['match_details'] as Map?) ?? {};
      if (r == 0 || details['is_group_stage'] == true) {
        groupStageMatches.add(m);
      } else {
        otherMatches.add(m);
      }
    }

    final widgets = <Widget>[];

    if (groupStageMatches.isNotEmpty) {
      final groups = <int, List<Map<String, dynamic>>>{};
      for (final m in groupStageMatches) {
        final details = (m['match_details'] as Map?) ?? {};
        final gNum = (details['group_num'] as num?)?.toInt() ?? 1;
        groups.putIfAbsent(gNum, () => []).add(m);
      }

      widgets.add(
        const Padding(
          padding: EdgeInsets.only(top: 8, bottom: 12),
          child: Text(
            'GRUPIŲ ETAPAS',
            style: TextStyle(
              color: _blitz,
              fontFamily: 'Anton',
              fontSize: 14,
              letterSpacing: 1.5,
            ),
          ),
        ),
      );

      final sortedGroups = groups.keys.toList()..sort();
      for (final gNum in sortedGroups) {
        final gMatches = List<Map<String, dynamic>>.from(groups[gNum]!)
          ..sort((a, b) {
            final an = (a['match_num'] as num?)?.toInt() ?? 0;
            final bn = (b['match_num'] as num?)?.toInt() ?? 0;
            return an.compareTo(bn);
          });
        widgets.add(_buildGroupHeader(gNum, gMatches.length));
        widgets.add(const SizedBox(height: 6));
        for (final m in gMatches) {
          widgets.add(_buildMatchCard(m, myId, isHost));
        }
        widgets.add(const SizedBox(height: 12));
      }
    }

    final rounds = <int, List<Map<String, dynamic>>>{};
    final unrounded = <Map<String, dynamic>>[];

    for (final m in otherMatches) {
      final r = (m['round'] as num?)?.toInt();
      if (r == null) {
        unrounded.add(m);
      } else {
        rounds.putIfAbsent(r, () => []).add(m);
      }
    }

    if (unrounded.isNotEmpty) {
      widgets.addAll(
        unrounded.map((m) => _buildMatchCard(m, myId, isHost)),
      );
    }

    final sortedRounds = rounds.keys.toList()..sort();
    final maxRound = sortedRounds.isEmpty ? 0 : sortedRounds.last;
    final isPlayoff = otherMatches.any(
      (m) => ((m['match_details'] as Map?) ?? {})['is_playoff'] == true,
    );

    if (sortedRounds.isNotEmpty && (isPlayoff || groupStageMatches.isNotEmpty)) {
      widgets.add(
        const Padding(
          padding: EdgeInsets.only(top: 12, bottom: 12),
          child: Text(
            'PLAYOFF',
            style: TextStyle(
              color: _blitz,
              fontFamily: 'Anton',
              fontSize: 14,
              letterSpacing: 1.5,
            ),
          ),
        ),
      );
    }

    for (final round in sortedRounds) {
      final roundMatches = List<Map<String, dynamic>>.from(rounds[round]!)
        ..sort((a, b) {
          final an = (a['match_num'] as num?)?.toInt() ?? 0;
          final bn = (b['match_num'] as num?)?.toInt() ?? 0;
          return an.compareTo(bn);
        });

      widgets.add(
        _buildRoundLabel(round, maxRound, roundMatches.length),
      );
      widgets.add(const SizedBox(height: 6));

      for (final m in roundMatches) {
        widgets.add(_buildMatchCard(m, myId, isHost));
      }

      widgets.add(const SizedBox(height: 12));
    }

    return widgets;
  }

  Widget _buildGroupHeader(int gNum, int matchCount) {
    final countLabel =
        matchCount == 1 ? '($matchCount mačas)' : '($matchCount mačai)';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.blue.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.users, color: Colors.blue, size: 14),
          const SizedBox(width: 8),
          Text(
            'GRUPĖ $gNum',
            style: const TextStyle(
              color: Colors.blue,
              fontFamily: 'Anton',
              fontSize: 12,
              letterSpacing: 1.2,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            countLabel,
            style: TextStyle(
              color: Colors.blue.withValues(alpha: 0.6),
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRoundLabel(int round, int maxRound, int matchCount) {
    final String label;
    if (round == maxRound) {
      label = 'FINALAS';
    } else if (round == maxRound - 1) {
      label = 'PUSFINALIS';
    } else if (round == maxRound - 2) {
      label = 'KETVIRTFINALIS';
    } else if (round == 1) {
      label = 'PIRMOJI RUNDA';
    } else {
      label = 'RUNDA $round';
    }

    final countLabel =
        matchCount == 1 ? '($matchCount mačas)' : '($matchCount mačai)';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: _blitz.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _blitz.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(
            round == maxRound ? LucideIcons.trophy : LucideIcons.swords,
            color: _blitz,
            size: 14,
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              color: _blitz,
              fontFamily: 'Anton',
              fontSize: 12,
              letterSpacing: 1.2,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            countLabel,
            style: TextStyle(
              color: _blitz.withValues(alpha: 0.6),
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMatchCard(
    Map<String, dynamic> match,
    String? myId,
    bool isHost,
  ) {
    final details = (match['match_details'] as Map?) ?? {};
    final isBye = details['is_bye'] == true;

    if (isBye) {
      final byeName = details['team1_name']?.toString() ??
          DisplayNames.shortFromMap(
            (match['player1'] as Map?)?.cast<String, dynamic>(),
            fallback: '—',
          );
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.grey.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            const Icon(
              LucideIcons.arrowRightCircle,
              color: Colors.grey,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                byeName,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                'BYE',
                style: TextStyle(
                  color: Colors.white70,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                  letterSpacing: 1.2,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final isTeamMatch = details['team1_id'] != null;

    String p1Name;
    String p2Name;
    if (isTeamMatch) {
      p1Name = details['team1_name']?.toString() ?? 'Komanda 1';
      p2Name = details['team2_name']?.toString() ?? 'Komanda 2';
    } else {
      p1Name = DisplayNames.shortFromMap(
        (match['player1'] as Map?)?.cast<String, dynamic>(),
        fallback: '—',
      );
      p2Name = DisplayNames.shortFromMap(
        (match['player2'] as Map?)?.cast<String, dynamic>(),
        fallback: '—',
      );
    }

    final status = match['status']?.toString() ?? 'scheduled';
    final winnerId = match['winner_id']?.toString();
    final winnerTeamId = details['winner_team_id']?.toString();
    final player1Id = match['player1_id']?.toString();
    final player2Id = match['player2_id']?.toString();

    final team1Players = (details['team1_players'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        [];
    final team2Players = (details['team2_players'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        [];

    final p1Won = isTeamMatch
        ? winnerTeamId != null &&
            winnerTeamId == details['team1_id']?.toString()
        : winnerId == player1Id;
    final p2Won = isTeamMatch
        ? winnerTeamId != null &&
            winnerTeamId == details['team2_id']?.toString()
        : winnerId == player2Id;

    var canEnterResult = false;
    if (status != 'completed' && myId != null) {
      if (isHost) {
        canEnterResult = true;
      } else if (isTeamMatch) {
        canEnterResult =
            team1Players.contains(myId) || team2Players.contains(myId);
      } else {
        canEnterResult = player1Id == myId || player2Id == myId;
      }
    }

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
                  p1Name,
                  style: TextStyle(
                    color: p1Won ? Colors.green : Colors.white,
                    fontWeight: p1Won ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
              ),
              if (status == 'completed')
                _buildMatchScoreDisplay(match),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  p2Name,
                  style: TextStyle(
                    color: p2Won ? Colors.green : Colors.white,
                    fontWeight: p2Won ? FontWeight.bold : FontWeight.normal,
                  ),
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
          if (canEnterResult)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextButton.icon(
                icon: const Icon(LucideIcons.check, size: 14, color: _blitz),
                label: const Text(
                  'Įvesti rezultatą',
                  style: TextStyle(color: _blitz, fontSize: 12),
                ),
                onPressed: () => _showResultDialog(match, p1Name, p2Name),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showCreateTeamDialog() async {
    final ctrl = TextEditingController();

    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text('NAUJA KOMANDA', style: TextStyle(color: _blitz)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'pvz., Žaibai',
            hintStyle: TextStyle(color: Colors.white38),
          ),
          style: const TextStyle(color: Colors.white),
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
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: _blitz,
              foregroundColor: Colors.black,
            ),
            child: const Text('Sukurti'),
          ),
        ],
      ),
    );

    if (name != null && name.isNotEmpty) {
      try {
        await BlitzService.createTeam(lobbyId: widget.lobbyId, name: name);
        await _loadLobby();
      } catch (e) {
        _showError('Klaida kuriant komandą: $e');
      }
    }
  }

  Future<void> _showRenameTeamDialog(Map<String, dynamic> team) async {
    final ctrl = TextEditingController(text: team['name']?.toString() ?? '');

    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text('PERVADINTI', style: TextStyle(color: _blitz)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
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
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: _blitz,
              foregroundColor: Colors.black,
            ),
            child: const Text('Išsaugoti'),
          ),
        ],
      ),
    );

    if (name != null && name.isNotEmpty) {
      await BlitzService.renameTeam(
        teamId: team['id'].toString(),
        newName: name,
      );
      await _loadLobby();
    }
  }

  Future<void> _confirmDeleteTeam(Map<String, dynamic> team) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'PAŠALINTI KOMANDĄ?',
          style: TextStyle(color: Colors.red),
        ),
        content: const Text(
          'Dalyviai liks lobby be komandos.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Atšaukti',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Pašalinti', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await BlitzService.deleteTeam(team['id'].toString());
      await _loadLobby();
    }
  }

  Future<void> _autoDistribute() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text('AUTO PASKIRSTYTI?', style: TextStyle(color: _blitz)),
        content: const Text(
          'Esamos komandos bus ištrintos ir sukurtos naujos pagal BP balansą.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Atšaukti',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _blitz,
              foregroundColor: Colors.black,
            ),
            child: const Text('Paskirstyti'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await BlitzService.autoDistributeTeams(widget.lobbyId);
        await _loadLobby();
      } catch (e) {
        _showError('Klaida: $e');
      }
    }
  }

  Future<void> _assignToTeam(String participantId, String teamId) async {
    await BlitzService.assignParticipantToTeam(
      participantId: participantId,
      teamId: teamId,
    );
    await _loadLobby();
  }

  Future<void> _removeFromTeam(String participantId) async {
    await BlitzService.assignParticipantToTeam(
      participantId: participantId,
      teamId: null,
    );
    await _loadLobby();
  }

  Future<void> _generateMatches() async {
    if (_isBeforeStart && !_isSuperAdmin) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Negalima generuoti mačų prieš pradžios datą'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (_generatingMatches) return;
    setState(() => _generatingMatches = true);
    try {
      final matches = await BlitzService.generateMatches(widget.lobbyId);
      await _loadLobby();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            matches.length == 1
                ? '1 mačas sugeneruotas'
                : '${matches.length} mačų sugeneruota',
          ),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      _showError('Klaida generuojant mačus: $e');
    } finally {
      if (mounted) setState(() => _generatingMatches = false);
    }
  }

  Widget _buildMatchScoreDisplay(Map<String, dynamic> match) {
    final details = (match['match_details'] as Map?) ?? {};
    final scoreStr = details['score_str']?.toString();

    if (scoreStr != null && scoreStr.contains(',')) {
      final parts = scoreStr.split(',').map((s) => s.trim()).toList();
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: parts
            .map(
              (part) => Text(
                part.replaceAll('-', ':'),
                style: const TextStyle(
                  color: _blitz,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            )
            .toList(),
      );
    }

    if (scoreStr != null && scoreStr.isNotEmpty) {
      return Text(
        scoreStr.replaceAll('-', ':'),
        style: const TextStyle(
          color: _blitz,
          fontWeight: FontWeight.bold,
        ),
      );
    }

    final score1 = match['score_p1']?.toString() ?? '—';
    final score2 = match['score_p2']?.toString() ?? '—';
    return Text(
      '$score1 - $score2',
      style: const TextStyle(
        color: _blitz,
        fontWeight: FontWeight.bold,
      ),
    );
  }

  Future<void> _showResultDialog(
    Map<String, dynamic> match,
    String p1Name,
    String p2Name,
  ) async {
    final sport = _lobby?['sport']?.toString() ?? '';
    await showDialog<void>(
      context: context,
      builder: (ctx) => _BlitzResultDialog(
        match: match,
        p1Name: p1Name,
        p2Name: p2Name,
        sport: sport,
        onSubmitted: (winnerId) async {
          if (mounted) {
            await _notifyMatchPoints(match: match, winnerId: winnerId);
          }
          await _loadLobby();
        },
        onError: (e) {
          if (mounted) _showError('Klaida: $e');
        },
      ),
    );
  }

  /// XP/BP jau padalinta submitBlitzMatchResult — čia tik UI feedback.
  Future<void> _notifyMatchPoints({
    required Map<String, dynamic> match,
    required String winnerId,
  }) async {
    final myId = Supabase.instance.client.auth.currentUser?.id;
    if (myId == null || !mounted) return;

    final details = Map<String, dynamic>.from(
      (match['match_details'] as Map?) ?? const {},
    );
    final isTeamMatch = details['team1_id'] != null;

    final bool iAmWinner;
    final bool iAmParticipant;
    if (isTeamMatch) {
      final team1Id = details['team1_id']?.toString();
      final team1Players = (details['team1_players'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          [];
      final team2Players = (details['team2_players'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          [];
      final winnerPlayers =
          winnerId == team1Id ? team1Players : team2Players;
      final loserPlayers =
          winnerId == team1Id ? team2Players : team1Players;
      iAmWinner = winnerPlayers.contains(myId);
      iAmParticipant =
          winnerPlayers.contains(myId) || loserPlayers.contains(myId);
    } else {
      final p1 = match['player1_id']?.toString();
      final p2 = match['player2_id']?.toString();
      iAmWinner = winnerId == myId;
      iAmParticipant = myId == p1 || myId == p2;
    }

    if (!iAmParticipant) return;

    if (iAmWinner) {
      await PointsAwardService.notifyXpFeedback(
        context: context,
        actionCode: 'blitz_match_won',
      );
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!mounted) return;
      await PointsAwardService.notifyBpFeedback(
        context: context,
        bpAmount: 50,
        customMessage: 'Blitz laimėjimas',
      );
    } else {
      await PointsAwardService.notifyXpFeedback(
        context: context,
        actionCode: 'blitz_match_lost',
      );
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!mounted) return;
      await PointsAwardService.notifyBpFeedback(
        context: context,
        bpAmount: 10,
        customMessage: 'Blitz sužaidimas',
      );
    }
  }
}

/// Multi-set Blitz result dialog (kaip turnyrų home score UI).
class _BlitzResultDialog extends StatefulWidget {
  final Map<String, dynamic> match;
  final String p1Name;
  final String p2Name;
  final String sport;
  final Future<void> Function(String winnerId) onSubmitted;
  final void Function(Object error) onError;

  const _BlitzResultDialog({
    required this.match,
    required this.p1Name,
    required this.p2Name,
    required this.sport,
    required this.onSubmitted,
    required this.onError,
  });

  @override
  State<_BlitzResultDialog> createState() => _BlitzResultDialogState();
}

class _BlitzResultDialogState extends State<_BlitzResultDialog> {
  static const _blitz = Color(0xFFD946EF);

  final List<TextEditingController> _p1Controllers = [
    TextEditingController(),
  ];
  final List<TextEditingController> _p2Controllers = [
    TextEditingController(),
  ];
  final List<TextEditingController> _tbControllers = [
    TextEditingController(),
  ];
  bool _submitting = false;

  String get _unitLabel {
    final s = widget.sport.toLowerCase();
    if (s.contains('tenis') ||
        s.contains('badminton') ||
        s.contains('tinklin')) {
      return 'Setas';
    }
    if (s.contains('krepšin') ||
        s.contains('futbol') ||
        s.contains('rankin')) {
      return 'Rungtynės';
    }
    if (s.contains('stalo')) {
      return 'Žaidimas';
    }
    return 'Rezultatas';
  }

  @override
  void dispose() {
    for (final c in _p1Controllers) {
      c.dispose();
    }
    for (final c in _p2Controllers) {
      c.dispose();
    }
    for (final c in _tbControllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _addSet() {
    setState(() {
      _p1Controllers.add(TextEditingController());
      _p2Controllers.add(TextEditingController());
      _tbControllers.add(TextEditingController());
    });
  }

  void _removeSet(int index) {
    if (_p1Controllers.length <= 1) return;
    setState(() {
      _p1Controllers[index].dispose();
      _p2Controllers[index].dispose();
      _tbControllers[index].dispose();
      _p1Controllers.removeAt(index);
      _p2Controllers.removeAt(index);
      _tbControllers.removeAt(index);
    });
  }

  Future<void> _submitResult() async {
    if (_submitting) return;

    var p1SetsWon = 0;
    var p2SetsWon = 0;
    final scoreParts = <String>[];
    final sets = <Map<String, int>>[];
    final label = _unitLabel;

    for (var i = 0; i < _p1Controllers.length; i++) {
      final raw1 = _p1Controllers[i].text.trim();
      final raw2 = _p2Controllers[i].text.trim();
      if (raw1.isEmpty && raw2.isEmpty) continue;

      final s1 = int.tryParse(raw1);
      final s2 = int.tryParse(raw2);
      if (s1 == null || s2 == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$label ${i + 1}: įvesk abu skaičius')),
        );
        return;
      }

      final tb = _tbControllers[i].text.trim();
      final tbSuffix = tb.isNotEmpty ? ' ($tb)' : '';

      if (s1 == s2) {
        // Lygus rezultatas — reikia TB / papildomo (kaip turnyruose)
        if (tb.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '$label ${i + 1}: lygiosios — įvesk TB / papildomą',
              ),
            ),
          );
          return;
        }
        // TB formatas "7-5" arba vienas skaičius — laimėtojas pagal pirmos pusės
        final tbParts = tb.split(RegExp(r'[-:]'));
        if (tbParts.length == 2) {
          final t1 = int.tryParse(tbParts[0].trim()) ?? 0;
          final t2 = int.tryParse(tbParts[1].trim()) ?? 0;
          if (t1 == t2) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('$label ${i + 1}: TB negali būti lygus')),
            );
            return;
          }
          if (t1 > t2) {
            p1SetsWon++;
          } else {
            p2SetsWon++;
          }
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('$label ${i + 1}: TB formatas pvz. 7-5'),
            ),
          );
          return;
        }
      } else if (s1 > s2) {
        p1SetsWon++;
      } else {
        p2SetsWon++;
      }

      scoreParts.add('$s1-$s2$tbSuffix');
      sets.add({'p1': s1, 'p2': s2});
    }

    if (scoreParts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Įvesk bent vieną ${label.toLowerCase()}')),
      );
      return;
    }

    if (p1SetsWon == p2SetsWon) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Negali būti lygiosios — įvesk daugiau ${label.toLowerCase()}',
          ),
        ),
      );
      return;
    }

    final details = (widget.match['match_details'] as Map?) ?? {};
    final isTeam = details['team1_id'] != null;
    final isP1Winner = p1SetsWon > p2SetsWon;
    final winnerId = isTeam
        ? (isP1Winner
            ? details['team1_id'].toString()
            : details['team2_id'].toString())
        : (isP1Winner
            ? widget.match['player1_id'].toString()
            : widget.match['player2_id'].toString());

    setState(() => _submitting = true);
    try {
      await BlitzService.submitBlitzMatchResult(
        matchId: widget.match['id'].toString(),
        winnerId: winnerId,
        scoreP1: p1SetsWon.toString(),
        scoreP2: p2SetsWon.toString(),
        scoreStr: scoreParts.join(', '),
        sets: sets,
      );
      if (!mounted) return;
      Navigator.pop(context);
      await widget.onSubmitted(winnerId);
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      widget.onError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = _unitLabel;
    return AlertDialog(
      backgroundColor: const Color(0xFF1A1A1A),
      title: const Text('REZULTATAS', style: TextStyle(color: Colors.white)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.p1Name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(width: 30),
                Expanded(
                  child: Text(
                    widget.p2Name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...List.generate(_p1Controllers.length, (index) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _p1Controllers[index],
                        keyboardType: TextInputType.number,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                        ),
                        textAlign: TextAlign.center,
                        decoration: InputDecoration(
                          labelText: '$label ${index + 1}',
                          labelStyle: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                          ),
                          border: const OutlineInputBorder(),
                          enabledBorder: const OutlineInputBorder(
                            borderSide: BorderSide(color: Colors.white24),
                          ),
                          focusedBorder: const OutlineInputBorder(
                            borderSide: BorderSide(color: _blitz),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text('—', style: TextStyle(color: Colors.white54)),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _p2Controllers[index],
                        keyboardType: TextInputType.number,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                        ),
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          enabledBorder: OutlineInputBorder(
                            borderSide: BorderSide(color: Colors.white24),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderSide: BorderSide(color: _blitz),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _tbControllers[index],
                        keyboardType: TextInputType.text,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          hintText: 'TB',
                          hintStyle: TextStyle(
                            color: Colors.white30,
                            fontSize: 10,
                          ),
                          border: OutlineInputBorder(),
                          enabledBorder: OutlineInputBorder(
                            borderSide: BorderSide(color: Colors.white24),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderSide: BorderSide(color: _blitz),
                          ),
                          isDense: true,
                        ),
                      ),
                    ),
                    if (_p1Controllers.length > 1)
                      IconButton(
                        icon: const Icon(
                          LucideIcons.x,
                          color: Colors.red,
                          size: 16,
                        ),
                        onPressed: () => _removeSet(index),
                      ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 8),
            TextButton.icon(
              icon: const Icon(LucideIcons.plus, size: 14, color: _blitz),
              label: Text(
                'Pridėti ${label.toLowerCase()}',
                style: const TextStyle(color: _blitz, fontSize: 12),
              ),
              onPressed: _addSet,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('Atšaukti', style: TextStyle(color: Colors.white70)),
        ),
        ElevatedButton(
          onPressed: _submitting ? null : _submitResult,
          style: ElevatedButton.styleFrom(
            backgroundColor: _blitz,
            foregroundColor: Colors.black,
          ),
          child: _submitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Patvirtinti'),
        ),
      ],
    );
  }
}
