import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/sports_catalog_service.dart';
import '../../core/utils/sport_levels.dart';

class UserProfileScreen extends StatefulWidget {
  final String userId;
  const UserProfileScreen({super.key, required this.userId});

  @override
  State<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends State<UserProfileScreen> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;

  /// Viešame profile — pilnas vardas; sąrašuose — display_name.
  String get _profileTitle {
    final full = (_data?['full_name']?.toString() ?? '').trim();
    if (full.isNotEmpty) return full;
    final display = (_data?['display_name']?.toString() ?? '').trim();
    if (display.isNotEmpty) return display;
    final nick = (_data?['nickname']?.toString() ?? '').trim();
    return nick.isNotEmpty ? nick : 'Anonimas';
  }

  /// Privatiam profiliui — trumpas „Vardas P.“
  String get _shortTitle {
    final display = (_data?['display_name']?.toString() ?? '').trim();
    if (display.isNotEmpty) return display;
    return _profileTitle;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkAndLoad());
  }

  Future<void> _checkAndLoad() async {
    final myId = Supabase.instance.client.auth.currentUser?.id;

    // Auto-return: savo profilis → pagrindinis Profile tab
    if (myId != null && myId == widget.userId) {
      if (mounted) Navigator.pop(context);
      return;
    }

    try {
      final result = await Supabase.instance.client.rpc(
        'get_user_public_profile',
        params: {
          'p_target_user_id': widget.userId,
          'p_viewer_id': myId,
        },
      );

      if (!mounted) return;

      if (result is Map) {
        final map = Map<String, dynamic>.from(result);
        await _enrichSportLevelNames(map);
        if (!mounted) return;
        setState(() {
          _data = map;
          _error = map['error']?.toString();
          _loading = false;
        });
      } else {
        setState(() {
          _error = 'user_not_found';
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('UserProfile load error: $e');
      if (mounted) {
        setState(() {
          _error = 'user_not_found';
          _loading = false;
        });
      }
    }
  }

  /// Jei RPC dar neduoda `level_name` — užpildom iš sports_catalog.
  Future<void> _enrichSportLevelNames(Map<String, dynamic> map) async {
    final raw = map['sports'];
    if (raw is! List || raw.isEmpty) return;

    final enriched = <Map<String, dynamic>>[];
    for (final item in raw) {
      final s = Map<String, dynamic>.from(item as Map);
      final existing = s['level_name']?.toString().trim() ?? '';
      final looksGeneric =
          existing.isEmpty || RegExp(r'^L\d+$').hasMatch(existing);
      if (looksGeneric) {
        final sport = s['sport']?.toString() ?? '';
        final level = (s['level'] as num?)?.toInt();
        if (sport.isNotEmpty && level != null) {
          final entry = await SportsCatalogService.byName(sport);
          s['level_name'] = SportLevels.nameFor(entry, level);
        }
      }
      enriched.add(s);
    }
    map['sports'] = enriched;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFFEF9F27)),
        ),
      );
    }

    if (_error == 'private_profile') return _buildPrivateProfile();
    if (_error == 'user_not_found' || _data == null) return _buildNotFound();
    return _buildFullProfile();
  }

  Widget _buildHeader({bool showAdd = false}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(LucideIcons.arrowLeft, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
          const Spacer(),
          if (showAdd && _data?['allow_others_add_me'] == true)
            IconButton(
              icon: const Icon(LucideIcons.userPlus, color: Color(0xFFEF9F27)),
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Funkcija netrukus')),
                );
              },
              tooltip: 'Pridėti į skelbimą',
            ),
        ],
      ),
    );
  }

  Widget _buildPrivateProfile() {
    final photo = _data?['photo_url']?.toString();
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(),
            const Spacer(),
            CircleAvatar(
              radius: 60,
              backgroundColor: Colors.white.withValues(alpha: 0.05),
              backgroundImage:
                  photo != null && photo.isNotEmpty ? NetworkImage(photo) : null,
              child: photo == null || photo.isEmpty
                  ? const Icon(LucideIcons.user, color: Colors.white38, size: 40)
                  : null,
            ),
            const SizedBox(height: 16),
            Text(
              _shortTitle,
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'Anton',
                fontSize: 22,
                letterSpacing: 1.5,
              ),
            ),
            if ((_data?['city']?.toString() ?? '').isNotEmpty)
              Text(
                _data!['city'].toString(),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            const SizedBox(height: 40),
            const Icon(LucideIcons.lock, color: Colors.white38, size: 48),
            const SizedBox(height: 16),
            const Text(
              'PRIVATUS PROFILIS',
              style: TextStyle(
                color: Colors.white70,
                fontFamily: 'Anton',
                fontSize: 16,
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 8),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 40),
              child: Text(
                'Vartotojas paslėpė savo profilį',
                style: TextStyle(color: Colors.white54, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ),
            const Spacer(),
          ],
        ),
      ),
    );
  }

  Widget _buildNotFound() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.userX, color: Colors.white38, size: 48),
              const SizedBox(height: 16),
              const Text(
                'Vartotojas nerastas',
                style: TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Grįžti'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _asMapList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Widget _buildFullProfile() {
    final sports = _asMapList(_data?['sports']);
    final badges = _asMapList(_data?['active_badges']);
    final showStats = _data?['show_stats'] == true;
    final showRpChart = _data?['show_rp_chart'] == true;
    final photo = _data?['photo_url']?.toString();

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            children: [
              _buildHeader(showAdd: true),
              const SizedBox(height: 20),
              _buildAvatarWithBadges(badges, photo),
              const SizedBox(height: 16),
              Text(
                _profileTitle,
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'Anton',
                  fontSize: 24,
                  letterSpacing: 1.5,
                ),
              ),
              if ((_data?['city']?.toString() ?? '').isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        LucideIcons.mapPin,
                        color: Colors.white54,
                        size: 12,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _data!['city'].toString(),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 20),
              if (_data?['phone'] != null || _data?['email'] != null)
                _buildContactsSection(),
              if (sports.isNotEmpty) _buildSportsSection(sports),
              if (showStats) _buildStatsButton(),
              if (showRpChart) _buildRpChartButton(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAvatarWithBadges(
    List<Map<String, dynamic>> badges,
    String? photo,
  ) {
    final achievementBadges =
        badges.where((b) => b['badge_type'] == 'achievement').toList();
    final medalBadges =
        badges.where((b) => b['badge_type'] == 'tournament_medal').toList();

    return Stack(
      clipBehavior: Clip.none,
      children: [
        CircleAvatar(
          radius: 60,
          backgroundColor: Colors.white.withValues(alpha: 0.05),
          backgroundImage:
              photo != null && photo.isNotEmpty ? NetworkImage(photo) : null,
          child: photo == null || photo.isEmpty
              ? const Icon(LucideIcons.user, color: Colors.white38, size: 40)
              : null,
        ),
        if (medalBadges.isNotEmpty)
          Positioned(
            bottom: -4,
            right: -4,
            child: _buildMedalBadge(medalBadges.first),
          ),
        ..._buildAchievementBadges(achievementBadges),
      ],
    );
  }

  Widget _buildMedalBadge(Map<String, dynamic> badge) {
    final raw = badge['badge_data'];
    final data =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final medal = data['medal']?.toString() ?? 'bronze';

    late final Color color;
    late final IconData icon;
    switch (medal) {
      case 'gold':
        color = const Color(0xFFFFD700);
        icon = LucideIcons.crown;
      case 'silver':
        color = const Color(0xFFC0C0C0);
        icon = LucideIcons.medal;
      default:
        color = const Color(0xFFCD7F32);
        icon = LucideIcons.medal;
    }

    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.black, width: 2),
      ),
      child: Icon(icon, color: Colors.black, size: 14),
    );
  }

  List<Widget> _buildAchievementBadges(List<Map<String, dynamic>> badges) {
    if (badges.isEmpty) return [];

    final widgets = <Widget>[];
    final visibleCount = badges.length > 3 ? 3 : badges.length;

    for (var i = 0; i < visibleCount; i++) {
      final raw = badges[i]['badge_data'];
      final data =
          raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
      final tier = data['tier']?.toString() ?? 'bronze';
      final iconName = data['icon']?.toString() ?? 'award';

      final Color color;
      switch (tier) {
        case 'gold':
          color = const Color(0xFFFFD700);
        case 'silver':
          color = const Color(0xFFC0C0C0);
        default:
          color = const Color(0xFFCD7F32);
      }

      double? top;
      double? right;
      double? left;
      double? bottom;
      if (i == 0) {
        top = -4;
        right = -4;
      } else if (i == 1) {
        top = -4;
        left = -4;
      } else {
        bottom = -4;
        left = -4;
      }

      widgets.add(
        Positioned(
          top: top,
          right: right,
          left: left,
          bottom: bottom,
          child: Container(
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.black, width: 2),
            ),
            child: Icon(
              _iconForBadgeName(iconName),
              color: Colors.black,
              size: 12,
            ),
          ),
        ),
      );
    }

    if (badges.length > 3) {
      widgets.add(
        Positioned(
          top: -12,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFEF9F27),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.black, width: 2),
              ),
              child: Text(
                '+${badges.length - 3}',
                style: const TextStyle(
                  color: Colors.black,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return widgets;
  }

  IconData _iconForBadgeName(String name) {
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

  Widget _buildContactsSection() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'KONTAKTAI',
            style: TextStyle(
              color: Color(0xFFEF9F27),
              fontFamily: 'Anton',
              fontSize: 11,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 8),
          if (_data?['phone'] != null)
            Row(
              children: [
                const Icon(LucideIcons.phone, color: Colors.white70, size: 14),
                const SizedBox(width: 8),
                Text(
                  _data!['phone'].toString(),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ],
            ),
          if (_data?['email'] != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(LucideIcons.mail, color: Colors.white70, size: 14),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _data!['email'].toString(),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSportsSection(List<Map<String, dynamic>> sports) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'SPORTAI',
            style: TextStyle(
              color: Color(0xFFEF9F27),
              fontFamily: 'Anton',
              fontSize: 11,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 10),
          ...sports.map(
            (s) {
              final levelLabel = () {
                final fromRpc = s['level_name']?.toString().trim();
                if (fromRpc != null &&
                    fromRpc.isNotEmpty &&
                    !RegExp(r'^L\d+$').hasMatch(fromRpc)) {
                  return fromRpc;
                }
                final level = (s['level'] as num?)?.toInt();
                if (level == null) return '—';
                return 'Lygis $level';
              }();

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        s['sport']?.toString() ?? '',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color:
                            const Color(0xFFEF9F27).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        levelLabel,
                        style: const TextStyle(
                          color: Color(0xFFEF9F27),
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${s['official_rp'] ?? 0} RP',
                      style: const TextStyle(
                          color: Colors.white54, fontSize: 11),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildStatsButton() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: OutlinedButton.icon(
        onPressed: () {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Rezultatų peržiūra - netrukus')),
          );
        },
        icon: const Icon(LucideIcons.listOrdered, size: 16),
        label: const Text('Peržiūrėti rezultatus'),
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white70,
          side: const BorderSide(color: Colors.white24),
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }

  Widget _buildRpChartButton() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: OutlinedButton.icon(
        onPressed: () {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('RP grafikas - netrukus')),
          );
        },
        icon: const Icon(LucideIcons.trendingUp, size: 16),
        label: const Text('RP progresas'),
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white70,
          side: const BorderSide(color: Colors.white24),
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }
}
