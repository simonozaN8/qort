import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/theme/qort_colors.dart';
import '../../core/utils/display_names.dart';
import 'tournament_placement.dart' show placeLabel;

/// Galutiniai turnyro rezultatai: podiumas + lentelė + share.
class ResultsTab extends StatefulWidget {
  final String tournamentId;
  final String tournamentName;
  final String sport;

  const ResultsTab({
    super.key,
    required this.tournamentId,
    required this.tournamentName,
    required this.sport,
  });

  @override
  State<ResultsTab> createState() => _ResultsTabState();
}

class _ResultsTabState extends State<ResultsTab> {
  List<Map<String, dynamic>> _results = [];
  bool _loading = true;
  String? _error;
  final GlobalKey _screenshotKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      debugPrint('[results] loading tournamentId=${widget.tournamentId}');

      // 1. Participants (be nested join — greičiau)
      final participants = await Supabase.instance.client
          .from('tournament_participants')
          .select(
            'final_place, earned_rp, earned_xp, user_id, team_name',
          )
          .eq('tournament_id', widget.tournamentId)
          .order('final_place', ascending: true);

      final list = <Map<String, dynamic>>[];
      for (final raw in (participants as List)) {
        if (raw is Map) list.add(Map<String, dynamic>.from(raw));
      }

      debugPrint('[results] participants count: ${list.length}');

      // Vietos atsiranda užbaigus turnyrą; be vietos lieka nežaidę dalyviai.
      if (list.every((p) => p['final_place'] == null)) {
        if (mounted) {
          setState(() {
            _results = [];
            _loading = false;
            _error = null;
          });
        }
        return;
      }

