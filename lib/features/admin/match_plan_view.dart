import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../tournament/match_plan.dart';
import '../tournament/rotation/rotation.dart';
import '../tournament/tournament_engine.dart';

String matchesLabel(int n) => switch ((n % 10, n % 100)) {
      (_, >= 11 && <= 19) || (0, _) => '$n mačų',
      (1, _) => '$n mačas',
      _ => '$n mačai',
    };

/// Ką sudaryti: „1 mačą“, „2 mačus“, „10 mačų“.
String matchesToDraw(int n) => matchesLabel(n)
    .replaceFirst('mačas', 'mačą')
    .replaceFirst('mačai', 'mačus');

String playersLabel(int n) => switch ((n % 10, n % 100)) {
      (_, >= 11 && <= 19) || (0, _) => '$n dalyvių',
      (1, _) => '$n dalyvis',
      _ => '$n dalyviai',
    };

/// Įspėjimas ar paaiškinimas virš sąrašo.
class PlanNotice extends StatelessWidget {
  const PlanNotice(this.text, {super.key, this.danger = false});

  final String text;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final color = danger ? Colors.red : const Color(0xFFD97706);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(LucideIcons.alertTriangle, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: p.textPrimary, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

/// Ką įrašys planas: grupės, poros ir perspėjimai.
class MatchPlanView extends StatelessWidget {
  const MatchPlanView({
    super.key,
    required this.plan,
    required this.nameOf,
    this.notices = const [],
  });

  final MatchPlan plan;
  final String Function(dynamic userId) nameOf;
  final List<Widget> notices;

  @override
  Widget build(BuildContext context) {
    final lost = plan.lostResults;
    final old = plan.replacedCount;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (lost > 0)
          PlanNotice(
            'Bus ištrinti visi dabartiniai mačai ($old), iš jų $lost jau su '
            'rezultatais. Atkurti nebus galima.',
            danger: true,
          )
        else if (old > 0)
          PlanNotice('Dabartiniai mačai ($old) bus pakeisti naujais.'),
        ...notices,
        if (plan.tooSmall.isNotEmpty)
          PlanNotice(
            'Per mažai dalyvių, mačų nebus: ${plan.tooSmall.join(', ')}.',
          ),
        if (plan.waiting.isNotEmpty)
          PlanNotice(
            'Dalyviai bus perduoti, o poros sudarytos vėliau, kai savo '
            'dalyvius perduos ir: ${plan.waiting.join(', ')}.',
          ),
        for (final draw in plan.draws) _DrawCard(draw, nameOf),
      ],
    );
  }
}

class _DrawCard extends StatelessWidget {
  const _DrawCard(this.draw, this.nameOf);

  final StageDraw draw;
  final String Function(dynamic userId) nameOf;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final secondary = TextStyle(color: p.textSecondary, height: 1.5);
    final primary = TextStyle(color: p.textPrimary, height: 1.5);
    Widget title(String text) => Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(
            text,
            style: primary.copyWith(fontWeight: FontWeight.w600),
          ),
        );
    List<Widget> pairs([String? group]) => [
          for (final (a, b) in draw.pairs(group))
            Text(
              b == null
                  ? '${nameOf(a)} – be varžovo, eina toliau'
                  : '${nameOf(a)} – ${nameOf(b)}',
              style: b == null ? secondary : primary,
            ),
        ];

    final swiss = TournamentEngine.isSwissFormat('${draw.stage['format']}');
    final division = '${draw.stage['division'] ?? 'Visi'}';
    final groups = draw.groups;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: QortTheme.card(p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [if (division != 'Visi') division, draw.name].join(', '),
            style: primary.copyWith(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          Text(
            [
              playersLabel(draw.playerCount),
              if (draw.ladder.isEmpty) matchesLabel(draw.matchCount),
            ].join(', '),
            style: secondary,
          ),
          if (draw.ladder.isNotEmpty) ...[
            title('Vietos piramidėje'),
            for (final l in draw.ladder)
              Text('${l.position}. ${nameOf(l.userId)}', style: primary),
          ] else if (draw.rotating.isNotEmpty) ...[
            title('Pirmas ratas: ${_groups(draw.rotating.length)}'),
            Text(draw.rotating.map(nameOf).join(', '), style: primary),
            const SizedBox(height: 8),
            Text(
              'Patvirtinus sistema sudarys grupes ir žaidėjams iškart praneš. '
              'Kiti ratai prasidės patys.',
              style: secondary,
            ),
          ] else if (groups.isEmpty) ...[
            title('Pirmo rato poros'),
            ...pairs(),
          ] else
            for (final MapEntry(key: name, value: players) in groups.entries) ...[
              title(swiss
                  ? (groups.length > 1 ? '$name, pirmas ratas' : 'Pirmas ratas')
                  : '$name, ${playersLabel(players.length)}'),
              if (swiss)
                ...pairs(name)
              else
                Text(players.map(nameOf).join(', '), style: primary),
            ],
          if (swiss)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Kiti ratai sudaromi pagal rezultatus.',
                style: secondary,
              ),
            ),
        ],
      ),
    );
  }
}

