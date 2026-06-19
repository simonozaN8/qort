import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/models/sport_catalog_entry.dart';
import '../../core/services/blitz_service.dart';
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
  String _visibility = 'open';
  String _lobbyName = '';
  double _maxParticipants = 4;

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
    switch (format.toLowerCase()) {
      case '1v1':
        return 1;
      case '2v2':
        return 2;
      case '3v3':
      case '3x3':
        return 3;
      case '5v5':
        return 5;
      default:
        return 1;
    }
  }

  int get _teamCount {
    final teamSize = _teamSizeFromFormatStr(_selectedFormatCode);
    return (_maxParticipants / teamSize).ceil();
  }

  double get _price => BlitzService.calculatePrice(
        _pricingTiers,
        _maxParticipants.round(),
        _selectedFormatCode,
      );

  Future<void> _createLobby() async {
    final sport = _selectedSport;
    if (sport == null || _creating) return;

    setState(() => _creating = true);
    try {
      final lobby = await BlitzService.createLobby(
        sport: sport,
        format: _selectedFormatCode,
        maxParticipants: _maxParticipants.round(),
        matchesToWin: 1,
        validFor: const Duration(hours: 24),
        visibility: _visibility,
        name: _lobbyName.isEmpty ? null : _lobbyName,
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
                            final codes = _formatCodesForSport(val);
                            if (!codes.contains(_selectedFormatCode)) {
                              _selectedFormatCode = codes.first;
                            }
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
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: formats.map((code) {
                          final selected = code == _selectedFormatCode;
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
                            onSelected: (_) => setState(
                              () => _selectedFormatCode = code,
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 24),
                      _sectionLabel('MAKS. DALYVIŲ'),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '${_maxParticipants.round()} žaidėjų',
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: _accent.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Text(
                                  '${_maxParticipants.round()}',
                                  style: const TextStyle(
                                    color: _accent,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  '$_teamCount kmd.',
                                  style: TextStyle(
                                    color: _accent.withValues(alpha: 0.7),
                                    fontSize: 9,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: _maxParticipants,
                        min: 2,
                        max: 24,
                        divisions: 22,
                        activeColor: _accent,
                        inactiveColor: p.border,
                        label: _maxParticipants.round().toString(),
                        onChanged: (v) => setState(() => _maxParticipants = v),
                      ),
                      const SizedBox(height: 16),
                      _pricingCard(p),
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

  Widget _pricingCard(dynamic p) {
    final price = _price;
    final isFree = price <= 0;
    final maxP = _maxParticipants.round();
    final teamCount = _teamCount;
    final teamLabel =
        teamCount == 1 ? 'komandos' : 'komandų';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isFree
              ? Colors.green.withValues(alpha: 0.4)
              : _accent.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isFree ? LucideIcons.gift : LucideIcons.creditCard,
            color: isFree ? Colors.green : _accent,
            size: 28,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isFree ? 'NEMOKAMA' : 'KŪRĖJO MOKESTIS',
                  style: GoogleFonts.oswald(
                    color: p.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  isFree
                      ? 'Iki $teamCount $teamLabel ($maxP dalyviai) — nemokamai'
                      : '€${price.toStringAsFixed(2)} už $teamCount $teamLabel ($maxP dalyviai)',
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          Text(
            isFree ? '€0' : '€${price.toStringAsFixed(2)}',
            style: GoogleFonts.bebasNeue(
              fontSize: 28,
              color: isFree ? Colors.green : _accent,
            ),
          ),
        ],
      ),
    );
  }
}
