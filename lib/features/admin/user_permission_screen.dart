import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_colors.dart';

/// Vartotojų paieška su jungikliu: kam teisė suteikta, o kam ne.
class UserPermissionScreen extends StatefulWidget {
  const UserPermissionScreen({
    super.key,
    required this.title,
    required this.allowedKey,
    required this.load,
    required this.setAllowed,
    required this.emptyText,
    required this.revokeTitle,
    required this.revokeText,
    required this.revokeAction,
    this.intro,
  });

  final String title;
  final String? intro;

  /// [load] eilutės laukas, ar teisė suteikta.
  final String allowedKey;

  /// Tuščia paieška — tik turintys teisę.
  final Future<List<Map<String, dynamic>>> Function(String query) load;
  final Future<void> Function(String userId, bool allowed) setAllowed;
  final String emptyText;
  final String revokeTitle;
  final String Function(String name) revokeText;
  final String revokeAction;

  @override
  State<UserPermissionScreen> createState() => _UserPermissionScreenState();
}

class _UserPermissionScreenState extends State<UserPermissionScreen> {
  static const Color _accent = Color(0xFFEAB308);

  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _users = [];
  bool _loading = true;
  String? _error;
  int _requestId = 0;

  String get _query => _searchCtrl.text.trim();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final users = await widget.load(_query);
      if (!mounted || request != _requestId) return;
      setState(() {
        _users = users;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _requestId) return;
      setState(() {
        _error = 'Nepavyko įkelti: $e';
        _loading = false;
      });
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  String _nameOf(Map<String, dynamic> user) {
    final name = user['display_name']?.toString().trim() ?? '';
    if (name.isNotEmpty) return name;
    final nickname = user['nickname']?.toString().trim() ?? '';
    return nickname.isNotEmpty ? nickname : 'Be vardo';
  }

  Future<void> _toggle(Map<String, dynamic> user, bool allowed) async {
    if (!allowed) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: QortColors.surface,
          title: Text(
            widget.revokeTitle,
            style: const TextStyle(color: QortColors.textPrimary),
          ),
          content: Text(
            widget.revokeText(_nameOf(user)),
            style: const TextStyle(color: QortColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Atšaukti'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              child: Text(widget.revokeAction),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    try {
      await widget.setAllowed(user['user_id'].toString(), allowed);
      if (mounted) await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Klaida: $e'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        foregroundColor: QortColors.textPrimary,
        title: Text(widget.title),
      ),
      body: Column(
        children: [
          if (widget.intro != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text(
                widget.intro!,
                style: const TextStyle(color: QortColors.textSecondary),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _searchCtrl,
              onChanged: _onSearchChanged,
              style: const TextStyle(color: QortColors.textPrimary),
              decoration: const InputDecoration(
                hintText: 'Ieškoti vartotojo pagal vardą',
                hintStyle: TextStyle(color: QortColors.textSecondary),
                prefixIcon: Icon(LucideIcons.search, size: 18),
                filled: true,
                fillColor: QortColors.surface,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(child: _buildList()),
        ],
      ),
    );
  }

  Widget _buildList() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _accent));
    }
    if (_error != null || _users.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error ??
                (_query.isEmpty ? widget.emptyText : 'Nieko nerasta.'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: QortColors.textSecondary),
          ),
        ),
      );
    }
    return ListView.separated(
      itemCount: _users.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: QortColors.border),
      itemBuilder: (_, i) {
        final user = _users[i];
        final nickname = user['nickname']?.toString().trim() ?? '';
        return SwitchListTile(
          value: user[widget.allowedKey] == true,
          onChanged: (v) => _toggle(user, v),
          activeThumbColor: _accent,
          title: Text(
            _nameOf(user),
            style: const TextStyle(color: QortColors.textPrimary),
          ),
          subtitle: nickname.isEmpty
              ? null
              : Text(
                  nickname,
                  style: const TextStyle(color: QortColors.textSecondary),
                ),
        );
      },
    );
  }
}
