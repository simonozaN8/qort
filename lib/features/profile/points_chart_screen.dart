import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/user_stats_service.dart';
import '../../core/theme/qort_design_system.dart';

/// XP / BP / RP istorijos grafikas + įvykių sąrašas.
class PointsChartScreen extends StatefulWidget {
  final String userId;
  final String type; // 'xp' | 'bp' | 'rp_current'
  final String? sport;

  const PointsChartScreen({
    super.key,
    required this.userId,
    required this.type,
    this.sport,
  });

  @override
  State<PointsChartScreen> createState() => _PointsChartScreenState();
}

class _PointsChartScreenState extends State<PointsChartScreen> {
  List<Map<String, dynamic>> _events = [];
  bool _loading = true;
  String? _error;
  int? _selectedIndex;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
      _selectedIndex = null;
    });
    try {
      List<Map<String, dynamic>> events;
      if (widget.type == 'xp') {
        events = await UserStatsService.getXpHistory(widget.userId);
      } else if (widget.type == 'bp') {
        events = await UserStatsService.getBpHistory(
          widget.userId,
          sport: widget.sport,
        );
      } else if (widget.type == 'rp_current') {
        events = await _loadRpHistory();
      } else {
        events = [];
      }

      if (mounted) {
        setState(() {
          _events = events;
          _loading = false;
        });
      }
    } catch (e, st) {
      debugPrint('PointsChart load error: $e');
      debugPrint('$st');
      if (mounted) {
        setState(() {
          _error = e.toString();
          _events = [];
          _loading = false;
        });
      }
    }
  }

  /// Visų sportų RP istorija iš `user_sports.rp_history` (be fake kalibracijos).
  Future<List<Map<String, dynamic>>> _loadRpHistory() async {
    final client = Supabase.instance.client;
    debugPrint('[loadRpHistory] userId=${widget.userId}');

    final result = await client
        .from('user_sports')
        .select('sport, rp_history')
        .eq('user_id', widget.userId);

    final rows = List<dynamic>.from(result as List);
    debugPrint('[loadRpHistory] user_sports count=${rows.length}');

    final events = <Map<String, dynamic>>[];

    for (final sport in rows) {
      if (sport is! Map) continue;
      final sportMap = Map<String, dynamic>.from(sport);
      final sportName = sportMap['sport']?.toString() ?? 'Nežinomas';
      final raw = sportMap['rp_history'];
      final history = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            history.add(Map<String, dynamic>.from(item));
          }
        }
      }

      debugPrint(
        '[loadRpHistory] sport=$sportName history=${history.length}',
      );

      var previousRp = 1000;
      for (final h in history) {
        final eventName = h['event']?.toString() ?? '';
        final lower = eventName.toLowerCase();
        final currentRp =
            int.tryParse(h['rp']?.toString() ?? '') ?? previousRp;

        if (lower.contains('kalibracija') || lower.contains('sistemos')) {
          previousRp = currentRp;
          continue;
        }

        final delta = h['delta'] != null
            ? (int.tryParse(h['delta'].toString()) ??
                currentRp - previousRp)
            : currentRp - previousRp;
        previousRp = currentRp;

        events.add({
          'date': h['date']?.toString() ?? '',
          'amount': delta,
          'action': 'rp_change',
          'label':
              '$sportName · ${eventName.isEmpty ? 'Turnyras' : eventName}',
          'cumulative': currentRp,
        });
      }
    }

    events.sort(
      (a, b) =>
          (a['date'] as String? ?? '').compareTo(b['date'] as String? ?? ''),
    );
    debugPrint('[loadRpHistory] total events=${events.length}');
    return events;
  }

  Color get _color {
    switch (widget.type) {
      case 'xp':
        return const Color(0xFFEF9F27);
      case 'bp':
        return QortDesignSystem.blitz;
      case 'rp_current':
        return const Color(0xFFEAB308);
      default:
        return Colors.white;
    }
  }

  String get _title {
    final sportSuffix = (widget.sport != null && widget.sport!.isNotEmpty)
        ? ' · ${widget.sport!.toUpperCase()}'
        : '';
    switch (widget.type) {
      case 'xp':
        return 'XP ISTORIJA';
      case 'bp':
        return 'BP ISTORIJA$sportSuffix';
      case 'rp_current':
        return 'EINAMASIS RP$sportSuffix';
      default:
        return 'GRAFIKAS';
    }
  }

  IconData get _emptyIcon {
    switch (widget.type) {
      case 'xp':
        return LucideIcons.star;
      case 'bp':
        return LucideIcons.zap;
      default:
        return LucideIcons.trendingUp;
    }
  }

  String get _emptyHint {
    switch (widget.type) {
      case 'xp':
        return 'Sužaisk mačus arba sukurk Blitz lobby, kad kauptum XP.';
      case 'bp':
        return 'Dalyvauk Blitz lobby, kad kauptum BP.';
      case 'rp_current':
        return 'Sužaisk turnyrą, kad pradėtum kaupti RP istoriją. Dabartinis RP: pradinis 1000.';
      default:
        return 'Duomenys atsiras kai atliksi veiksmus.';
    }
  }

  void _onChartTap(TapUpDetails details, BoxConstraints constraints) {
    if (_events.isEmpty) return;
    final n = _events.length;
    if (n == 1) {
      setState(() => _selectedIndex = 0);
      return;
    }
    final x = details.localPosition.dx;
    final index =
        ((x / constraints.maxWidth) * (n - 1)).round().clamp(0, n - 1);
    setState(() => _selectedIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          _title,
          style: TextStyle(
            fontFamily: 'Anton',
            letterSpacing: 2,
            color: _color,
          ),
        ),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: _color))
          : _events.isEmpty
              ? _buildEmptyState()
              : _buildContent(),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_error != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 20),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.4),
                  ),
                ),
                child: Text(
                  'Klaida: $_error',
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            Icon(
              _emptyIcon,
              color: _color.withValues(alpha: 0.5),
              size: 64,
            ),
            const SizedBox(height: 16),
            const Text(
              'NĖRA ISTORIJOS',
              style: TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontFamily: 'Anton',
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _emptyHint,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextButton.icon(
              onPressed: _loadData,
              icon: Icon(LucideIcons.refreshCw, size: 16, color: _color),
              label: Text(
                'Atnaujinti',
                style: TextStyle(color: _color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    final selected =
        _selectedIndex != null && _selectedIndex! < _events.length
            ? _events[_selectedIndex!]
            : null;

    return RefreshIndicator(
      onRefresh: _loadData,
      color: _color,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            height: 260,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _color.withValues(alpha: 0.3)),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => _onChartTap(d, constraints),
                  child: CustomPaint(
                    painter: _SimpleLineChartPainter(
                      _events,
                      _color,
                      selectedIndex: _selectedIndex,
                    ),
                    child: const SizedBox.expand(),
                  ),
                );
              },
            ),
          ),
          if (selected != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _color.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selected['label']?.toString() ?? '',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _formatDate(selected['date']?.toString() ?? ''),
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Builder(
                    builder: (_) {
                      final amt = int.tryParse(
                            selected['amount']?.toString() ?? '',
                          ) ??
                          0;
                      return Text(
                        '${amt >= 0 ? '+' : ''}$amt',
                        style: TextStyle(
                          color: amt >= 0 ? _color : Colors.redAccent,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '→ ${selected['cumulative'] ?? 0}',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          Text(
            '${_events.length} ĮVYKIŲ',
            style: TextStyle(
              color: _color,
              fontFamily: 'Anton',
              fontSize: 14,
              letterSpacing: 2,
            ),
          ),
          const SizedBox(height: 12),
          ..._events.asMap().entries.toList().reversed.map((entry) {
            final i = entry.key;
            final e = entry.value;
            final amount =
                int.tryParse(e['amount']?.toString() ?? '') ?? 0;
            final amountLabel = amount >= 0 ? '+$amount' : '$amount';
            final amountColor = amount >= 0 ? _color : Colors.redAccent;
            final isSelected = _selectedIndex == i;
            return GestureDetector(
              onTap: () => setState(() => _selectedIndex = i),
              child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: isSelected
                      ? _color.withValues(alpha: 0.15)
                      : Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(8),
                  border: isSelected
                      ? Border.all(color: _color.withValues(alpha: 0.5))
                      : null,
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: amountColor.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        amountLabel,
                        style: TextStyle(
                          color: amountColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e['label']?.toString() ?? '',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            _formatDate(e['date']?.toString() ?? ''),
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '${e['cumulative'] ?? 0}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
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

  String _formatDate(String iso) {
    if (iso.isEmpty) return '';
    try {
      final d = DateTime.parse(iso).toLocal();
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
      return '${months[d.month]} ${d.day} d.';
    } catch (_) {
      return '';
    }
  }
}

class _SimpleLineChartPainter extends CustomPainter {
  final List<Map<String, dynamic>> events;
  final Color color;
  final int? selectedIndex;

  _SimpleLineChartPainter(this.events, this.color, {this.selectedIndex});

  @override
  void paint(Canvas canvas, Size size) {
    if (events.isEmpty) return;

    const bottomPadding = 25.0;
    final chartHeight = size.height - bottomPadding;

    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;

    final fillPaint = Paint()
      ..color = color.withValues(alpha: 0.15)
      ..style = PaintingStyle.fill;

    final cumulatives =
        events.map((e) => (e['cumulative'] as num?)?.toInt() ?? 0).toList();
    final maxY = cumulatives.reduce((a, b) => a > b ? a : b);
    final minY = cumulatives.reduce((a, b) => a < b ? a : b);
    final range = (maxY - minY).abs();
    final effectiveMin = minY - range * 0.1;
    final effectiveMax = maxY + range * 0.1;
    final effectiveRange = (effectiveMax - effectiveMin).abs() < 0.001
        ? 1.0
        : (effectiveMax - effectiveMin);

    final n = events.length;
    if (n < 2) {
      final center = Offset(size.width / 2, chartHeight / 2);
      canvas.drawCircle(center, 6, Paint()..color = color);
      _drawDateLabel(
        canvas,
        events.first['date'],
        size.width / 2,
        size.height - 8,
        center: true,
      );
      return;
    }

    final path = Path();
    final fillPath = Path();

    for (var i = 0; i < n; i++) {
      final x = (i / (n - 1)) * size.width;
      final normalizedY = (cumulatives[i] - effectiveMin) / effectiveRange;
      final y = chartHeight - normalizedY * chartHeight;

      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, chartHeight);
        fillPath.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }

    fillPath.lineTo(size.width, chartHeight);
    fillPath.close();

    canvas.drawPath(fillPath, fillPaint);
    canvas.drawPath(path, paint);

    final dotPaint = Paint()..color = color;
    for (var i = 0; i < n; i++) {
      final x = (i / (n - 1)) * size.width;
      final normalizedY = (cumulatives[i] - effectiveMin) / effectiveRange;
      final y = chartHeight - normalizedY * chartHeight;
      final isSelected = selectedIndex == i;
      canvas.drawCircle(Offset(x, y), isSelected ? 6 : 4, dotPaint);
      canvas.drawCircle(
        Offset(x, y),
        isSelected ? 10 : 5,
        Paint()..color = color.withValues(alpha: isSelected ? 0.35 : 0.3),
      );
    }

    _drawDateLabel(canvas, events.first['date'], 0, size.height - 8);
    if (n > 2) {
      _drawDateLabel(
        canvas,
        events[n ~/ 2]['date'],
        size.width / 2,
        size.height - 8,
        center: true,
      );
    }
    _drawDateLabel(
      canvas,
      events.last['date'],
      size.width,
      size.height - 8,
      right: true,
    );
  }

  void _drawDateLabel(
    Canvas canvas,
    dynamic dateStr,
    double x,
    double y, {
    bool center = false,
    bool right = false,
  }) {
    if (dateStr == null) return;

    try {
      final d = DateTime.parse(dateStr.toString());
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
      final label = '${months[d.month]} ${d.day}';

      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(color: Colors.white38, fontSize: 9),
        ),
        textDirection: TextDirection.ltr,
      );
      tp.layout();

      var drawX = x;
      if (center) drawX = x - tp.width / 2;
      if (right) drawX = x - tp.width;

      tp.paint(canvas, Offset(drawX, y - tp.height));
    } catch (_) {}
  }

  @override
  bool shouldRepaint(covariant _SimpleLineChartPainter oldDelegate) {
    return oldDelegate.events != events ||
        oldDelegate.color != color ||
        oldDelegate.selectedIndex != selectedIndex;
  }
}