/// „2 grupės po 4“, „3 grupės po 4–5“.
String _groups(int players) {
  final sizes = rotationGroupSizes(players);
  final n = sizes.length;
  final word = switch ((n % 10, n % 100)) {
    (_, >= 11 && <= 19) || (0, _) => 'grupių',
    (1, _) => 'grupė',
    _ => 'grupės',
  };
  return '$n $word po ${sizes.last}'
      '${sizes.first == sizes.last ? '' : '–${sizes.first}'}';
}

/// Apatinė juosta: „Maišyti iš naujo“ ir patvirtinimas.
class PlanActions extends StatelessWidget {
  const PlanActions({
    super.key,
    required this.label,
    required this.onConfirm,
    this.onRedraw,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onConfirm;
  final VoidCallback? onRedraw;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (onRedraw != null)
              TextButton.icon(
                onPressed: onRedraw,
                icon: const Icon(LucideIcons.shuffle, size: 18),
                label: const Text('Maišyti iš naujo'),
              ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: danger ? Colors.red : null,
                foregroundColor: danger ? Colors.white : null,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: onConfirm,
              child: Text(label, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );
  }
}

/// Turnyro mačų peržiūra prieš juos sudarant. Grąžina įrašytą planą.
class MatchPlanScreen extends StatefulWidget {
  const MatchPlanScreen({
    super.key,
    required this.load,
    required this.commit,
    required this.participants,
  });

  final Future<MatchPlan> Function() load;
  final Future<void> Function(MatchPlan plan) commit;
  final List<Map<String, dynamic>> participants;

  @override
  State<MatchPlanScreen> createState() => _MatchPlanScreenState();
}

class _MatchPlanScreenState extends State<MatchPlanScreen> {
  MatchPlan? _plan;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final plan = await widget.load();
      if (mounted) setState(() => _plan = plan);
    } catch (e) {
      if (mounted) setState(() => _error = 'Nepavyko paruošti: ${planError(e)}');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _commit(MatchPlan plan) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.commit(plan);
      if (mounted) Navigator.pop(context, plan);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Mačai nesudaryti: ${planError(e)}');
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final plan = _plan;
    final names = {
      for (final x in widget.participants)
        x['user_id']: x['team_name']?.toString(),
    };
    final arrived = widget.participants.any((x) => x['is_checked_in'] == true);
    final absent = [
      if (arrived)
        for (final x in widget.participants)
          if (x['is_checked_in'] != true) x['team_name'] ?? 'Žaidėjas',
    ];
    return Scaffold(
      backgroundColor: p.background,
      appBar: AppBar(title: const Text('Mačų peržiūra')),
      body: plan == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Text(_error!, textAlign: TextAlign.center),
            )
          : MatchPlanView(
              plan: plan,
              nameOf: (id) => names[id] ?? 'Žaidėjas',
              notices: [
                if (_error != null) PlanNotice(_error!, danger: true),
                if (plan.draws.any((d) => d.rotating.isNotEmpty) &&
                    widget.participants.any((x) => x['team_id'] != null))
                  const PlanNotice(
                    'Dalis dalyvių registravosi komanda. Žais tik ją '
                    'užregistravęs žmogus, kiti turi registruotis patys.',
                  ),
                if (absent.isNotEmpty)
                  PlanNotice(
                    'Neatvyko, bet į mačus įtraukti (${absent.length}): '
                    '${absent.join(', ')}.',
                  ),
              ],
            ),
      bottomNavigationBar: plan == null
          ? null
          : PlanActions(
              label: plan.draws.isEmpty
                  ? 'Mačų sudaryti nėra iš ko'
                  : plan.matchCount == 0
                      ? 'Patvirtinti'
                      : 'Sudaryti ${matchesToDraw(plan.matchCount)}',
              danger: plan.lostResults > 0,
              onRedraw: _busy || plan.draws.every((d) => d.rows.isEmpty)
                  ? null
                  : _load,
              onConfirm:
                  _busy || plan.draws.isEmpty ? null : () => _commit(plan),
            ),
    );
  }
}

String planError(Object e) => e.toString().replaceFirst('Exception: ', '');