      // 2. Profiles vienu batch'u
      final userIds = list
          .map((p) => p['user_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();

      final profileMap = <String, Map<String, dynamic>>{};
      if (userIds.isNotEmpty) {
        final profiles = await Supabase.instance.client
            .from('profiles')
            .select('id, nickname, name, surname, photo_url, city')
            .inFilter('id', userIds);

        for (final raw in (profiles as List)) {
          if (raw is! Map) continue;
          final profile = Map<String, dynamic>.from(raw);
          final id = profile['id']?.toString();
          if (id != null) profileMap[id] = profile;
        }
      }

      // 3. Sujungti + rūšiuoti ASC pagal final_place
      final combined = list.map((p) {
        final userId = p['user_id']?.toString();
        return {
          ...p,
          'profile': userId != null ? profileMap[userId] : null,
        };
      }).toList()
        ..sort((a, b) {
          final pa = (a['final_place'] as num?)?.toInt() ?? 9999;
          final pb = (b['final_place'] as num?)?.toInt() ?? 9999;
          return pa.compareTo(pb);
        });

      debugPrint('[results] combined count: ${combined.length}');

      if (mounted) {
        setState(() {
          _results = combined;
          _loading = false;
          _error = null;
        });
      }
    } catch (e, stack) {
      debugPrint('[results] ERROR: $e');
      debugPrint('[results] STACK: $stack');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  String _formatName(Map<String, dynamic> row) {
    final team = row['team_name']?.toString().trim();
    if (team != null && team.isNotEmpty) return team;
    return DisplayNames.shortFromMap(
      row['profile'] as Map<String, dynamic>?,
      fallback: 'Žaidėjas',
    );
  }

  /// [slot]-asis nuo viršaus (vietos gali būti dalijamos, pvz. 1–2).
  Map<String, dynamic>? _bySlot(int slot) {
    if (_results.length < slot) return null;
    final row = _results[slot - 1];
    return row['final_place'] == null ? null : row;
  }

  String _placeText(Map<String, dynamic> row) {
    final place = (row['final_place'] as num?)?.toInt();
    if (place == null) return '–';
    return placeLabel(
      place,
      _results.where((r) => r['final_place'] == place).length,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFFEF9F27)),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.alertCircle, color: Colors.red, size: 48),
              const SizedBox(height: 12),
              Text(
                'Klaida užkraunant rezultatus',
                style: GoogleFonts.oswald(color: Colors.white70, fontSize: 16),
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(color: Colors.red, fontSize: 10),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () {
                  setState(() {
                    _loading = true;
                    _error = null;
                  });
                  _load();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFEF9F27),
                  foregroundColor: Colors.black,
                ),
                child: const Text('Bandyti dar kartą'),
              ),
            ],
          ),
        ),
      );
    }

    if (_results.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.trophy, color: Colors.white38, size: 48),
            const SizedBox(height: 12),
            Text(
              'Rezultatai dar nepaskelti',
              style: GoogleFonts.oswald(color: Colors.white54, fontSize: 16),
            ),
            const SizedBox(height: 4),
            const Text(
              'Kai turnyras bus baigtas, čia atsiras podiumas ir lentelė.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      child: Column(
        children: [
          RepaintBoundary(
            key: _screenshotKey,
            child: ColoredBox(
              color: QortColors.background,
              child: Column(
                children: [
                  _buildHeader(),
                  _buildPodium(),
                  const SizedBox(height: 8),
                  _buildResultsTable(),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _shareLink,
                    icon: const Icon(LucideIcons.link, size: 16),
                    label: const Text('Dalintis nuoroda'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _shareScreenshot,
                    icon: const Icon(LucideIcons.share2, size: 16),
                    label: const Text('Dalintis nuotrauka'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFEF9F27),
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(LucideIcons.trophy, color: Color(0xFFFFD700), size: 20),
              const SizedBox(width: 8),
              Text(
                'TURNYRO REZULTATAI',
                style: GoogleFonts.bebasNeue(
                  color: const Color(0xFFFFD700),
                  fontSize: 22,
                  letterSpacing: 2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            widget.tournamentName,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          if (widget.sport.isNotEmpty)
            Text(
              widget.sport,
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
        ],
      ),
    );
  }

  Widget _buildPodium() {
    final first = _bySlot(1);
    final second = _bySlot(2);
    final third = _bySlot(3);
    if (first == null && second == null && third == null) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: second != null
                ? _buildPodiumSlot(second, 2, 80)
                : const SizedBox(height: 80),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: first != null
                ? _buildPodiumSlot(first, 1, 110)
                : const SizedBox(height: 110),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: third != null
                ? _buildPodiumSlot(third, 3, 60)
                : const SizedBox(height: 60),
          ),
        ],
      ),
    );
  }

  Widget _buildPodiumSlot(
    Map<String, dynamic> result,
    int place,
    double height,
  ) {
    final profile = result['profile'] as Map<String, dynamic>?;
    final photoUrl = profile?['photo_url']?.toString();
    final name = _formatName(result);
    final rp = (result['earned_rp'] as num?)?.toInt() ?? 0;

    final Color medalColor;
    final IconData medalIcon;
    // Dalijantis vieta medalis pagal tikrą vietą, ne pagal pakylos laiptelį.
    switch ((result['final_place'] as num?)?.toInt() ?? place) {
      case 1:
        medalColor = const Color(0xFFFFD700);
        medalIcon = LucideIcons.crown;
        break;
      case 2:
        medalColor = const Color(0xFFC0C0C0);
        medalIcon = LucideIcons.medal;
        break;
      default:
        medalColor = const Color(0xFFCD7F32);
        medalIcon = LucideIcons.medal;
    }

    final avatarSize = place == 1 ? 72.0 : 56.0;

    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Container(
              width: avatarSize,
              height: avatarSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: medalColor, width: 3),
                boxShadow: [
                  BoxShadow(
                    color: medalColor.withValues(alpha: 0.35),
                    blurRadius: 12,
                  ),
                ],
              ),
              child: CircleAvatar(
                backgroundColor: Colors.grey[800],
                backgroundImage:
                    (photoUrl != null && photoUrl.isNotEmpty)
                        ? NetworkImage(photoUrl)
                        : null,
                child: (photoUrl == null || photoUrl.isEmpty)
                    ? Icon(
                        LucideIcons.user,
                        color: Colors.white54,
                        size: place == 1 ? 32 : 24,
                      )
                    : null,
              ),
            ),
            Positioned(
              bottom: -4,
              right: -4,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: QortColors.background,
                  shape: BoxShape.circle,
                  border: Border.all(color: medalColor),
                ),
                child: Icon(medalIcon, color: medalColor, size: 14),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          name,
          style: TextStyle(
            color: Colors.white,
            fontSize: place == 1 ? 13 : 11,
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          '+$rp RP',
          style: TextStyle(
            color: medalColor,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 4),
        Container(
          height: height,
          width: double.infinity,
          decoration: BoxDecoration(
            color: medalColor.withValues(alpha: 0.15),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
            border: Border.all(color: medalColor.withValues(alpha: 0.4)),
          ),
          child: Center(
            child: Text(
              _placeText(result),
              style: GoogleFonts.bebasNeue(color: medalColor, fontSize: 28),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildResultsTable() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 36,
                  child: Text(
                    '#',
                    style: GoogleFonts.bebasNeue(
                      color: Colors.white54,
                      fontSize: 14,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    'ŽAIDĖJAS',
                    style: GoogleFonts.bebasNeue(
                      color: Colors.white54,
                      fontSize: 14,
                    ),
                  ),
                ),
                SizedBox(
                  width: 64,
                  child: Text(
                    'RP',
                    textAlign: TextAlign.right,
                    style: GoogleFonts.bebasNeue(
                      color: const Color(0xFFEF9F27),
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
          ),
          ..._results.map((r) {
            final place = (r['final_place'] as num?)?.toInt() ?? 0;
            final profile = r['profile'] as Map<String, dynamic>?;
            final photoUrl = profile?['photo_url']?.toString();
            final rp = (r['earned_rp'] as num?)?.toInt() ?? 0;
            final isTop3 = place > 0 && place <= 3;

            final Color placeColor;
            if (place == 1) {
              placeColor = const Color(0xFFFFD700);
            } else if (place == 2) {
              placeColor = const Color(0xFFC0C0C0);
            } else if (place == 3) {
              placeColor = const Color(0xFFCD7F32);
            } else {
              placeColor = Colors.white54;
            }

            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: isTop3
                    ? placeColor.withValues(alpha: 0.06)
                    : Colors.transparent,
                border: Border(
                  bottom: BorderSide(
                    color: Colors.white.withValues(alpha: 0.05),
                  ),
                ),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 36,
                    child: Text(
                      _placeText(r),
                      style: GoogleFonts.bebasNeue(
                        color: placeColor,
                        fontSize: isTop3 ? 18 : 14,
                      ),
                    ),
                  ),
                  CircleAvatar(
                    radius: 16,
                    backgroundColor: Colors.grey[800],
                    backgroundImage:
                        (photoUrl != null && photoUrl.isNotEmpty)
                            ? NetworkImage(photoUrl)
                            : null,
                    child: (photoUrl == null || photoUrl.isEmpty)
                        ? const Icon(
                            LucideIcons.user,
                            size: 14,
                            color: Colors.white38,
                          )
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _formatName(r),
                      style: TextStyle(
                        color: isTop3 ? Colors.white : Colors.white70,
                        fontSize: 12,
                        fontWeight:
                            isTop3 ? FontWeight.bold : FontWeight.normal,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SizedBox(
                    width: 64,
                    child: Text(
                      r['final_place'] == null ? 'Nežaidė' : '+$rp RP',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        color: Color(0xFFEF9F27),
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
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

  Future<void> _shareLink() async {
    final url = 'https://app.qort.lt/tournament/${widget.tournamentId}';
    await Share.share(
      'Turnyras: ${widget.tournamentName} (${widget.sport})\nRezultatai: $url',
      subject: '${widget.tournamentName} rezultatai',
    );
  }

  Future<void> _shareScreenshot() async {
    try {
      final boundary = _screenshotKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return;

      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final bytes = byteData.buffer.asUint8List();

      final xfile = kIsWeb
          ? XFile.fromData(
              bytes,
              mimeType: 'image/png',
              name: 'tournament_results.png',
            )
          : await () async {
              final tempDir = await getTemporaryDirectory();
              final file = File('${tempDir.path}/tournament_results.png');
              await file.writeAsBytes(bytes);
              return XFile(file.path);
            }();

      await Share.shareXFiles(
        [xfile],
        text: '${widget.tournamentName} — ${widget.sport} turnyro rezultatai',
        subject: '${widget.tournamentName} rezultatai',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nepavyko dalintis: $e')),
      );
    }
  }
}
