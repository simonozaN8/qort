import 'package:flutter/material.dart';

import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../tournament/match_plan.dart';
import '../tournament/tournament_engine.dart';
import 'match_plan_view.dart';

enum _Target { advance, drop, out }

/// Etapo dalyvių perdavimas: pirma kas kur eina, tada poros. Įrašoma tik
/// patvirtinus poras. Grąžina įrašytą planą.
class StageHandoverScreen extends StatefulWidget {
  const StageHandoverScreen({
    super.key,
    required this.stage,
    required this.stages,
    required this.load,
    required this.plan,
    required this.commit,
  });

  final Map stage;
  final List<Map> stages;

  /// Etapo rezultatai, mačai ir turnyro dalyviai.
  final Future<HandoverData> Function() load;
  final Future<MatchPlan> Function(List<dynamic> advance, List<dynamic> drop)
      plan;
  final Future<void> Function(MatchPlan plan) commit;

  /// Atidaro perdavimą su serverio duomenimis.
  static Future<MatchPlan?> open(
    BuildContext context, {
    required String tournamentId,
    required Map stage,
    required List<Map> stages,
  }) =>
      Navigator.push<MatchPlan>(
        context,
        MaterialPageRoute(
          builder: (_) => StageHandoverScreen(
            stage: stage,
            stages: stages,
            load: () => TournamentEngine.loadHandover(
              tournamentId,
              stage['id'].toString(),
            ),
            plan: (advance, drop) => TournamentEngine.planTransition(
              tournamentId,
              stage['id'].toString(),
              advance,
              drop,
            ),
            commit: TournamentEngine.commitPlan,
          ),
        ),
      );

  @override
  State<StageHandoverScreen> createState() => _StageHandoverScreenState();
}

class _StageHandoverScreenState extends State<StageHandoverScreen> {
  HandoverData? _data;
  Map<_Target, List<Map<String, dynamic>>> _lists = const {};
  MatchPlan? _plan;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Map? _stageOf(_Target t) {
    final id = switch (t) {
      _Target.advance => widget.stage['advance_to'],
      _Target.drop => widget.stage['drop_to'],
      _Target.out => null,
    };
    return widget.stages.where((s) => id != null && s['id'] == id).firstOrNull;
  }

  String _label(_Target t) => switch (_stageOf(t)) {
        final stage? => 'Į etapą „${stage['name'] ?? stage['id']}“',
        null => 'Toliau nežaidžia',
      };

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final data = await widget.load();
      if (!mounted) return;
      setState(() {
        _data = data;
        _plan = null;
        _lists = {for (final t in _Target.values) t: []};
        // Be tolesnio etapo dalyvis turnyrą baigia.
        for (final (target, people) in [
          (_Target.advance, data.qualified),
          (_Target.drop, data.eliminated),
        ]) {
          _lists[_stageOf(target) == null ? _Target.out : target]!
              .addAll(people);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Nepavyko įkelti: ${planError(e)}');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _draw() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final plan =
          await widget.plan(_lists[_Target.advance]!, _lists[_Target.drop]!);
      if (mounted) setState(() => _plan = plan);
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Perduoti negalima: ${planError(e)}');
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _commit(MatchPlan plan) async {
    setState(() => _busy = true);
    try {
      await widget.commit(plan);
      if (mounted) Navigator.pop(context, plan);
    } on MatchPlanOutdated catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Neperduota: $e');
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Nepavyko perduoti: ${planError(e)}';
        _busy = false;
      });
    }
  }

  void _move(Map<String, dynamic> person, _Target from, _Target to) =>
      setState(() {
        _lists[from]!.remove(person);
        _lists[to]!.add(person);
      });

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final data = _data;
    final plan = _plan;
    final passed =
        _lists.isEmpty ? 0 : _lists[_Target.advance]!.length + _lists[_Target.drop]!.length;
    return PopScope(
      canPop: plan == null,
      // Iš porų grįžtama prie sąrašų.
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy) setState(() => _plan = null);
      },
      child: Scaffold(
        backgroundColor: p.background,
        appBar: AppBar(
          title: Text(plan == null ? 'Kas eina toliau' : 'Kito etapo poros'),
        ),
        body: data == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Text(_error!, textAlign: TextAlign.center),
              )
            : plan != null
                ? MatchPlanView(
                    plan: plan,
                    nameOf: data.nameOf,
                    notices: [
                      if (_error != null) PlanNotice(_error!, danger: true),
                    ],
                  )
                : _people(context, data),
        bottomNavigationBar: data == null
            ? null
            : plan == null
                ? PlanActions(
                    label: 'Toliau: peržiūrėti poras',
                    onConfirm: _busy || passed == 0 ? null : _draw,
                  )
                : PlanActions(
                    label: plan.draws.isEmpty
                        ? 'Perduoti dalyvius'
                        : 'Perduoti ir sudaryti '
                            '${matchesToDraw(plan.matchCount)}',
                    onRedraw: _busy || plan.draws.isEmpty ? null : _draw,
                    onConfirm: _busy ? null : () => _commit(plan),
                  ),
      ),
    );
  }

  Widget _people(BuildContext context, HandoverData data) {
    final p = context.qortPalette;
    final targets = [
      for (final t in _Target.values)
        if (t == _Target.out || _stageOf(t) != null) t,
    ];
    final unplayed = data.unplayed;
    final injured = [
      for (final t in targets)
        if (t != _Target.out)
          for (final x in _lists[t]!)
            if (data.isInjured(x['user_id'])) x['name'],
    ];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_error != null) PlanNotice(_error!, danger: true),
        if (unplayed.isNotEmpty)
          PlanNotice([
            'Liko nesužaista ar nepatvirtinta: ${unplayed.length}. '
                'Į vietas šie mačai neįskaičiuoti:',
            for (final m in unplayed.take(5))
              '${data.nameOf(m['player1_id'])} – '
                  '${data.nameOf(m['player2_id'])}'
                  '${switch (m['status']) {
                'played_waiting' => ' (laukia patvirtinimo)',
                'disputed' => ' (ginčijamas)',
                _ => '',
              }}',
            if (unplayed.length > 5) 'ir dar ${unplayed.length - 5}.',
          ].join('\n')),
        if (injured.isNotEmpty)
          PlanNotice(
            'Traumuoti: ${injured.join(', ')}. Jų varžovams bus įskaityta '
            'techninė pergalė.',
          ),
        for (final t in targets)
          if (t != _Target.out || _lists[t]!.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
              decoration: QortTheme.card(p),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${_label(t)}: ${_lists[t]!.length}',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final person in _lists[t]!)
                    Row(
                      children: [
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              text: '${person['name']}',
                              children: [
                                TextSpan(
                                  text: _detail(person),
                                  style: TextStyle(color: p.textSecondary),
                                ),
                              ],
                            ),
                            style: TextStyle(color: p.textPrimary),
                          ),
                        ),
                        PopupMenuButton<_Target>(
                          tooltip: 'Perkelti',
                          enabled: !_busy,
                          onSelected: (to) => _move(person, t, to),
                          itemBuilder: (_) => [
                            for (final to in targets)
                              if (to != t)
                                PopupMenuItem(
                                  value: to,
                                  child: Text(_label(to)),
                                ),
                          ],
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              'Perkelti',
                              style: TextStyle(color: p.primary),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
      ],
    );
  }

  String _detail(Map<String, dynamic> person) => [
        if (person['position'] != null)
          '  ${person['position']} vieta'
        else if (person['group'] != null)
          '  ${person['group']}, ${person['points']} tšk.',
      ].join();
}
