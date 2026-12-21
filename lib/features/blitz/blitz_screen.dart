import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/services/blitz_service.dart';
import '../../core/services/demo_flow_service.dart';
import '../../core/services/points_award_service.dart';
import '../../core/theme/qort_mode_colors.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/display_names.dart';
import '../../core/utils/sport_icons.dart';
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

  RealtimeChannel? _lobbyChannel;
  RealtimeChannel? _participantChannel;
  Timer? _reloadDebounce;

  @override
  void initState() {
    super.initState();
    _loadBp();
    _loadUserSports();
    _loadLobbies();
    _loadMyLobbies();
    _subscribeToChanges();
  }

  @override
  void dispose() {
    _reloadDebounce?.cancel();
    _lobbyChannel?.unsubscribe();
    _participantChannel?.unsubscribe();
    super.dispose();
  }

  void _subscribeToChanges() {
    final client = Supabase.instance.client;

    _lobbyChannel = client
        .channel('blitz_screen_lobbies')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'blitz_lobbies',
          callback: (_) => _scheduleSilentReload(),
        )
        .subscribe();

    _participantChannel = client
        .channel('blitz_screen_participants')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'blitz_participants',
          callback: (_) => _scheduleSilentReload(),
        )
        .subscribe();
  }

  void _scheduleSilentReload() {
    _reloadDebounce?.cancel();
    _reloadDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      _loadLobbies(showLoading: false);
      _loadMyLobbies();
    });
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

  Future<void> _loadLobbies({bool showLoading = true}) async {
    if (!mounted) return;
    if (showLoading) setState(() => _loadingLobbies = true);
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
          referenceId: lobby['id'].toString(),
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
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LobbyScreen(lobbyId: lobby['id'].toString()),
        ),
      );
      if (mounted) {
        await _loadLobbies(showLoading: false);
        await _loadMyLobbies();
      }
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
    final currentCount = _participantCount(lobby);
    final maxTeams = (lobby['max_teams'] as num?)?.toInt() ?? 0;
    final isFull = maxTeams > 0 && currentCount >= maxTeams;

    final name = lobby['name']?.toString();
    final sport = lobby['sport']?.toString() ?? '';
    final format = lobby['format']?.toString() ?? '';
    final matchFormat = lobby['match_format']?.toString() ?? 'round_robin';
    final city = lobby['city']?.toString();
    final venue = lobby['venue']?.toString();
    final notes = lobby['location_notes']?.toString();
    final startDate = lobby['start_date']?.toString();
    final endDate = lobby['end_date']?.toString();
    final priceEur = (lobby['price_paid_eur'] as num?)?.toDouble() ?? 0;
    final host = lobby['host_profile'] as Map?;
    final hostNickname = DisplayNames.shortFromMap(
      host == null ? null : Map<String, dynamic>.from(host),
    );
    final hasCity = city != null && city.isNotEmpty;
    final hasVenue = venue != null && venue.isNotEmpty;
    final hasNotes = notes != null && notes.isNotEmpty;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1A1A1A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      _accent.withValues(alpha: 0.3),
                      _accent.withValues(alpha: 0.1),
                    ],
                  ),
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(16),
                    topRight: Radius.circular(16),
                  ),
                ),
                child: Row(
                  children: [
                    SportIcons.icon(sport, size: 28, color: _accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (name != null && name.isNotEmpty)
                                ? name
                                : '$sport $format',
                            style: const TextStyle(
                              color: Colors.white,
                              fontFamily: 'Anton',
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            '$sport · $format · ${_matchFormatLabel(matchFormat)}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (isFull)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.red),
                        ),
                        child: const Text(
                          'PILNAS',
                          style: TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                            letterSpacing: 1,
                          ),
                        ),
                      )
                    else if (priceEur > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              LucideIcons.euro,
                              color: Colors.orange,
                              size: 12,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              priceEur.toStringAsFixed(0),
                              style: const TextStyle(
                                color: Colors.orange,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (startDate != null)
                      _infoRow(
                        LucideIcons.calendarClock,
                        Colors.orange,
                        _formatFullDateTime(startDate),
                        endDate != null
                            ? '→ ${_formatFullDateTime(endDate)}'
                            : null,
                      ),
                    if (hasCity || hasVenue) ...[
                      const SizedBox(height: 10),
                      _infoRow(
                        LucideIcons.mapPin,
                        _accent,
                        hasCity ? city : venue,
                        hasCity && hasVenue ? venue : null,
                      ),
                    ],
                    if (hasNotes) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.orange.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.orange.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              LucideIcons.stickyNote,
                              color: Colors.orange,
                              size: 14,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                notes,
                                style: TextStyle(
                                  color: Colors.orange.shade200,
                                  fontSize: 12,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Icon(
                          LucideIcons.user,
                          color: Colors.white54,
                          size: 12,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Host: $hostNickname',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Icon(
                          LucideIcons.users,
                          color: isFull ? Colors.red : Colors.white54,
                          size: 12,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$currentCount/$maxTeams',
                          style: TextStyle(
                            color: isFull ? Colors.red : Colors.white70,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Row(
                  children: [
                    if (isFull)
                      const Expanded(
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.info,
                              color: Colors.red,
                              size: 14,
                            ),
                            SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Lobby pilnas - negalima prisijungti',
                                style: TextStyle(
                                  color: Colors.red,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(
                        isFull ? 'Uždaryti' : 'Atšaukti',
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                    if (!isFull) ...[
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        icon: const Icon(LucideIcons.logIn, size: 16),
                        label: const Text('Prisijungti'),
                        onPressed: () => Navigator.pop(ctx, true),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accent,
                          foregroundColor: Colors.black,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (confirm != true) return;

    try {
      final joined = await BlitzService.joinOpenLobby(
        lobby['id'].toString(),
      );

      if (!mounted) return;

      if (joined['newly_joined'] == true) {
        await PointsAwardService.awardXpAction(
          context: context,
          actionCode: 'blitz_lobby_joined',
          referenceId: lobby['id'].toString(),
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
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LobbyScreen(lobbyId: joined['id'].toString()),
        ),
      );
      if (mounted) {
        await _loadLobbies(showLoading: false);
        await _loadMyLobbies();
      }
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

  Widget _infoRow(
    IconData icon,
    Color color,
    String? primary,
    String? secondary,
  ) {
    if (primary == null && secondary == null) {
      return const SizedBox.shrink();
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 14),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (primary != null)
                Text(
                  primary,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              if (secondary != null)
                Text(
                  secondary,
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
            ],
          ),
        ),
      ],
    );
  }

  int _participantCount(Map<String, dynamic> lobby) {
    // Supabase embed: blitz_participants(count) → [{count: N}]
    final raw = lobby['blitz_participants'] ?? lobby['participants'];
    if (raw is! List || raw.isEmpty) return 0;
    final first = raw.first;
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
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => LobbyScreen(lobbyId: lobby['id'].toString()),
          ),
        );
        if (mounted) {
          await _loadLobbies(showLoading: false);
          await _loadMyLobbies();
        }
      },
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
    final name = lobby['name']?.toString();
    final sport = lobby['sport']?.toString() ?? '';
    final format = lobby['format']?.toString() ?? '';
    final city = lobby['city']?.toString();
    final venue = lobby['venue']?.toString();
    final notes = lobby['location_notes']?.toString();
    final priceEur = (lobby['price_paid_eur'] as num?)?.toDouble() ?? 0;
    final isFree = priceEur <= 0;
    final host = lobby['host_profile'] as Map?;
    final hostName = DisplayNames.shortFromMap(
      host == null ? null : Map<String, dynamic>.from(host),
    );
    final maxTeams = (lobby['max_teams'] as num?)?.toInt() ?? 0;
    final matchFormat = lobby['match_format']?.toString() ?? 'round_robin';
    final participantsCount = _participantCount(lobby);
    final freeSlots = maxTeams - participantsCount;
    final isFull = maxTeams > 0 && freeSlots <= 0;
    final title = (name != null && name.isNotEmpty) ? name : '$sport $format';
    final startRaw = lobby['start_date']?.toString();
    final hasCity = city != null && city.isNotEmpty;
    final hasVenue = venue != null && venue.isNotEmpty;
    final hasNotes = notes != null && notes.isNotEmpty;

    final slotsColor = isFull
        ? Colors.red
        : (freeSlots < 2 ? Colors.orange : p.textSecondary);

    return InkWell(
      onTap: () => _joinLobbyByCard(lobby),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isUpcoming
                ? Colors.orange.withValues(alpha: 0.4)
                : _accent.withValues(alpha: 0.4),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
                if (!isFree)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          LucideIcons.euro,
                          color: Colors.orange,
                          size: 12,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          priceEur.toStringAsFixed(0),
                          style: const TextStyle(
                            color: Colors.orange,
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                SportIcons.icon(
                  sport,
                  size: 14,
                  color: _accent.withValues(alpha: 0.85),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$sport · $format · ${_matchFormatLabel(matchFormat)}',
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            if (hasCity || hasVenue) ...[
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(LucideIcons.mapPin, color: _accent, size: 12),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (hasCity)
                          Text(
                            city,
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        if (hasVenue)
                          Text(
                            venue,
                            style: TextStyle(
                              color: p.textSecondary.withValues(alpha: 0.8),
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            if (hasNotes) ...[
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    LucideIcons.stickyNote,
                    color: Colors.orange.withValues(alpha: 0.7),
                    size: 12,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      notes,
                      style: TextStyle(
                        color: Colors.orange.withValues(alpha: 0.9),
                        fontSize: 11,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(LucideIcons.user, color: p.textSecondary, size: 12),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        hostName,
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Icon(LucideIcons.users, color: slotsColor, size: 12),
                    const SizedBox(width: 4),
                    if (isFull)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: Colors.red.withValues(alpha: 0.5),
                          ),
                        ),
                        child: const Text(
                          'PILNAS',
                          style: TextStyle(
                            color: Colors.red,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1,
                          ),
                        ),
                      )
                    else
                      Text(
                        '$participantsCount/$maxTeams'
                        '${freeSlots < 2 ? " (paskutinės)" : ""}',
                        style: TextStyle(
                          color: slotsColor,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
                if (startRaw != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        isUpcoming
                            ? LucideIcons.calendarClock
                            : LucideIcons.play,
                        color: isUpcoming ? Colors.orange : Colors.green,
                        size: 12,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          _formatDateRange(startRaw, lobby['end_date']),
                          style: TextStyle(
                            color:
                                isUpcoming ? Colors.orange : Colors.green,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _matchFormatLabel(String format) {
    switch (format) {
      case 'round_robin':
        return 'Round-Robin';
      case 'single_elimination':
        return 'Single Elim';
      case 'groups_playoff':
        return 'Grupės + Playoff';
      default:
        return format;
    }
  }

  String _formatFullDateTime(dynamic iso) {
    if (iso == null) return '';
    final d = DateTime.parse(iso.toString()).toLocal();
    const months = [
      '',
      'saus.',
      'vas.',
      'kov.',
      'bal.',
      'geg.',
      'birž.',
      'liep.',
      'rugp.',
      'rugs.',
      'spal.',
      'lapkr.',
      'gruod.',
    ];
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    return '${months[d.month]} ${d.day} d. $hh:$mm';
  }

  String _formatDateRange(dynamic startIso, dynamic endIso) {
    if (startIso == null) return '';

    final start = DateTime.parse(startIso.toString()).toLocal();
    final end = endIso != null
        ? DateTime.parse(endIso.toString()).toLocal()
        : null;

    const months = [
      '',
      'saus.',
      'vas.',
      'kov.',
      'bal.',
      'geg.',
      'birž.',
      'liep.',
      'rugp.',
      'rugs.',
      'spal.',
      'lapkr.',
      'gruod.',
    ];

    final startHH = start.hour.toString().padLeft(2, '0');
    final startMM = start.minute.toString().padLeft(2, '0');

    if (end == null) {
      return '${months[start.month]} ${start.day} d. $startHH:$startMM';
    }

    if (start.year == end.year &&
        start.month == end.month &&
        start.day == end.day) {
      final endHH = end.hour.toString().padLeft(2, '0');
      final endMM = end.minute.toString().padLeft(2, '0');
      return '${months[start.month]} ${start.day} d. · '
          '$startHH:$startMM–$endHH:$endMM';
    }

    return '${months[start.month]} ${start.day} · $startHH:$startMM – '
        '${months[end.month]} ${end.day}';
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
