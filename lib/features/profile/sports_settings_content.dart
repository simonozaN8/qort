import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models/sport_catalog_entry.dart';
import '../../core/services/sports_catalog_service.dart';
import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/sport_levels.dart';
import '../../core/utils/sport_icons.dart';
import 'settings_save_feedback.dart';
import 'user_model.dart';

class SportsSettingsContent extends StatefulWidget {
  final UserProfile user;

  const SportsSettingsContent({super.key, required this.user});

  @override
  State<SportsSettingsContent> createState() => _SportsSettingsContentState();
}

class _SportsSettingsContentState extends State<SportsSettingsContent>
    with AutomaticKeepAliveClientMixin {
  late Map<String, SportDetails> _tempSports;
  String? _sportToAdd;
  bool _isLoading = false;

  // NAUJI KINTAMIEJI KATALOGUI IŠ SUPABASE
  bool _isLoadingCatalog = true;
  List<Map<String, dynamic>> _catalog = [];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _tempSports = {for (var sport in widget.user.sportsList) sport.name: sport};
    _fetchCatalog(); // Parsiunčiame sporto šakas iš Supabase
  }

  // --- TRAUKIAME SPORTO ŠAKAS IŠ DUOMENŲ BAZĖS ---
  Future<void> _fetchCatalog() async {
    try {
      final maps = await SportsCatalogService.fetchActiveMaps(force: true);

      if (mounted) {
        setState(() {
          _catalog = maps;
          _syncLevelDescriptionsFromCatalog();
          _isLoadingCatalog = false;
        });
      }
    } catch (e) {
      debugPrint("Klaida kraunant katalogą: $e");
      if (mounted) setState(() => _isLoadingCatalog = false);
    }
  }

  Future<void> _saveToSupabase() async {
    setState(() => _isLoading = true);
    final userId =
        Supabase.instance.client.auth.currentUser?.id ?? widget.user.id;

    debugPrint('[sports save] pradžia userId=$userId');
    debugPrint('[sports save] temp count=${_tempSports.length}');
    for (final s in _tempSports.values) {
      debugPrint(
        '[sports save] local: ${s.name} level=${s.level} rp=${s.rp}',
      );
    }

    try {
      final supabase = Supabase.instance.client;

      debugPrint('[sports save] fetching existing...');
      final existingRows = await supabase
          .from('user_sports')
          .select('id, sport')
          .eq('user_id', userId)
          .timeout(const Duration(seconds: 20));

      final existingList = List<Map<String, dynamic>>.from(
        (existingRows as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );
      debugPrint('[sports save] DB existing=${existingList.length}');

      for (final row in existingList) {
        final sportName = row['sport']?.toString() ?? '';
        if (!_tempSports.containsKey(sportName)) {
          debugPrint('[sports save] delete: $sportName');
          await supabase.from('user_sports').delete().eq('id', row['id']);
        }
      }

      for (final sport in _tempSports.values) {
        final entry = _catalogEntryFor(sport.name);
        final description = sport.description.isNotEmpty
            ? sport.description
            : SportLevels.descFor(entry, sport.level);
        final rp = sport.rp > 0 ? sport.rp : _defaultRpForLevel(sport.level);

        final existing = await supabase
            .from('user_sports')
            .select('id')
            .eq('user_id', userId)
            .eq('sport', sport.name)
            .maybeSingle()
            .timeout(const Duration(seconds: 15));

        final payload = <String, dynamic>{
          'user_id': userId,
          'sport': sport.name,
          'level': sport.level,
          'description': description,
          'sport_bio': sport.sportBio,
          'official_rp': rp,
          'global_score': rp,
        };

        if (existing != null) {
          debugPrint('[sports save] UPDATE ${sport.name}');
          await supabase
              .from('user_sports')
              .update({
                'level': payload['level'],
                'description': payload['description'],
                'sport_bio': payload['sport_bio'],
                'official_rp': payload['official_rp'],
                'global_score': payload['global_score'],
              })
              .eq('id', existing['id'])
              .timeout(const Duration(seconds: 15));
          debugPrint('[sports save] DB upsert OK: ${sport.name}');
        } else {
          debugPrint('[sports save] INSERT ${sport.name}');
          await supabase.from('user_sports').insert({
            ...payload,
            'rating_category': 'open',
            'matches_won': 0,
            'matches_lost': 0,
            'rp_history':
                sport.rpHistory.isEmpty ? <dynamic>[] : sport.rpHistory,
          }).timeout(const Duration(seconds: 15));
          debugPrint('[sports save] DB upsert OK: ${sport.name}');
        }
      }

      final verify = await supabase
          .from('user_sports')
          .select('sport, level')
          .eq('user_id', userId)
          .timeout(const Duration(seconds: 15));
      debugPrint('[sports save] VERIFY: $verify');
      debugPrint('[sports save] ALL SUCCESS count=${(verify as List).length}');

      if (!mounted) return;
      await showSettingsSavedFeedback(context);
    } catch (e, st) {
      debugPrint('[sports save] ERROR: $e');
      debugPrint('[sports save] STACK: $st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Klaida: $e'),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  int _defaultRpForLevel(int level) {
    switch (level) {
      case 1:
        return 800;
      case 2:
        return 1000;
      case 3:
        return 1200;
      case 4:
        return 1500;
      case 5:
        return 2000;
      default:
        return 1000;
    }
  }

  // --- UI LOGIKA ---

  void _addSportByName(String name) {
    if (_tempSports.containsKey(name)) return;
    final entry = _catalogEntryFor(name);
    setState(() {
      _tempSports[name] = SportDetails(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        name: name,
        level: 1,
        description: SportLevels.descFor(entry, 1),
        sportBio: "",
        rp: _defaultRpForLevel(1),
      );
      _sportToAdd = null;
    });
  }

  void _addSport() {
    if (_sportToAdd != null) _addSportByName(_sportToAdd!);
  }

  void _removeSport(String sport) {
    setState(() {
      _tempSports.remove(sport);
    });
  }

  void _syncLevelDescriptionsFromCatalog() {
    for (final name in _tempSports.keys.toList()) {
      final old = _tempSports[name]!;
      final entry = _catalogEntryFor(name);
      final desc = SportLevels.descFor(entry, old.level);
      if (desc.isEmpty) continue;
      _tempSports[name] = SportDetails(
        id: old.id,
        name: old.name,
        level: old.level,
        description: desc,
        sportBio: old.sportBio,
        rp: old.rp,
        rpHistory: old.rpHistory,
      );
    }
  }

  SportCatalogEntry? _catalogEntryFor(String sportName) {
    try {
      final map = _catalog.firstWhere((c) => c['name'] == sportName);
      return SportLevels.entryFromMap(map);
    } catch (_) {
      return null;
    }
  }

  void _updateSportLevel(String sport, double newLevel) {
    if (!_tempSports.containsKey(sport)) return;
    final old = _tempSports[sport]!;
    final entry = _catalogEntryFor(sport);
    final lv = newLevel.round();
    final desc = SportLevels.descFor(entry, lv);
    // Jei RP dar "default" pagal seną lygį — perskaičiuok; kitaip palik official.
    final wasDefaultRp = old.rp == _defaultRpForLevel(old.level) ||
        old.rp == 1000 ||
        old.rp == 800;
    final newRp = wasDefaultRp ? _defaultRpForLevel(lv) : old.rp;

    setState(() {
      _tempSports[sport] = SportDetails(
        id: old.id,
        name: old.name,
        level: lv,
        description: desc.isNotEmpty ? desc : old.description,
        sportBio: old.sportBio,
        rp: newRp,
        rpHistory: old.rpHistory,
      );
    });
  }

  void _updateSportBio(String sport, String newBio) {
    if (!_tempSports.containsKey(sport)) return;
    final old = _tempSports[sport]!;

    setState(() {
      _tempSports[sport] = SportDetails(
        id: old.id,
        name: old.name,
        level: old.level,
        description: old.description,
        sportBio: newBio,
        rp: old.rp,
        rpHistory: old.rpHistory,
      );
    });
  }

  IconData _getIconForSport(String? iconName, [String? sportName]) =>
      SportIcons.forSport(sportName ?? '', iconName: iconName);

  // --- IŠMANUSIS SELEKTORIUS ---
  void _showSportSelector() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        final options = _catalog
            .where((c) => !_tempSports.containsKey(c['name']))
            .toList()
          ..sort((a, b) {
            final fa = a['family']?.toString() ?? 'Kita';
            final fb = b['family']?.toString() ?? 'Kita';
            final fc = fa.compareTo(fb);
            if (fc != 0) return fc;
            return (a['name'] as String).compareTo(b['name'] as String);
          });

        return Container(
          height: MediaQuery.of(context).size.height * 0.6,
          decoration: const BoxDecoration(
            color: QortColors.background,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: QortColors.border, width: 1)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: QortColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 20),

              Text(
                "PASIRINKITE SPORTĄ",
                style: GoogleFonts.bebasNeue(
                  color: QortColors.textPrimary,
                  fontSize: 24,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 20),

              Expanded(
                child: _isLoadingCatalog
                    ? const Center(child: CircularProgressIndicator())
                    : options.isEmpty
                    ? const Center(
                        child: Text(
                          "Visos sporto šakos jau pridėtos!",
                          style: TextStyle(color: Colors.grey),
                        ),
                      )
                    : ListView.builder(
                        itemCount: options.length,
                        itemBuilder: (context, index) {
                          final sportItem = options[index];
                          return InkWell(
                            onTap: () {
                              final name = sportItem['name'] as String;
                              _addSportByName(name);
                              Navigator.pop(context);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 16,
                              ),
                              decoration: const BoxDecoration(
                                border: Border(
                                  bottom: BorderSide(color: QortColors.border),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _getIconForSport(
                                      sportItem['icon_name']?.toString(),
                                      sportItem['name']?.toString(),
                                    ),
                                    size: 18,
                                    color: Colors.blue,
                                  ),
                                  const SizedBox(width: 15),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          sportItem['name'],
                                          style: const TextStyle(
                                            color: QortColors.textPrimary,
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        if (sportItem['family'] != null)
                                          Text(
                                            sportItem['family'].toString(),
                                            style: const TextStyle(
                                              color: QortColors.textSecondary,
                                              fontSize: 11,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const Spacer(),
                                  const Icon(
                                    LucideIcons.chevronRight,
                                    color: QortColors.navInactive,
                                    size: 16,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final p = context.qortPalette;

    if (_isLoadingCatalog) {
      return const Center(child: CircularProgressIndicator());
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                onPressed: _isLoading ? null : _saveToSupabase,
                icon: _isLoading
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.primary,
                        ),
                      )
                    : Icon(LucideIcons.save, color: p.primary),
                tooltip: 'Išsaugoti',
              ),
            ),
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: QortColors.surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "PRIDĖTI NAUJĄ SPORTĄ",
                    style: GoogleFonts.oswald(
                      color: QortColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: _showSportSelector,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: QortColors.background,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: QortColors.border),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  _sportToAdd ?? "Pasirinkti...",
                                  style: TextStyle(
                                    color: _sportToAdd == null
                                        ? Colors.grey
                                        : QortColors.textPrimary,
                                    fontSize: 16,
                                  ),
                                ),
                                Icon(
                                  LucideIcons.chevronDown,
                                  color: Colors.grey[600],
                                  size: 18,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),

                      InkWell(
                        onTap: _addSport,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: _sportToAdd != null
                                ? Colors.blue.withValues(alpha: 0.2)
                                : Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: _sportToAdd != null
                                  ? Colors.blue
                                  : Colors.transparent,
                            ),
                          ),
                          child: Icon(
                            LucideIcons.plus,
                            color: _sportToAdd != null
                                ? Colors.blue
                                : Colors.grey,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 25),
            Text(
              "MANO SPORTO SĄRAŠAS",
              style: GoogleFonts.oswald(
                color: QortColors.textPrimary,
                fontSize: 18,
              ),
            ),
            const SizedBox(height: 10),

            if (_tempSports.isEmpty)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Text(
                    "Sąrašas tuščias",
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
              )
            else
              ..._tempSports.entries.map((entry) {
                final sport = entry.value;
                final catalogEntry = _catalogEntryFor(sport.name);
                final levelMin = SportLevels.minValue(catalogEntry);
                final levelMax = SportLevels.maxValue(catalogEntry);
                double sliderValue = sport.level.toDouble().clamp(
                  levelMin,
                  levelMax,
                );
                final levelName = SportLevels.nameFor(catalogEntry, sport.level);
                final levelDesc = SportLevels.descFor(catalogEntry, sport.level);

                return Container(
                  margin: const EdgeInsets.only(bottom: 15),
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: QortColors.surface,
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: QortColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            sport.name,
                            style: GoogleFonts.bebasNeue(
                              fontSize: 22,
                              color: QortColors.textPrimary,
                            ),
                          ),
                          IconButton(
                            onPressed: () => _removeSport(sport.name),
                            icon: const Icon(
                              LucideIcons.trash2,
                              color: Colors.red,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                      const Divider(color: QortColors.border),

                      // RODO TIKRĄJĮ LYGIO PAVADINIMĄ
                      Text(
                        levelName,
                        style: GoogleFonts.bebasNeue(
                          color: p.primary,
                          fontSize: 20,
                          letterSpacing: 1,
                        ),
                      ),
                      if (levelDesc.isNotEmpty)
                        Text(
                          levelDesc,
                          style: const TextStyle(
                            color: Colors.grey,
                            fontSize: 11,
                          ),
                        ),

                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            SportLevels.nameFor(catalogEntry, levelMin.round()),
                            style: const TextStyle(
                              color: QortColors.textSecondary,
                              fontSize: 10,
                            ),
                          ),
                          Text(
                            SportLevels.nameFor(catalogEntry, levelMax.round()),
                            style: const TextStyle(
                              color: QortColors.textSecondary,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: sliderValue,
                        min: levelMin,
                        max: levelMax,
                        divisions: (levelMax - levelMin).round().clamp(1, 20),
                        label: levelName,
                        activeColor: p.primary,
                        inactiveColor: p.border,
                        onChanged: (val) => _updateSportLevel(sport.name, val),
                      ),

                      TextField(
                        key: ValueKey('bio_${sport.name}_${sport.sportBio}'),
                        controller: TextEditingController(text: sport.sportBio),
                        onSubmitted: (val) => _updateSportBio(sport.name, val),
                        style: const TextStyle(
                          color: QortColors.textPrimary,
                          fontSize: 12,
                        ),
                        decoration: InputDecoration(
                          hintText:
                              "Asmeninė pastaba (neprivaloma, pvz. žaidžiu savaitgaliais)",
                          hintStyle: const TextStyle(color: Colors.grey),
                          filled: true,
                          fillColor: Colors.black54,
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),

            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _isLoading ? null : _saveToSupabase,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFEF9F27),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text(
                  'IŠSAUGOTI SPORTUS',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
            const SizedBox(height: 30),
          ],
        ),
    );
  }
}
