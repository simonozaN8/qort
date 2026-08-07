import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/services/blitz_service.dart';
import '../../core/services/demo_flow_service.dart';
import '../../core/services/points_award_service.dart';
import '../../core/theme/qort_mode_colors.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/widgets/qort_live_scaffold.dart';
import '../../core/widgets/qort_section_header.dart';
import '../profile/user_model.dart';
import 'create_lobby_screen.dart';
import 'lobby_screen.dart';
import 'match_result_screen.dart';

class BlitzScreen extends StatefulWidget {
  const BlitzScreen({super.key});

  @override
  State<BlitzScreen> createState() => _BlitzScreenState();
}

class _BlitzScreenState extends State<BlitzScreen> {
  static const _accent = QortModeColors.blitz;

  int _bp = 0;
  bool _loadingBp = true;

  List<Map<String, dynamic>> _activeLobbies = [];
  List<Map<String, dynamic>> _upcomingLobbies = [];
  List<Map<String, dynamic>> _myLobbies = [];
  bool _loadingLobbies = false;
  List<String> _userSports = [];
  String _sportFilter = 'VISI';

  @override
  void initState() {
    super.initState();
    _loadBp();
    _loadUserSports();
    _loadLobbies();
    _loadMyLobbies();
  }

  Future<void> _refreshAll() async {
    await Future.wait([_loadBp(), _loadLobbies(), _loadMyLobbies()]);
  }

  Future<void> _loadMyLobbies() async {
    try {
      final data = await BlitzService.loadMyLobbies();
      if (!mounted) return;
      setState(() => _myLobbies = data);
    } catch (e) {
      debugPrint('Load my lobbies: $e');
    }
  }

