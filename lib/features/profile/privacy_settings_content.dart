import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'settings_save_feedback.dart';
import 'user_model.dart';

class PrivacySettingsContent extends StatefulWidget {
  final UserProfile user;
  const PrivacySettingsContent({super.key, required this.user});

  @override
  State<PrivacySettingsContent> createState() => _PrivacySettingsContentState();
}

class _PrivacySettingsContentState extends State<PrivacySettingsContent>
    with AutomaticKeepAliveClientMixin {
  Map<String, dynamic>? _settings;
  bool _loading = true;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final result = await Supabase.instance.client
          .from('user_privacy_settings')
          .select()
          .eq('user_id', widget.user.id)
          .maybeSingle();

      if (!mounted) return;
      setState(() {
        _settings = result ??
            {
              'profile_visibility': 'public',
              'show_stats': true,
              'show_rp_chart': true,
              'show_phone': false,
              'show_email': false,
              'show_sport_levels': true,
              'allow_others_add_me': true,
            };
        _loading = false;
      });
    } catch (e) {
      debugPrint('Privacy load error: $e');
      if (mounted) {
        setState(() {
          _settings = {
            'profile_visibility': 'public',
            'show_stats': true,
            'show_rp_chart': true,
            'show_phone': false,
            'show_email': false,
            'show_sport_levels': true,
            'allow_others_add_me': true,
          };
          _loading = false;
        });
      }
    }
  }

  Future<void> _update(String key, dynamic value) async {
    setState(() => _settings![key] = value);

    try {
      await Supabase.instance.client.from('user_privacy_settings').upsert({
        'user_id': widget.user.id,
        key: value,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
      if (!mounted) return;
      await showSettingsSavedFeedback(context);
    } catch (e) {
      debugPrint('Privacy update error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Nepavyko išsaugoti: $e'),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('PROFILIO MATOMUMAS'),
          _visibilityRadio('public', 'Viešas', 'Visi mato tavo profilį'),
          _visibilityRadio(
            'friends',
            'Tik draugams',
            'Mato tik draugai (ateityje)',
          ),
          _visibilityRadio(
            'private',
            'Privatus',
            'Niekas nemato tavo profilio',
          ),
          const SizedBox(height: 24),
          _sectionTitle('STATISTIKA'),
          _toggle(
            'show_stats',
            'Rodyti mano rezultatus',
            'Kiti mato tavo mačų istoriją',
          ),
          _toggle(
            'show_rp_chart',
            'Rodyti RP grafiką',
            'Kiti mato tavo reitingo progresą',
          ),
          _toggle(
            'show_sport_levels',
            'Rodyti sportų lygius',
            'Kiti mato tavo lygius kiekviename sporte',
          ),
          const SizedBox(height: 24),
          _sectionTitle('KONTAKTAI'),
          _toggle(
            'show_phone',
            'Rodyti telefono numerį',
            'Kiti gali matyti tavo telefoną',
          ),
          _toggle(
            'show_email',
            'Rodyti el. paštą',
            'Kiti gali matyti tavo el. paštą',
          ),
          const SizedBox(height: 24),
          _sectionTitle('SĄVEIKA'),
          _toggle(
            'allow_others_add_me',
            'Leisti pridėti į skelbimus',
            'Kiti gali kviesti tave į savo mačus / turnyrus',
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: Color(0xFFEF9F27),
          fontFamily: 'Anton',
          fontSize: 12,
          letterSpacing: 1.5,
        ),
      ),
    );
  }

  Widget _visibilityRadio(String value, String title, String subtitle) {
    final selected = _settings?['profile_visibility'] == value;
    return InkWell(
      onTap: () => _update('profile_visibility', value),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFEF9F27).withValues(alpha: 0.1)
              : Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? const Color(0xFFEF9F27) : Colors.white12,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected ? LucideIcons.checkCircle : LucideIcons.circle,
              color: selected ? const Color(0xFFEF9F27) : Colors.white38,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggle(String key, String title, String subtitle) {
    final value = _settings?[key] == true;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: (v) => _update(key, v),
            activeThumbColor: const Color(0xFFEF9F27),
          ),
        ],
      ),
    );
  }
}
