import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/qort_palette_extension.dart';
import '../theme/qort_theme.dart';
import 'push_client.dart';

/// Kvietimas įsijungti pranešimus į telefoną. Kai jie įjungti ar
/// nepalaikomi, nerodo nieko.
class PushEnableCard extends StatefulWidget {
  /// Ar galima paslėpti „Ne dabar“ (pagrindiniame puslapyje).
  final bool dismissible;

  /// Testams.
  final Future<PushState> Function() loadState;
  final Future<PushState> Function() enable;

  const PushEnableCard({
    super.key,
    this.dismissible = false,
    this.loadState = PushClient.state,
    this.enable = PushClient.enable,
  });

  @override
  State<PushEnableCard> createState() => _PushEnableCardState();
}

class _PushEnableCardState extends State<PushEnableCard> {
  static const _dismissedKey = 'push_card_dismissed';
  PushState? _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.dismissible) {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_dismissedKey) ?? false) return;
    }
    final state = await widget.loadState();
    if (mounted) setState(() => _state = state);
  }

  Future<void> _enable() async {
    // Pirmas veiksmas po paspaudimo turi būti leidimo užklausa.
    final result = widget.enable();
    setState(() => _busy = true);
    String message;
    try {
      _state = await result;
      message = switch (_state) {
        PushState.on => 'Pranešimai įjungti šiame įrenginyje.',
        PushState.denied => 'Pranešimai uždrausti naršyklės nustatymuose.',
        _ => 'Pranešimai neįjungti.',
      };
    } catch (e) {
      debugPrint('push enable: $e');
      message = 'Pranešimų įjungti nepavyko. Pabandykite vėliau.';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _dismiss() async {
    setState(() => _state = null);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_dismissedKey, true);
  }

  @override
  Widget build(BuildContext context) {
    final text = switch (_state) {
      PushState.off =>
        'Gausite žinutę, kai varžovas įves rezultatą ir reikės jį patvirtinti.',
      PushState.install =>
        'iPhone pranešimus rodo tik iš pradžios ekrano. Naršyklėje spauskite '
            '„Bendrinti“ → „Įtraukti į pradžios ekraną“, atidarykite QORT iš '
            'ten ir įjunkite pranešimus.',
      PushState.denied =>
        'Pranešimai uždrausti. Leiskite juos šiai svetainei naršyklės '
            'nustatymuose.',
      _ => null,
    };
    if (text == null) return const SizedBox.shrink();
    final p = context.qortPalette;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: QortTheme.card(p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.bellRing, size: 18, color: p.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Pranešimai į telefoną',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            text,
            style: TextStyle(color: p.textSecondary, fontSize: 13, height: 1.4),
          ),
          if (_state == PushState.off || widget.dismissible)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                children: [
                  if (_state == PushState.off)
                    ElevatedButton(
                      onPressed: _busy ? null : _enable,
                      child: Text(_busy ? 'Jungiama…' : 'Įjungti'),
                    ),
                  if (widget.dismissible)
                    TextButton(
                      onPressed: _busy ? null : _dismiss,
                      child: const Text('Ne dabar'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