  Future<void> _loadBp() async {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) {
      if (mounted) setState(() => _loadingBp = false);
      return;
    }
    try {
      final row = await Supabase.instance.client
          .from('profiles')
          .select('blitz_points')
          .eq('id', uid)
          .single();
      if (mounted) {
        setState(() {
          _bp = (row['blitz_points'] as num?)?.toInt() ?? 0;
          _loadingBp = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingBp = false);
    }
  }

  Future<void> _loadUserSports() async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return;

    try {
      final data = await Supabase.instance.client
          .from('user_sports')
          .select('sport')
          .eq('user_id', userId);

      if (!mounted) return;
      setState(() {
        _userSports = (data as List)
            .map((s) => s['sport']?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .toList();
      });
    } catch (e) {
      debugPrint('Load user sports: $e');
    }
  }

  List<Map<String, dynamic>> _filterBySport(List<Map<String, dynamic>> list) {
    if (_sportFilter != 'VISI') {
      return list
          .where((l) => l['sport']?.toString() == _sportFilter)
          .toList();
    }
    if (_userSports.isEmpty) return list;
    return list
        .where((l) => _userSports.contains(l['sport']?.toString()))
        .toList();
  }

  Future<void> _loadLobbies() async {
    if (!mounted) return;
    setState(() => _loadingLobbies = true);
    try {
      final results = await Future.wait([
        BlitzService.loadActiveLobbies(),
        BlitzService.loadUpcomingLobbies(),
      ]);

      if (!mounted) return;
      setState(() {
        _activeLobbies = _filterBySport(results[0]);
        _upcomingLobbies = _filterBySport(results[1]);
        _loadingLobbies = false;
      });
    } catch (e) {
      debugPrint('Load lobbies: $e');
      if (mounted) setState(() => _loadingLobbies = false);
    }
  }

  Future<void> _runBlitzDemo() async {
    if (!kDebugMode) return;
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) return;
    final result = await DemoFlowService.simulateBlitzWin(userId: uid);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.ok ? Colors.green : Colors.red,
      ),
    );
    if (result.ok) {
      await _loadBp();
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => const MatchResultScreen(
            earnedXP: 20,
            isWin: true,
          ),
        ),
      );
    }
  }

  Future<void> _scanQrCode() async {
    // TODO: pilnas QR scan'eris (mobile_scanner paketas + kameros
    // prieigos) bus pridėtas vėliau. Dabar tik placeholder.
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'QR skenavimas - bus pridėtas vėliau. Naudok "Prisijungti pagal kodą".',
        ),
      ),
    );
  }

  Future<void> _showJoinDialog() async {
    final ctrl = TextEditingController();

    final code = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final p = ctx.qortPalette;
        return AlertDialog(
          backgroundColor: p.surface,
          title: const Text(
            'LOBBY KODAS',
            style: TextStyle(
              color: _accent,
              fontFamily: 'Anton',
            ),
          ),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
              hintText: '6 skaitmenys',
              hintStyle: TextStyle(color: p.textSecondary.withValues(alpha: 0.6)),
              border: const OutlineInputBorder(),
            ),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontFamily: 'monospace',
              letterSpacing: 4,
            ),
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            maxLength: 6,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Atšaukti', style: TextStyle(color: p.textSecondary)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              style: ElevatedButton.styleFrom(
                backgroundColor: _accent,
                foregroundColor: Colors.black,
              ),
              child: const Text('Prisijungti'),
            ),
          ],
        );
      },
    );

    if (code != null && code.isNotEmpty) {
      await _joinLobbyByCode(code);
    }
  }

  Future<void> _joinLobbyByCode(String code) async {
    try {
      final lobby = await BlitzService.joinLobby(code);

      if (!mounted) return;

      if (lobby['newly_joined'] == true) {
        await PointsAwardService.awardXpAction(
          context: context,
          actionCode: 'blitz_lobby_joined',
          customMessage:
              'Prisijungei prie ${lobby['name'] ?? lobby['sport']}',
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Jau esi: ${lobby['name'] ?? lobby['sport']}',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }

      await _loadLobbies();
      await _loadMyLobbies();
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LobbyScreen(lobbyId: lobby['id'].toString()),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Klaida: ${e.toString().replaceAll('Exception: ', '')}',
          ),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _joinLobbyByCard(Map<String, dynamic> lobby) async {
    final sport = lobby['sport']?.toString() ?? '';
    final format = lobby['format']?.toString() ?? '';
    final host = lobby['host_profile'] as Map?;
    final hostName = host?['nickname']?.toString() ?? 'Anonimas';
    final maxTeams = (lobby['max_teams'] as num?)?.toInt() ?? 0;
    final participantsCount = _participantCount(lobby);

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'PRISIJUNGTI?',
          style: TextStyle(
            color: _accent,
            fontFamily: 'Anton',
            letterSpacing: 1.2,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _kv('Sportas', sport),
            _kv('Formatas', format),
            _kv('Hostas', hostName),
            _kv('Vietos', '$participantsCount/$maxTeams'),
          ],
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
              backgroundColor: _accent,
              foregroundColor: Colors.black,
            ),
            child: const Text('Prisijungti'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        final joined = await BlitzService.joinOpenLobby(
          lobby['id'].toString(),
        );

        if (!mounted) return;

        if (joined['newly_joined'] == true) {
          await PointsAwardService.awardXpAction(
            context: context,
            actionCode: 'blitz_lobby_joined',
            customMessage:
                'Prisijungei prie ${joined['name'] ?? joined['sport']}',
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Jau esi: ${joined['name'] ?? joined['sport']}',
              ),
              backgroundColor: Colors.green,
            ),
          );
        }

        await _loadLobbies();
        await _loadMyLobbies();
        if (!mounted) return;
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                LobbyScreen(lobbyId: joined['id'].toString()),
          ),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Klaida: ${e.toString().replaceAll('Exception: ', '')}',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  int _participantCount(Map<String, dynamic> lobby) {
    final participants = (lobby['blitz_participants'] as List?) ?? [];
    if (participants.isEmpty) return 0;
    final first = participants.first;
    if (first is Map) {
      return (first['count'] as num?)?.toInt() ?? 0;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;

    return QortLiveScaffold(
      mode: AppMode.blitz,
      title: 'Blitz',
      heroHeadline: 'Greitas formatas',
      subtitle: _loadingBp ? 'Kraunama…' : '$_bp Blitz taškų',
      onRefresh: _refreshAll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _actionTile(
                  p,
                  label: 'Sukurti lobby',
                  icon: LucideIcons.plusCircle,
                  accent: _accent,
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CreateLobbyScreen(),
                      ),
                    );
                    if (mounted) {
                      _loadLobbies();
                      _loadMyLobbies();
                    }
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _actionTile(
                  p,
                  label: 'Skenuoti QR',
                  icon: LucideIcons.qrCode,
                  accent: _accent,
                  onTap: _scanQrCode,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _showJoinDialog,
            icon: const Icon(LucideIcons.keyRound, color: _accent),
            label: const Text('Prisijungti pagal kodą'),
            style: OutlinedButton.styleFrom(
              foregroundColor: p.textPrimary,
              side: BorderSide(color: _accent.withValues(alpha: 0.4)),
              minimumSize: const Size(double.infinity, 44),
            ),
          ),
          if (kDebugMode) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _runBlitzDemo,
              icon: const Icon(LucideIcons.flaskConical, size: 16),
              label: const Text('Demo: simuliuoti mačą'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _accent,
                side: BorderSide(color: _accent.withValues(alpha: 0.4)),
              ),
            ),
          ],
          const SizedBox(height: 20),
          if (_myLobbies.isNotEmpty) ...[
            const Text(
              'MANO LOBBY',
              style: TextStyle(
                fontFamily: 'Anton',
                color: _accent,
                fontSize: 13,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 8),
            ..._myLobbies.map((l) => _buildMyLobbyCard(p, l)),
            const SizedBox(height: 24),
          ],
          if (_userSports.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: ['VISI', ..._userSports].map((s) {
                final selected = _sportFilter == s;
                return ChoiceChip(
                  label: Text(s),
                  selected: selected,
                  onSelected: (_) {
                    setState(() => _sportFilter = s);
                    _loadLobbies();
                  },
                  backgroundColor: p.surface,
                  selectedColor: _accent.withValues(alpha: 0.3),
                  labelStyle: TextStyle(
                    color: selected ? _accent : p.textSecondary,
                    fontSize: 12,
                  ),
                  side: BorderSide(
                    color: selected ? _accent : p.border,
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
          if (_loadingLobbies)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: CircularProgressIndicator(color: _accent),
              ),
            )
          else if (_activeLobbies.isEmpty && _upcomingLobbies.isEmpty)
            _buildEmptyLobbies(p)
          else ...[
            if (_upcomingLobbies.isNotEmpty) ...[
              QortSectionHeader(
                title: 'PLANUOJAMI (${_upcomingLobbies.length})',
                accent: _accent,
                icon: LucideIcons.calendarClock,
              ),
              const SizedBox(height: 8),
              ..._upcomingLobbies.map(
                (lobby) => _buildLobbyCard(p, lobby, isUpcoming: true),
              ),
              const SizedBox(height: 16),
            ],
            if (_activeLobbies.isNotEmpty) ...[
              QortSectionHeader(
                title: 'AKTYVŪS (${_activeLobbies.length})',
                accent: _accent,
                icon: LucideIcons.play,
              ),
              const SizedBox(height: 8),
              ..._activeLobbies.map(
                (lobby) => _buildLobbyCard(p, lobby, isUpcoming: false),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildMyLobbyCard(dynamic p, Map<String, dynamic> lobby) {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    final isHost = lobby['host_id']?.toString() == userId;
    final visibility = lobby['visibility']?.toString() ?? 'open';
    final title =
        lobby['name']?.toString() ?? '${lobby['sport']} · ${lobby['format']}';
    final joinCode = lobby['join_code']?.toString() ?? '';

    return InkWell(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LobbyScreen(lobbyId: lobby['id'].toString()),
        ),
      ),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _accent.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            Icon(
              visibility == 'closed' ? LucideIcons.lock : LucideIcons.eye,
              color: _accent,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    '${isHost ? 'HOST' : 'DALYVIS'} · ${lobby['sport']} · Kodas: $joinCode',
                    style: const TextStyle(color: _accent, fontSize: 11),
                  ),
                ],
              ),
            ),
            const Icon(LucideIcons.arrowRight, color: _accent, size: 16),
          ],
        ),
      ),
    );
  }

  Widget _actionTile(
    dynamic p, {
    required String label,
    required IconData icon,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.border),
          ),
          child: Column(
            children: [
              Icon(icon, color: accent, size: 24),
              const SizedBox(height: 8),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLobbyCard(
    dynamic p,
    Map<String, dynamic> lobby, {
    bool isUpcoming = false,
  }) {
    final sport = lobby['sport']?.toString() ?? '';
    final format = lobby['format']?.toString() ?? '';
    final maxTeams = (lobby['max_teams'] as num?)?.toInt() ?? 0;
    final joinCode = lobby['join_code']?.toString() ?? '';
    final host = lobby['host_profile'] as Map?;
    final hostName = host?['nickname']?.toString() ?? 'Anonimas';
    final hostPhoto = host?['photo_url']?.toString();
    final participantsCount = _participantCount(lobby);
    final title = lobby['name']?.toString() ?? '$sport · $format';
    final startRaw = lobby['start_date']?.toString();

    return InkWell(
      onTap: () => _joinLobbyByCard(lobby),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isUpcoming
                ? Colors.orange.withValues(alpha: 0.4)
                : _accent.withValues(alpha: 0.3),
          ),
        ),
        child: Row(
          children: [
            CircleAvatar(
              backgroundImage:
                  hostPhoto != null ? NetworkImage(hostPhoto) : null,
              backgroundColor: _accent.withValues(alpha: 0.3),
              child: hostPhoto == null
                  ? const Icon(LucideIcons.user, color: _accent, size: 18)
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  Text(
                    '$hostName · $sport${lobby['city'] != null && lobby['city'].toString().isNotEmpty ? ' · ${lobby['city']}' : ''}',
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                  ),
                  if (isUpcoming && startRaw != null)
                    Text(
                      'Pradeda: ${_formatRelativeDate(startRaw)}',
                      style: const TextStyle(
                        color: Colors.orange,
                        fontSize: 11,
                      ),
                    ),
                  Text(
                    '$participantsCount/$maxTeams'
                    '${joinCode.isNotEmpty ? ' · Kodas: $joinCode' : ''}',
                    style: const TextStyle(color: _accent, fontSize: 11),
                  ),
                ],
              ),
            ),
            const Icon(LucideIcons.arrowRight, color: _accent, size: 18),
          ],
        ),
      ),
    );
  }

  String _formatRelativeDate(String iso) {
    final d = DateTime.parse(iso).toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diffDays = day.difference(today).inDays;
    final time =
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    if (diffDays == 0) return 'Šiandien $time';
    if (diffDays == 1) return 'Rytoj';
    if (diffDays == 2) return 'Poryt';
    if (diffDays > 2) return 'Po $diffDays d.';
    return '${d.day}.${d.month}';
  }

  Widget _buildEmptyLobbies(dynamic p) {
    return Container(
      padding: const EdgeInsets.all(40),
      width: double.infinity,
      child: Column(
        children: [
          Icon(LucideIcons.zap, color: p.textSecondary.withValues(alpha: 0.4), size: 48),
          const SizedBox(height: 12),
          const Text(
            'NĖRA AKTYVIŲ LOBBY',
            style: TextStyle(
              fontFamily: 'Anton',
              color: _accent,
              fontSize: 14,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Sukurk pirmas arba prisijunk pagal kodą',
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
