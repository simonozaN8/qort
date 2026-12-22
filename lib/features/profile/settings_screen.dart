import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:sporto_projektas/core/push/push_client.dart';

import 'edit_profile_content.dart';
import 'privacy_settings_content.dart';
import 'sports_settings_content.dart';
import 'user_model.dart';

class SettingsScreen extends StatefulWidget {
  final UserProfile user;
  const SettingsScreen({super.key, required this.user});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _logout() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'Atsijungti?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Ar tikrai norite atsijungti?',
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
              'Atsijungti',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await PushClient.disable();
      await Supabase.instance.client.auth.signOut();
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil('/', (route) => false);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Klaida atsijungiant'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text(
          'NUSTATYMAI',
          style: TextStyle(
            fontFamily: 'Anton',
            letterSpacing: 2,
            fontSize: 16,
            color: Colors.white,
          ),
        ),
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          indicatorColor: const Color(0xFFEF9F27),
          labelColor: const Color(0xFFEF9F27),
          unselectedLabelColor: Colors.white54,
          tabs: const [
            Tab(icon: Icon(LucideIcons.user, size: 16), text: 'Profilis'),
            Tab(icon: Icon(LucideIcons.trophy, size: 16), text: 'Sportai'),
            Tab(icon: Icon(LucideIcons.bell, size: 16), text: 'Pranešimai'),
            Tab(icon: Icon(LucideIcons.shield, size: 16), text: 'Privatumas'),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                EditProfileContent(user: widget.user),
                SportsSettingsContent(user: widget.user),
                _buildNotificationsPlaceholder(),
                PrivacySettingsContent(user: widget.user),
              ],
            ),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Colors.white12)),
            ),
            child: OutlinedButton.icon(
              onPressed: _logout,
              icon: const Icon(LucideIcons.logOut, color: Colors.red, size: 18),
              label: const Text(
                'Atsijungti',
                style: TextStyle(
                  color: Colors.red,
                  fontWeight: FontWeight.bold,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: Colors.red.withValues(alpha: 0.5)),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationsPlaceholder() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.bellOff, color: Colors.white38, size: 64),
            SizedBox(height: 16),
            Text(
              'PRANEŠIMAI',
              style: TextStyle(
                color: Colors.white70,
                fontFamily: 'Anton',
                fontSize: 18,
                letterSpacing: 2,
              ),
            ),
            SizedBox(height: 8),
            Text(
              'Netrukus galėsite valdyti pranešimų nustatymus:',
              style: TextStyle(color: Colors.white54, fontSize: 12),
              textAlign: TextAlign.center,
            ),
            SizedBox(height: 12),
            Text(
              '• Nauji mačai\n• Turnyrų atnaujinimai\n• Blitz lobby\n• Apdovanojimai',
              style: TextStyle(color: Colors.white38, fontSize: 11, height: 1.6),
              textAlign: TextAlign.left,
            ),
          ],
        ),
      ),
    );
  }
}
