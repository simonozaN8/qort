import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/sports_catalog_service.dart';
import '../../core/theme/qort_colors.dart';

class PartnerCodesScreen extends StatefulWidget {
  const PartnerCodesScreen({super.key});

  @override
  State<PartnerCodesScreen> createState() => _PartnerCodesScreenState();
}

class _PartnerCodesScreenState extends State<PartnerCodesScreen>
    with SingleTickerProviderStateMixin {
  static const Color _accent = Color(0xFFEAB308);

  late TabController _tabController;
  List<Map<String, dynamic>> _activeCodes = [];
  List<Map<String, dynamic>> _usedCodes = [];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _loadCodes();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadCodes() async {
    setState(() => _loading = true);
    try {
      final data = await Supabase.instance.client
          .from('partner_codes')
          .select()
          .order('created_at', ascending: false);

      final all = (data as List)
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();

      if (!mounted) return;
      setState(() {
        _activeCodes = all.where((c) => c['is_active'] == true).toList();
        _usedCodes = all.where((c) => c['is_active'] != true).toList();
        _loading = false;
      });
    } catch (e) {
      debugPrint('Load partner codes failed: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        foregroundColor: QortColors.textPrimary,
        title: const Text('Partnerių kodai'),
        bottom: TabBar(
          controller: _tabController,
          labelColor: _accent,
          unselectedLabelColor: Colors.white54,
          indicatorColor: _accent,
          tabs: [
            Tab(text: 'AKTYVŪS (${_activeCodes.length})'),
            Tab(text: 'PANAUDOTI (${_usedCodes.length})'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _accent))
          : TabBarView(
              controller: _tabController,
              children: [
                _buildCodesList(_activeCodes, isActive: true),
                _buildCodesList(_usedCodes, isActive: false),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _accent,
        onPressed: _showCreateDialog,
        icon: const Icon(LucideIcons.plus, color: Colors.black),
        label: const Text(
          'Naujas kodas',
          style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _buildCodesList(
    List<Map<String, dynamic>> codes, {
    required bool isActive,
  }) {
    if (codes.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              isActive ? LucideIcons.key : LucideIcons.keyRound,
              color: Colors.white24,
              size: 48,
            ),
            const SizedBox(height: 12),
            Text(
              isActive ? 'Nėra aktyvių kodų' : 'Nėra panaudotų kodų',
              style: const TextStyle(color: Colors.white54),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: _accent,
      onRefresh: _loadCodes,
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: codes.length,
        itemBuilder: (context, i) => _buildCodeCard(codes[i], isActive: isActive),
      ),
    );
  }

  Widget _buildCodeCard(Map<String, dynamic> code, {required bool isActive}) {
    final createdAt = code['created_at'] != null
        ? DateTime.parse(code['created_at'].toString()).toLocal()
        : null;
    final sport = code['sport']?.toString();

    return Card(
      color: Colors.white.withValues(alpha: 0.05),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    code['code']?.toString() ?? '',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      color: _accent,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    LucideIcons.copy,
                    size: 16,
                    color: Colors.white70,
                  ),
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(text: code['code']?.toString() ?? ''),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Kodas nukopijuotas')),
                    );
                  },
                ),
                if (isActive)
                  IconButton(
                    icon: const Icon(
                      LucideIcons.trash2,
                      size: 16,
                      color: Colors.red,
                    ),
                    onPressed: () => _deactivateCode(code['id'].toString()),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            _kv('Partneris', code['partner_name']?.toString() ?? '—'),
            if (code['partner_email'] != null &&
                code['partner_email'].toString().isNotEmpty)
              _kv('Email', code['partner_email'].toString()),
            _kv('Sporto šaka', sport == null || sport.isEmpty ? 'Visi' : sport),
            _kv(
              'Sukurta',
              createdAt != null
                  ? '${createdAt.year}-${createdAt.month.toString().padLeft(2, '0')}-${createdAt.day.toString().padLeft(2, '0')}'
                  : '—',
            ),
            if (!isActive)
              _kv('Panaudotas kartų', (code['used_count'] ?? 0).toString()),
          ],
        ),
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreateDialog() async {
    final partnerNameCtrl = TextEditingController();
    final partnerEmailCtrl = TextEditingController();
    final codeCtrl = TextEditingController(text: _generateCode());
    String? selectedSport;
    String dropdownValue = 'VISI';

    List<String> sportOptions = ['VISI'];
    try {
      final catalog = await SportsCatalogService.fetchActive();
      sportOptions = ['VISI', ...catalog.map((s) => s.name)];
    } catch (e) {
      debugPrint('Sports catalog load failed: $e');
    }

    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: const Text(
            'Naujas partnerio kodas',
            style: TextStyle(color: Colors.white),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: codeCtrl,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Kodas',
                    labelStyle: TextStyle(color: _accent),
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: partnerNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Partnerio vardas/įmonė *',
                    labelStyle: TextStyle(color: _accent),
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(color: Colors.white),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: partnerEmailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email (nebūtinas)',
                    labelStyle: TextStyle(color: _accent),
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(color: Colors.white),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: dropdownValue,
                  dropdownColor: const Color(0xFF1A1A1A),
                  decoration: const InputDecoration(
                    labelText: 'Sporto šaka',
                    labelStyle: TextStyle(color: _accent),
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(color: Colors.white),
                  items: sportOptions
                      .map(
                        (s) => DropdownMenuItem(value: s, child: Text(s)),
                      )
                      .toList(),
                  onChanged: (v) => setDialogState(() {
                    dropdownValue = v ?? 'VISI';
                    selectedSport = v == 'VISI' ? null : v;
                  }),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text(
                'Atšaukti',
                style: TextStyle(color: Colors.white70),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _accent,
                foregroundColor: Colors.black,
              ),
              onPressed: () async {
                if (codeCtrl.text.trim().isEmpty ||
                    partnerNameCtrl.text.trim().isEmpty) {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    const SnackBar(
                      content: Text('Kodas ir partnerio vardas privalomi'),
                    ),
                  );
                  return;
                }

                try {
                  await Supabase.instance.client.from('partner_codes').insert({
                    'code': codeCtrl.text.trim().toUpperCase(),
                    'partner_name': partnerNameCtrl.text.trim(),
                    'partner_email': partnerEmailCtrl.text.trim().isEmpty
                        ? null
                        : partnerEmailCtrl.text.trim(),
                    'sport': selectedSport,
                    'is_active': true,
                    'used_count': 0,
                    'created_by':
                        Supabase.instance.client.auth.currentUser?.id,
                  });

                  if (ctx.mounted) Navigator.pop(ctx);

                  await _loadCodes();

                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Kodas sukurtas')),
                    );
                  }
                } catch (e) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(content: Text('Klaida: $e')),
                    );
                  }
                }
              },
              child: const Text('Sukurti'),
            ),
          ],
        ),
      ),
    );

    partnerNameCtrl.dispose();
    partnerEmailCtrl.dispose();
    codeCtrl.dispose();
  }

  String _generateCode() {
    final year = DateTime.now().year;
    final random = (DateTime.now().millisecondsSinceEpoch % 99999)
        .toString()
        .padLeft(5, '0');
    return 'PARTNER-$year-$random';
  }

  Future<void> _deactivateCode(String codeId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text(
          'Deaktyvuoti kodą?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Po deaktyvavimo kodas nebebus naudojamas.',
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
              'Deaktyvuoti',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await Supabase.instance.client
          .from('partner_codes')
          .update({'is_active': false})
          .eq('id', codeId);

      await _loadCodes();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Kodas deaktyvuotas')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Klaida: $e')),
        );
      }
    }
  }
}
