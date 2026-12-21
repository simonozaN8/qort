import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/models/sport_catalog_entry.dart';
import '../../core/services/blitz_service.dart';
import '../../core/services/points_award_service.dart';
import '../../core/services/sports_catalog_service.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_mode_colors.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/sport_icons.dart';
import '../teams/team_formats.dart';
import 'lobby_screen.dart';

class CreateLobbyScreen extends StatefulWidget {
  const CreateLobbyScreen({super.key});

  @override
  State<CreateLobbyScreen> createState() => _CreateLobbyScreenState();
}

class _CreateLobbyScreenState extends State<CreateLobbyScreen> {
  static const _accent = QortModeColors.blitz;

  bool _loading = true;
  bool _creating = false;
  List<SportCatalogEntry> _sports = [];
  List<Map<String, dynamic>> _pricingTiers = [];

  String? _selectedSport;
  String _selectedFormatCode = '3x3';
  bool _isCustomFormat = false;
  String? _customFormat;
  String _visibility = 'open';
  String _matchFormat = 'round_robin';
  String _lobbyName = '';
  String _city = '';
  String _venue = '';
  String _locationNotes = '';
  int _slotsCount = 4; // bracket vietos (dalyviai arba komandos)
  int _durationDays = 1; // default: 1 diena
  DateTime _startDate = DateTime.now();
  bool _hostParticipates = true;
  int _groupCount = 2;
  int _groupAdvanceCount = 2;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    try {
      final sports = await SportsCatalogService.fetchActive();
      final tiers = await BlitzService.loadPricingTiers();
      if (!mounted) return;
      setState(() {
        _sports = sports;
        _pricingTiers = tiers;
        if (_sports.isNotEmpty) {
          _selectedSport = _sports.first.name;
          _selectedFormatCode = _formatCodesForSport(_selectedSport!).first;
        }
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<String> _formatCodesForSport(String sport) {
    SportCatalogEntry? entry;
    for (final s in _sports) {
      if (s.name == sport) {
        entry = s;
        break;
      }
    }
    final dbCodes = entry?.allowedFormats ?? [];
    final templateCodes =
        TeamFormatCatalog.getFormats(sport).map((f) => f.code).toList();

    final merged = <String>[];
    for (final code in [...dbCodes, ...templateCodes]) {
      if (!merged.contains(code)) merged.add(code);
    }
    return merged.isEmpty ? ['1v1', '2v2'] : merged;
  }

  String _formatLabel(String code) {
    final formats = TeamFormatCatalog.getFormats(_selectedSport ?? '');
    for (final f in formats) {
      if (f.code == code) return f.label;
    }
    return code;
  }

  int _teamSizeFromFormatStr(String format) {
    final f = format.toLowerCase().trim();
    final m = RegExp(r'^(\d+)[vx](\d+)$').firstMatch(f);
    if (m != null) {
      return int.tryParse(m.group(1)!) ?? 1;
    }
    return 1;
  }

  int _getTeamSize() => _teamSizeFromFormatStr(_selectedFormatCode);

  int get _totalPlayers => _slotsCount * _getTeamSize();

  Future<void> _createLobby() async {
    final sport = _selectedSport;
    if (sport == null || _creating) return;

    setState(() => _creating = true);
    try {
      // 1. Dienos limito patikra
      final limitCheck = await BlitzService.checkDailyLimit();

      if (limitCheck['can_create'] != true) {
        if (!mounted) return;

        if (limitCheck['requires_payment'] == true) {
          setState(() => _creating = false);
          final amount =
              (limitCheck['payment_amount_eur'] as num?)?.toDouble() ?? 10;
          final paid = await _showPremiumPaymentDialog(amount: amount);
          if (!paid || !mounted) return;
          setState(() => _creating = true);
        } else if (limitCheck['reason'] == 'max_reached') {
          final maxPremium =
              (limitCheck['max_premium'] as num?)?.toInt() ?? 8;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Šiandien pasiektas $maxPremium lobby limitas. Bandyk rytoj.',
              ),
              backgroundColor: Colors.red,
            ),
          );
          return;
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Negalima kurti: ${limitCheck['reason'] ?? 'limitas'}',
              ),
              backgroundColor: Colors.red,
            ),
          );
          return;
        }
      }

      // 2. Kurti lobby
      final teamSize = _getTeamSize();
      final validGroupCounts = _validGroupCounts(_slotsCount);
      final effectiveGroupCount = validGroupCounts.contains(_groupCount)
          ? _groupCount
          : (validGroupCounts.isNotEmpty ? validGroupCounts.first : 2);
      final groupSizes =
          _calculateGroupSizes(_slotsCount, effectiveGroupCount);
      final perGroupMax =
          groupSizes.isEmpty ? 2 : groupSizes.reduce((a, b) => a > b ? a : b);
      final allowedAdvance =
          [2, 3, 4].where((n) => n <= perGroupMax).toList();
      final advanceCount = allowedAdvance.contains(_groupAdvanceCount)
          ? _groupAdvanceCount
          : (allowedAdvance.isNotEmpty ? allowedAdvance.first : 2);

      final lobby = await BlitzService.createLobby(
        sport: sport,
        format: _selectedFormatCode,
        maxParticipants: _totalPlayers,
        slotsCount: _slotsCount,
        matchesToWin: 1,
        validFor: Duration(days: _durationDays),
        startDate: _startDate,
        visibility: _visibility,
        matchFormat: _matchFormat,
        hostParticipates: _hostParticipates,
        groupCount:
            _matchFormat == 'groups_playoff' ? effectiveGroupCount : null,
        groupAdvanceCount:
            _matchFormat == 'groups_playoff' ? advanceCount : null,
        name: _lobbyName.isEmpty ? null : _lobbyName,
        teamSize: teamSize > 1 ? '${teamSize}v$teamSize' : '1v1',
        city: _city.isEmpty ? null : _city,
        venue: _venue.isEmpty ? null : _venue,
        locationNotes: _locationNotes.isEmpty ? null : _locationNotes,
      );

      if (!mounted) return;

      await PointsAwardService.awardXpAction(
        context: context,
        actionCode: 'blitz_lobby_created',
        referenceId: lobby['id'].toString(),
      );

      if (!mounted) return;

      final price = (lobby['price_paid_eur'] as num?)?.toDouble() ?? 0;
      final paymentCode = lobby['payment_code']?.toString();
      final joinCode = lobby['join_code']?.toString() ?? '';

      if (price > 0 && paymentCode != null) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: QortColors.surface,
            title: Text(
              'MOKĖJIMAS REIKALINGAS',
              style: GoogleFonts.bebasNeue(fontSize: 22),
            ),
            content: Text(
              'Lobby kodas: $joinCode\n\n'
              'Mokėjimo kodas: $paymentCode\n'
              'Suma: €${price.toStringAsFixed(2)}\n\n'
              'Lobby bus aktyvuotas po apmokėjimo.',
              style: const TextStyle(color: QortColors.textSecondary),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Supratau'),
              ),
            ],
          ),
        );
      }

      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => LobbyScreen(lobbyId: lobby['id'].toString()),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<bool> _showPremiumPaymentDialog({required double amount}) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: Text(
          'DIENOS LIMITAS PASIEKTAS',
          style: GoogleFonts.bebasNeue(fontSize: 22, color: _accent),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Šiandien jau sukūrei 1 nemokamą lobby.',
              style: TextStyle(color: Colors.white),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _accent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _accent.withValues(alpha: 0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Sumokėk ${amount.toStringAsFixed(0)} €',
                    style: const TextStyle(
                      color: _accent,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Text(
                    'ir gauk iki 5 lobby šiandien',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Mokėjimas per QORT IBAN. Patvirtinimas kol kas simuliacinis.',
              style: TextStyle(color: Colors.white54, fontSize: 11),
            ),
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
            onPressed: () async {
              await BlitzService.markDailyPremium(amount: amount);
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: _accent,
              foregroundColor: Colors.black,
            ),
            child: const Text('Sumokėti'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final formats = _selectedSport != null
        ? _formatCodesForSport(_selectedSport!)
        : <String>[];

    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(
        backgroundColor: p.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(LucideIcons.arrowLeft, color: p.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          'SUKURTI LOBBY',
          style: GoogleFonts.bebasNeue(
            fontSize: 24,
            letterSpacing: 1.5,
            color: p.textPrimary,
          ),
        ),
        centerTitle: true,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _accent))
          : Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      _sectionLabel('VIETA'),
                      const SizedBox(height: 8),
                      _buildLocationSection(p),
                      const SizedBox(height: 24),
                      _sectionLabel('PAVADINIMAS'),
                      const SizedBox(height: 8),
                      _buildNameField(p),
                      const SizedBox(height: 24),
                      _sectionLabel('SPORTO ŠAKA'),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: _selectedSport,
                        dropdownColor: p.surface,
                        style: TextStyle(color: p.textPrimary),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: p.surface,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: p.border),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: p.border),
                          ),
                        ),
                        items: _sports
                            .map(
                              (s) => DropdownMenuItem(
                                value: s.name,
                                child: Row(
                                  children: [
                                    SportIcons.icon(s.name, size: 18),
                                    const SizedBox(width: 10),
                                    Text(s.name),
                                  ],
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          if (val == null) return;
                          setState(() {
                            _selectedSport = val;
                            _isCustomFormat = false;
                            _customFormat = null;
                            final codes = _formatCodesForSport(val);
                            _selectedFormatCode =
                                codes.isNotEmpty ? codes.first : '1v1';
                          });
                        },
                      ),
                      const SizedBox(height: 24),
                      _sectionLabel('LOBBY TIPAS'),
                      const SizedBox(height: 10),
                      _buildVisibilitySelector(p),
                      const SizedBox(height: 24),
                      _sectionLabel('FORMATAS'),
                      const SizedBox(height: 10),
                      _buildFormatSelector(p, formats),
                      const SizedBox(height: 24),
                      _sectionLabel('MAČŲ FORMATAS'),
                      const SizedBox(height: 10),
                      _buildMatchFormatSelector(p),
                      if (_matchFormat == 'groups_playoff') ...[
                        const SizedBox(height: 24),
                        _sectionLabel('PLAYOFF SISTEMA'),
                        const SizedBox(height: 10),
                        _buildGroupAdvanceSelector(p),
                      ],
                      const SizedBox(height: 24),
                      _sectionLabel('TRUKMĖ'),
                      const SizedBox(height: 10),
                      _buildDurationSelector(p),
                      const SizedBox(height: 24),
                      _sectionLabel('PRADŽIA'),
                      const SizedBox(height: 10),
                      _buildStartDateSelector(p),
                      const SizedBox(height: 24),
                      _sectionLabel('TAVO VAIDMUO'),
                      const SizedBox(height: 10),
                      _buildHostRoleSelector(p),
                      const SizedBox(height: 24),
                      _sectionLabel('VIETŲ SKAIČIUS'),
                      const SizedBox(height: 10),
                      _buildSlotsSelector(p),
                      const SizedBox(height: 16),
                      _buildPriceIndicator(),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: ElevatedButton(
                      onPressed: _creating || _selectedSport == null
                          ? null
                          : _createLobby,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accent,
                        disabledBackgroundColor: p.border,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: _creating
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              'SUKURTI LOBBY',
                              style: GoogleFonts.bebasNeue(
                                fontSize: 22,
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildDurationSelector(dynamic p) {
    return Wrap(
      spacing: 8,
      children: [1, 2, 3].map((d) {
        final selected = _durationDays == d;
        return ChoiceChip(
          label: Text('$d ${d == 1 ? "diena" : "dienos"}'),
          selected: selected,
          onSelected: (_) => setState(() => _durationDays = d),
          selectedColor: _accent.withValues(alpha: 0.25),
          backgroundColor: p.surface,
          labelStyle: TextStyle(
            color: selected ? _accent : p.textPrimary,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
          side: BorderSide(
            color: selected ? _accent : p.border,
          ),
        );
      }).toList(),
    );
  }

  Widget _buildStartDateSelector(dynamic p) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final startDay =
        DateTime(_startDate.year, _startDate.month, _startDate.day);
    final endDate = _startDate.add(Duration(days: _durationDays));

    final options = <Map<String, dynamic>>[
      {'label': 'Šiandien', 'offset': 0},
      {'label': 'Rytoj', 'offset': 1},
      {'label': 'Poryt', 'offset': 2},
      {'label': 'Pasirinkti', 'offset': null},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: options.map((opt) {
            final offset = opt['offset'] as int?;
            final isCustom = offset == null;
            final bool selected;
            if (isCustom) {
              selected = startDay.difference(today).inDays > 2;
            } else {
              selected = startDay == today.add(Duration(days: offset));
            }

            return ChoiceChip(
              label: Text(opt['label'] as String),
              selected: selected,
              selectedColor: _accent.withValues(alpha: 0.25),
              backgroundColor: p.surface,
              labelStyle: TextStyle(
                color: selected ? _accent : p.textPrimary,
                fontWeight:
                    selected ? FontWeight.bold : FontWeight.normal,
              ),
              side: BorderSide(
                color: selected ? _accent : p.border,
              ),
              onSelected: (_) async {
                if (isCustom) {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _startDate.isBefore(now) ? now : _startDate,
                    firstDate: today,
                    lastDate: today.add(const Duration(days: 60)),
                    builder: (context, child) => Theme(
                      data: Theme.of(context).copyWith(
                        colorScheme: const ColorScheme.dark(
                          primary: _accent,
                          onPrimary: Colors.black,
                          surface: Color(0xFF1A1A1A),
                          onSurface: Colors.white,
                        ),
                      ),
                      child: child!,
                    ),
                  );
                  if (picked != null) {
                    setState(() {
                      _startDate = DateTime(
                        picked.year,
                        picked.month,
                        picked.day,
                        _startDate.hour,
                        _startDate.minute,
                      );
                    });
                  }
                } else if (offset == 0) {
                  setState(() {
                    final n = DateTime.now();
                    var candidate = DateTime(
                      n.year,
                      n.month,
                      n.day,
                      _startDate.hour,
                      _startDate.minute,
                    );
                    if (candidate.isBefore(n)) candidate = n;
                    _startDate = candidate;
                  });
                } else {
                  setState(() {
                    final day = today.add(Duration(days: offset));
                    _startDate = DateTime(
                      day.year,
                      day.month,
                      day.day,
                      _startDate.hour,
                      _startDate.minute,
                    );
                  });
                }
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Icon(LucideIcons.clock, color: _accent, size: 14),
            const SizedBox(width: 6),
            Text(
              'Pradžios valanda:',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: () async {
                final picked = await showTimePicker(
                  context: context,
                  initialTime: TimeOfDay(
                    hour: _startDate.hour,
                    minute: _startDate.minute,
                  ),
                  builder: (context, child) => Theme(
                    data: Theme.of(context).copyWith(
                      colorScheme: const ColorScheme.dark(
                        primary: _accent,
                        onPrimary: Colors.black,
                        surface: Color(0xFF1A1A1A),
                        onSurface: Colors.white,
                      ),
                    ),
                    child: child!,
                  ),
                );
                if (picked != null) {
                  setState(() {
                    _startDate = DateTime(
                      _startDate.year,
                      _startDate.month,
                      _startDate.day,
                      picked.hour,
                      picked.minute,
                    );
                  });
                }
              },
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: _accent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: _accent.withValues(alpha: 0.4)),
                ),
                child: Text(
                  '${_startDate.hour.toString().padLeft(2, '0')}:'
                  '${_startDate.minute.toString().padLeft(2, '0')}',
                  style: const TextStyle(
                    color: _accent,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              const Icon(LucideIcons.calendarClock, color: _accent, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${_formatLtDateTime(_startDate)} → ${_formatLtDateTime(endDate)}',
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatLtDate(DateTime d) {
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
    return '${d.day} ${months[d.month]}';
  }

  String _formatLtDateTime(DateTime d) {
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    return '${_formatLtDate(d)} $hh:$mm';
  }

  Widget _buildLocationSection(dynamic p) {
    InputDecoration deco({
      required String label,
      required String hint,
      IconData? icon,
    }) {
      return InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: const TextStyle(color: _accent),
        hintStyle: TextStyle(color: p.textSecondary.withValues(alpha: 0.6)),
        filled: true,
        fillColor: p.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: _accent),
        ),
        prefixIcon: icon != null
            ? Icon(icon, color: p.textSecondary, size: 18)
            : null,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          decoration: deco(
            label: 'Miestas',
            hint: 'pvz., Vilnius',
            icon: LucideIcons.mapPin,
          ),
          style: TextStyle(color: p.textPrimary),
          onChanged: (v) => setState(() => _city = v.trim()),
        ),
        const SizedBox(height: 10),
        TextField(
          decoration: deco(
            label: 'Aikštelė / Kortas / Salė',
            hint: 'pvz., Vingio parko krepšinio aikštelė',
            icon: LucideIcons.landmark,
          ),
          style: TextStyle(color: p.textPrimary),
          onChanged: (v) => setState(() => _venue = v.trim()),
        ),
        const SizedBox(height: 10),
        TextField(
          maxLines: 2,
          decoration: deco(
            label: 'Pastabos (nebūtina)',
            hint: 'pvz., 2 aikštelės iš eilės, atsinešti savo kamuolį',
          ),
          style: TextStyle(color: p.textPrimary),
          onChanged: (v) => setState(() => _locationNotes = v.trim()),
        ),
      ],
    );
  }

  Widget _buildNameField(dynamic p) {
    return TextField(
      decoration: InputDecoration(
        hintText: 'pvz., Vakaro Blitz, Krepšinis 3v3, Gatvės turnyras',
        hintStyle: TextStyle(color: p.textSecondary.withValues(alpha: 0.6)),
        filled: true,
        fillColor: p.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: _accent),
        ),
      ),
      style: TextStyle(color: p.textPrimary),
      onChanged: (v) => setState(() => _lobbyName = v.trim()),
    );
  }

  Widget _buildSlotsSelector(dynamic p) {
    final teamSize = _getTeamSize();
    final totalPlayers = _totalPlayers;
    final unitLabel = teamSize > 1 ? 'kom.' : 'dalyv.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [2, 4, 6, 8, 10, 12, 14, 16].map((slots) {
            final selected = _slotsCount == slots;
            return ChoiceChip(
              label: Text('$slots $unitLabel'),
              selected: selected,
              selectedColor: _accent.withValues(alpha: 0.25),
              backgroundColor: p.surface,
              labelStyle: TextStyle(
                color: selected ? _accent : p.textPrimary,
                fontWeight:
                    selected ? FontWeight.bold : FontWeight.normal,
                fontSize: 12,
              ),
              side: BorderSide(
                color: selected ? _accent : p.border,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              onSelected: (_) => setState(() => _slotsCount = slots),
            );
          }).toList(),
        ),
        if (teamSize > 1) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                LucideIcons.users,
                color: _accent.withValues(alpha: 0.6),
                size: 14,
              ),
              const SizedBox(width: 6),
              Text(
                '= $totalPlayers dalyviai iš viso',
                style: TextStyle(
                  color: _accent.withValues(alpha: 0.85),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildPriceIndicator() {
    final teamSize = _getTeamSize();
    final totalPlayers = _totalPlayers;
    final unitLabel = teamSize > 1 ? 'komandos' : 'dalyviai';
    final price =
        BlitzService.calculatePriceBySlots(_pricingTiers, _slotsCount);

    late final Color color;
    late final IconData icon;
    late final String label;

    if (price <= 0) {
      color = Colors.green;
      icon = LucideIcons.gift;
      label = 'NEMOKAMAI';
    } else if (price <= 10) {
      color = Colors.orange;
      icon = LucideIcons.euro;
      label = '${price.toStringAsFixed(0)} €';
    } else {
      color = const Color(0xFFEF4444);
      icon = LucideIcons.euro;
      label = '${price.toStringAsFixed(0)} €';
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                Text(
                  '$_slotsCount $unitLabel'
                  '${teamSize > 1 ? ' ($totalPlayers dalyvių)' : ''}',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFormatSelector(dynamic p, List<String> officialFormats) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ...officialFormats.map((code) {
              final selected =
                  !_isCustomFormat && code == _selectedFormatCode;
              return ChoiceChip(
                label: Text(_formatLabel(code)),
                selected: selected,
                selectedColor: _accent.withValues(alpha: 0.25),
                backgroundColor: p.surface,
                labelStyle: TextStyle(
                  color: selected ? _accent : p.textPrimary,
                  fontWeight:
                      selected ? FontWeight.bold : FontWeight.normal,
                ),
                side: BorderSide(
                  color: selected ? _accent : p.border,
                ),
                onSelected: (_) => setState(() {
                  _selectedFormatCode = code;
                  _isCustomFormat = false;
                  _customFormat = null;
                }),
              );
            }),
            ChoiceChip(
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.plus,
                    size: 12,
                    color: _isCustomFormat ? _accent : p.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  const Text('Kiti formatai'),
                ],
              ),
              selected: _isCustomFormat,
              selectedColor: _accent.withValues(alpha: 0.25),
              backgroundColor: p.surface,
              labelStyle: TextStyle(
                color: _isCustomFormat ? _accent : p.textPrimary,
                fontWeight:
                    _isCustomFormat ? FontWeight.bold : FontWeight.normal,
              ),
              side: BorderSide(
                color: _isCustomFormat ? _accent : p.border,
              ),
              onSelected: (_) {
                setState(() => _isCustomFormat = true);
                _showCustomFormatDialog(p, officialFormats);
              },
            ),
          ],
        ),
        if (_isCustomFormat && _customFormat != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(LucideIcons.settings, color: _accent, size: 14),
              const SizedBox(width: 6),
              Text(
                'Custom: $_customFormat',
                style: const TextStyle(
                  color: _accent,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: () => _showCustomFormatDialog(p, officialFormats),
                child: Text(
                  'keisti',
                  style: TextStyle(
                    color: _accent.withValues(alpha: 0.7),
                    fontSize: 11,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _showCustomFormatDialog(
    dynamic p,
    List<String> officialFormats,
  ) async {
    final parts = (_customFormat ?? '1v1')
        .toLowerCase()
        .split(RegExp(r'[vx]'));
    final p1Ctrl = TextEditingController(
      text: parts.isNotEmpty ? parts[0] : '1',
    );
    final p2Ctrl = TextEditingController(
      text: parts.length > 1 ? parts[1] : '1',
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'CUSTOM FORMATAS',
          style: TextStyle(
            color: _accent,
            fontFamily: 'Anton',
            letterSpacing: 1.5,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Kiek dalyvių kiekvienoje komandoje?',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: p1Ctrl,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      labelText: 'Komanda 1',
                      labelStyle:
                          const TextStyle(color: _accent, fontSize: 11),
                      border: const OutlineInputBorder(),
                      enabledBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: Colors.white24),
                      ),
                      focusedBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: _accent),
                      ),
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'v',
                    style: TextStyle(
                      color: _accent,
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Expanded(
                  child: TextField(
                    controller: p2Ctrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      labelText: 'Komanda 2',
                      labelStyle:
                          const TextStyle(color: _accent, fontSize: 11),
                      border: const OutlineInputBorder(),
                      enabledBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: Colors.white24),
                      ),
                      focusedBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: _accent),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.orange.withValues(alpha: 0.3),
                ),
              ),
              child: const Row(
                children: [
                  Icon(LucideIcons.info, color: Colors.orange, size: 14),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Custom formatas — ne oficialios sporto taisyklės',
                      style: TextStyle(color: Colors.orange, fontSize: 10),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() {
                _isCustomFormat = false;
                _customFormat = null;
                _selectedFormatCode = officialFormats.isNotEmpty
                    ? officialFormats.first
                    : '1v1';
              });
            },
            child: const Text(
              'Atšaukti',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              final side1 = int.tryParse(p1Ctrl.text.trim()) ?? 0;
              final side2 = int.tryParse(p2Ctrl.text.trim()) ?? 0;

              if (side1 < 1 ||
                  side1 > 20 ||
                  side2 < 1 ||
                  side2 > 20) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(
                    content: Text('Skaičius turi būti 1–20'),
                  ),
                );
                return;
              }

              setState(() {
                _customFormat = '${side1}v$side2';
                _selectedFormatCode = _customFormat!;
                _isCustomFormat = true;
              });
              Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: _accent,
              foregroundColor: Colors.black,
            ),
            child: const Text('Nustatyti'),
          ),
        ],
      ),
    );
  }

  Widget _buildMatchFormatSelector(dynamic p) {
    return Column(
      children: [
        _matchFormatOption(
          p,
          value: 'round_robin',
          title: 'ROUND-ROBIN',
          subtitle: 'Visi su visais (balansuota)',
          icon: LucideIcons.rotateCcw,
        ),
        const SizedBox(height: 8),
        _matchFormatOption(
          p,
          value: 'single_elimination',
          title: 'SINGLE ELIMINATION',
          subtitle: 'Bracket - pralaimėjęs iškrenta',
          icon: LucideIcons.trophy,
        ),
        const SizedBox(height: 8),
        _matchFormatOption(
          p,
          value: 'groups_playoff',
          title: 'GRUPĖS + PLAYOFF',
          subtitle: '2 arba 4 grupės, tada atkrintamosios',
          icon: LucideIcons.layoutGrid,
        ),
      ],
    );
  }

  Widget _buildHostRoleSelector(dynamic p) {
    return Column(
      children: [
        _hostRoleOption(
          p,
          value: true,
          title: 'DALYVAUJU IR ORGANIZUOJU',
          subtitle: 'Aš žaisiu kartu su kitais',
          icon: LucideIcons.userPlus,
        ),
        const SizedBox(height: 8),
        _hostRoleOption(
          p,
          value: false,
          title: 'TIK ORGANIZUOJU',
          subtitle: 'Teisėjas, tik prižiūriu (pvz. treneris, klubo savininkas)',
          icon: LucideIcons.userCog,
        ),
      ],
    );
  }

  Widget _hostRoleOption(
    dynamic p, {
    required bool value,
    required String title,
    required String subtitle,
    required IconData icon,
  }) {
    final selected = _hostParticipates == value;
    return InkWell(
      onTap: () => setState(() => _hostParticipates = value),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? _accent.withValues(alpha: 0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? _accent : p.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              color: selected ? _accent : p.textSecondary,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: selected ? _accent : p.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<int> _validGroupCounts(int slotsCount) {
    final valid = <int>[];
    for (final gc in [2, 3, 4]) {
      if ((slotsCount / gc).floor() >= 2) valid.add(gc);
    }
    return valid;
  }

  /// Tolygus dalinimas: likutis eina į pirmas grupes (didesnės pirmos).
  List<int> _calculateGroupSizes(int totalCount, int groupCount) {
    if (groupCount <= 0) return [];
    final baseSize = totalCount ~/ groupCount;
    final remainder = totalCount % groupCount;
    return List.generate(
      groupCount,
      (i) => i < remainder ? baseSize + 1 : baseSize,
    );
  }

  String _formatGroupSizes(List<int> sizes, bool isTeams) {
    final unit = isTeams ? 'kom.' : 'daly.';
    return sizes.map((s) => '$s $unit').join(' + ');
  }

  Widget _buildGroupAdvanceSelector(dynamic p) {
    final teamSize = _getTeamSize();
    final slotsCount = _slotsCount;
    final validGroupCounts = _validGroupCounts(slotsCount);
    final effectiveGroupCount = validGroupCounts.contains(_groupCount)
        ? _groupCount
        : (validGroupCounts.isNotEmpty ? validGroupCounts.first : 2);

    final groupSizes = _calculateGroupSizes(slotsCount, effectiveGroupCount);
    final perGroupMax =
        groupSizes.isEmpty ? 2 : groupSizes.reduce((a, b) => a > b ? a : b);

    final allowedAdvance =
        [2, 3, 4].where((n) => n <= perGroupMax).toList();
    final effectiveAdvance = allowedAdvance.contains(_groupAdvanceCount)
        ? _groupAdvanceCount
        : (allowedAdvance.isNotEmpty ? allowedAdvance.first : 2);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Grupių skaičius:',
          style: TextStyle(color: p.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: validGroupCounts.map((n) {
            final selected = effectiveGroupCount == n;
            return ChoiceChip(
              label: Text('$n ${n == 1 ? "grupė" : "grupės"}'),
              selected: selected,
              onSelected: (_) => setState(() {
                _groupCount = n;
                final maxSize = _calculateGroupSizes(slotsCount, n)
                    .reduce((a, b) => a > b ? a : b);
                if (_groupAdvanceCount > maxSize) {
                  _groupAdvanceCount = maxSize < 2 ? maxSize : 2;
                }
              }),
              selectedColor: _accent.withValues(alpha: 0.25),
              backgroundColor: p.surface,
              labelStyle: TextStyle(
                color: selected ? _accent : p.textPrimary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
              side: BorderSide(
                color: selected ? _accent : p.border,
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _accent.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              const Icon(LucideIcons.info, color: _accent, size: 14),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _formatGroupSizes(groupSizes, teamSize > 1),
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Kiek iš kiekvienos grupės pereis į playoff?',
          style: TextStyle(color: p.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: allowedAdvance.map((n) {
            final selected = effectiveAdvance == n;
            final totalPlayoff = effectiveGroupCount * n;
            return ChoiceChip(
              label: Text('$n (playoff = $totalPlayoff)'),
              selected: selected,
              onSelected: (_) => setState(() => _groupAdvanceCount = n),
              selectedColor: _accent.withValues(alpha: 0.25),
              backgroundColor: p.surface,
              labelStyle: TextStyle(
                color: selected ? _accent : p.textPrimary,
                fontSize: 11,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
              side: BorderSide(
                color: selected ? _accent : p.border,
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _matchFormatOption(
    dynamic p, {
    required String value,
    required String title,
    required String subtitle,
    required IconData icon,
  }) {
    final selected = _matchFormat == value;
    return InkWell(
      onTap: () => setState(() => _matchFormat = value),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? _accent.withValues(alpha: 0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? _accent : p.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              color: selected ? _accent : p.textSecondary,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: selected ? _accent : p.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVisibilitySelector(dynamic p) {
    return Column(
      children: [
        _visibilityOption(
          p,
          value: 'open',
          title: 'ATVIRAS',
          subtitle: 'Matomas Blitz ekrane, visi gali prisijungti',
          icon: LucideIcons.eye,
        ),
        const SizedBox(height: 8),
        _visibilityOption(
          p,
          value: 'closed',
          title: 'UŽDARAS',
          subtitle: 'Tik pagal kodą / QR — pažįstamiems',
          icon: LucideIcons.lock,
        ),
      ],
    );
  }

  Widget _visibilityOption(
    dynamic p, {
    required String value,
    required String title,
    required String subtitle,
    required IconData icon,
  }) {
    final selected = _visibility == value;
    return InkWell(
      onTap: () => setState(() => _visibility = value),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? _accent.withValues(alpha: 0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? _accent : p.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              color: selected ? _accent : p.textSecondary,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: selected ? _accent : p.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(color: p.textSecondary, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Text(
      text,
      style: GoogleFonts.oswald(
        color: QortColors.textSecondary,
        fontSize: 12,
        letterSpacing: 1,
      ),
    );
  }
}
