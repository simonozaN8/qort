import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_colors.dart';
import '../tournament/tournament_engine.dart';
import '../tournament/tournament_placement.dart';

/// Turnyro užbaigimas arba atšaukimas. Grąžina naują būseną (`finished` /
/// `cancelled`) arba null, jei organizatorius nieko nepatvirtino.
///
/// Nesužaisti mačai užbaigti netrukdo — organizatorius tik mato, kas liko.
class TournamentFinishScreen extends StatefulWidget {
  const TournamentFinishScreen({
    super.key,
    required this.tournamentId,
    required this.tournamentName,
  });

  final String tournamentId;
  final String tournamentName;

  @override
  State<TournamentFinishScreen> createState() => _TournamentFinishScreenState();
}

class _TournamentFinishScreenState extends State<TournamentFinishScreen> {
  static const Color _accent = Color(0xFFEAB308);

  TournamentFinishPlan? _plan;
  List<TournamentPlacement> _placements = [];
  bool _busy = true;
  bool _edited = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final plan = await TournamentEngine.planFinish(widget.tournamentId);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _placements = plan.placements;
        _edited = false;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Nepavyko įkelti: $e';
        _busy = false;
      });
    }
  }

  void _showError(Object e) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(e.toString().replaceFirst('Exception: ', '')),
        backgroundColor: Colors.red,
      ),
    );
  }

  Future<void> _run(Future<void> Function() action, String result) async {
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showError(e);
    }
  }

  String _name(dynamic userId) {
    for (final p in _placements) {
      if (p.userId == userId?.toString()) return p.name;
    }
    return 'Žaidėjas';
  }

  Future<bool> _confirm({
    required String title,
    required Widget content,
    required String action,
    required Color color,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: QortColors.surface,
          title: Text(
            title,
            style: const TextStyle(color: QortColors.textPrimary),
          ),
          content: content,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Grįžti'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: color,
                foregroundColor: Colors.white,
              ),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _finish() async {
    final ok = await _confirm(
      title: 'Užbaigti turnyrą?',
      content: Text(
        '${_summary().join('\n')}\n\n'
        '${_noRp ? 'Vietos bus patvirtintos' : 'Vietos ir RP bus išdalinti'}, '
        'turnyras užrakintas. '
        'Atšaukti šio veiksmo negalima.',
        style: const TextStyle(color: QortColors.textSecondary),
      ),
      action: 'Užbaigti',
      color: Colors.green.shade700,
    );
    if (!ok) return;
    await _run(
      () => TournamentEngine.distributePointsAndCloseTournament(
        widget.tournamentId,
        placements: _placements,
      ),
      'finished',
    );
  }

  Future<void> _cancel() async {
    final reason = TextEditingController();
    final ok = await _confirm(
      title: 'Atšaukti turnyrą?',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Niekas negaus vietų ir RP, dalyviai gaus pranešimą. '
            'Atkurti turnyrą galės tik administratorius.',
            style: TextStyle(color: QortColors.textSecondary),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: reason,
            maxLength: 200,
            style: const TextStyle(color: QortColors.textPrimary),
            decoration: const InputDecoration(
              labelText: 'Priežastis (matys dalyviai)',
              hintText: 'Pvz., nesusirinko dalyviai',
            ),
          ),
        ],
      ),
      action: 'Atšaukti turnyrą',
      color: Colors.red,
    );
    if (!ok) return;
    await _run(
      () => TournamentEngine.cancelTournament(
        widget.tournamentId,
        reason: reason.text,
      ),
      'cancelled',
    );
  }

  Future<void> _walkover(Map<String, dynamic> match, String winnerId) async {
    final ok = await _confirm(
      title: 'Techninė pergalė?',
      content: Text(
        '${_name(winnerId)} laimi, nes varžovas neatvyko (W/O).',
        style: const TextStyle(color: QortColors.textSecondary),
      ),
      action: 'Įskaityti',
      color: Colors.orange.shade800,
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      final res = await TournamentEngine.finalizeMatchAndAdvance(
        matchId: match['id'].toString(),
        walkoverWinnerId: winnerId,
        completionNote: 'Varžovas neatvyko',
        adminOverride: true,
      );
      if (res['success'] != true) {
        throw Exception(res['message'] ?? 'Nepavyko įskaityti');
      }
      if (mounted) await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showError(e);
    }
  }

  void _setPlace(TournamentPlacement target, int place) {
    setState(() {
      _edited = true;
      _placements = movePlace(_placements, target, place);
    });
  }

  /// Vien besikeičiančios poros: RP neskiriami.
  bool get _noRp => _plan!.meetings.isNotEmpty && _plan!.realMatches.isEmpty;

  List<String> _summary() {
    final plan = _plan!;
    final rotating = plan.meetings.isNotEmpty;
    final missed = plan.meetings.where((m) => !m.isDone);
    final total = plan.realMatches.length;
    final absent = plan.absent.length;
    return [
      if (rotating) ...[
        missed.isEmpty
            ? 'Sužaidė visos grupės (${plan.meetings.length}).'
            : 'Nesužaidė grupių: ${missed.length} iš ${plan.meetings.length}. '
                'Jos bus pažymėtos „Neįvyko“.',
        if (missed.any((m) => m.isWaiting || m.status == 'disputed'))
          'Yra nepatvirtintų ar ginčijamų grupių rezultatų – jie nebus '
              'įskaityti.',
        'Besikeičiančių porų rezultatai į RP neskaičiuojami, nes priklauso ir '
            'nuo porininko.',
      ],
      if (total == 0 && rotating)
        ...const <String>[]
      else if (total == 0)
        'Mačų nebuvo.'
      else if (plan.unplayed.isEmpty)
        'Sužaisti visi mačai ($total).'
      else
        'Nesužaista mačų: ${plan.unplayed.length} iš $total.',
      if (plan.unconfirmed.isNotEmpty)
        'Iš jų su nepatvirtintu ar ginčijamu rezultatu: '
            '${plan.unconfirmed.length} — jie nebus įskaityti.',
      if (!rotating &&
          total == plan.unplayed.length &&
          absent < plan.placements.length)
        'Nesužaista nė vieno mačo — vietos siūlomos pagal eilę piramidėje.',
      if (absent > 0)
        'Dalyvių, nežaidusių nė karto: $absent iš ${plan.placements.length} — '
            'liks be vietos ir RP.',
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QortColors.background,
      appBar: AppBar(
        backgroundColor: QortColors.surface,
        foregroundColor: QortColors.textPrimary,
        title: const Text('Turnyro užbaigimas'),
      ),
      body: _busy
          ? const Center(child: CircularProgressIndicator(color: _accent))
          : _error != null
              ? _message(_error!)
              : _buildBody(),
    );
  }

  Widget _message(String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: QortColors.textSecondary),
          ),
        ),
      );

  Widget _heading(String text, [String? hint]) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              text,
              style: const TextStyle(
                color: QortColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            if (hint != null)
              Text(
                hint,
                style: const TextStyle(
                  color: QortColors.textSecondary,
                  fontSize: 12,
                ),
              ),
          ],
        ),
      );

  Widget _buildBody() {
    final plan = _plan!;
    if (plan.tournament['finished_at'] != null) {
      return _message('Turnyras jau užbaigtas, taškai išdalinti.');
    }
    if (plan.tournament['status'] == 'cancelled') {
      return _message('Turnyras atšauktas.');
    }

    final ranked = _placements.where((p) => p.place != null).toList();
    final absent = _placements.where((p) => p.place == null).toList();
    final open = plan.unplayed
        .where((m) => m['player1_id'] != null && m['player2_id'] != null)
        .toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          widget.tournamentName,
          style: const TextStyle(
            color: QortColors.textPrimary,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        for (final line in ranked.isEmpty
            ? ['Dar nesužaistas nė vienas mačas, todėl turnyrą galima tik atšaukti.']
            : _summary())
          Text(line, style: const TextStyle(color: QortColors.textSecondary)),
        if (ranked.isNotEmpty) ...[
          _heading(
            'Galutinės vietos',
            _noRp
                ? 'Vietą galite pakeisti.'
                : 'Vietą galite pakeisti. Vienodą vietą užėmę pasidalija RP po '
                    'lygiai.',
          ),
          for (final (i, p) in ranked.indexed) ...[
            if (p.group.isNotEmpty && (i == 0 || ranked[i - 1].group != p.group))
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child:
                    Text(p.group, style: const TextStyle(color: _accent)),
              ),
            _placeRow(p, ranked),
          ],
          if (_edited)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() {
                  _placements = plan.placements;
                  _edited = false;
                }),
                child: const Text('Grąžinti apskaičiuotas vietas'),
              ),
            ),
        ],
        if (ranked.isNotEmpty && absent.isNotEmpty) ...[
          _heading('Nežaidė'),
          Text(
            absent.map((p) => p.name).join(', '),
            style: const TextStyle(color: QortColors.textSecondary),
          ),
        ],
        if (open.isNotEmpty) ...[
          _heading(
            'Nesužaisti mačai',
            'Užbaigus bus pažymėti „Neįvyko“. Jei varžovas neatvyko, '
                'paspauskite laimėtoją.',
          ),
          for (final m in open) _openMatchRow(m),
        ],
        const SizedBox(height: 32),
        if (ranked.isNotEmpty) ...[
          ElevatedButton.icon(
            onPressed: _finish,
            icon: const Icon(LucideIcons.flag, size: 18),
            label: Text(_noRp ? 'Užbaigti turnyrą' : 'Užbaigti ir išdalinti RP'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _accent,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
          const SizedBox(height: 12),
        ],
        OutlinedButton.icon(
          onPressed: _cancel,
          icon: const Icon(LucideIcons.ban, size: 18),
          label: const Text('Atšaukti turnyrą'),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.redAccent,
            side: const BorderSide(color: Colors.redAccent),
            padding: const EdgeInsets.symmetric(vertical: 16),
          ),
        ),
      ],
    );
  }

  Widget _placeRow(TournamentPlacement p, List<TournamentPlacement> ranked) {
    final peers = ranked.where((o) => o.group == p.group).toList();
    final tied = peers.where((o) => o.place == p.place).length;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: SizedBox(
        width: 48,
        child: Text(
          placeLabel(p.place!, tied),
          style: const TextStyle(
            color: _accent,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      title: Text(
        p.name,
        style: const TextStyle(color: QortColors.textPrimary, fontSize: 14),
      ),
      trailing: PopupMenuButton<int>(
        tooltip: 'Keisti vietą',
        color: QortColors.surface,
        icon: const Icon(
          LucideIcons.pencil,
          size: 16,
          color: QortColors.textSecondary,
        ),
        onSelected: (place) => _setPlace(p, place),
        itemBuilder: (_) => [
          for (var i = 1; i <= peers.length; i++)
            PopupMenuItem(
              value: i,
              child: Text(
                '$i vieta',
                style: const TextStyle(color: QortColors.textPrimary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _openMatchRow(Map<String, dynamic> m) {
    Widget player(dynamic id) => Expanded(
          child: OutlinedButton(
            onPressed: () => _walkover(m, id.toString()),
            style: OutlinedButton.styleFrom(
              foregroundColor: QortColors.textPrimary,
              side: const BorderSide(color: QortColors.border),
            ),
            child: Text(_name(id), overflow: TextOverflow.ellipsis),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          player(m['player1_id']),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'vs',
              style: TextStyle(color: QortColors.textSecondary),
            ),
          ),
          player(m['player2_id']),
        ],
      ),
    );
  }
}
