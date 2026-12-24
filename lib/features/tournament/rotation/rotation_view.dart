import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../core/services/match_proposal_service.dart';
import '../../../core/theme/notification_bell.dart';
import '../../../core/theme/qort_palette_extension.dart';
import '../../../core/theme/qort_theme.dart';
import '../../../core/utils/lt_plural.dart';
import 'rotation.dart';
import 'rotation_card.dart';
import 'rotation_service.dart';

enum RotationShow { meetings, table }

/// Besikeičiančių porų grupės arba asmeninė lentelė: turnyro puslapyje ir
/// organizatoriaus pulte.
class RotationView extends StatefulWidget {
  const RotationView({
    super.key,
    required this.tournamentId,
    required this.stages,
    required this.userId,
    this.show = RotationShow.meetings,
    this.organizer = false,
    this.helper = false,
    this.closed = false,
    this.substitutes = const {},
    this.venueType = 'Aikštelė',
    this.onChanged,
    this.service = const RotationService(),
  });

  final String tournamentId;

  /// Turnyro etapų nustatymai (pavadinimams).
  final List<dynamic> stages;
  final String? userId;
  final RotationShow show;
  final bool organizer;
  final bool helper;
  final bool closed;
  final Map<String, String> substitutes;
  final String venueType;
  final VoidCallback? onChanged;
  final RotationService service;

  @override
  State<RotationView> createState() => _RotationViewState();
}

class _RotationViewState extends State<RotationView> {
  List<RotationStage>? _state;
  String? _error;
  String? _stageId;
  int? _round;
  String _query = '';

  @override
  void initState() {
    super.initState();
    NotificationBell.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    NotificationBell.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final state = await widget.service.state(widget.tournamentId);
      if (mounted) {
        setState(() {
          _state = state;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = MatchProposalService.errorText(e));
    }
  }

  void _changed() {
    _load();
    widget.onChanged?.call();
  }

  String _stageName(String id) {
    final s = widget.stages
        .whereType<Map>()
        .where((s) => s['id'].toString() == id)
        .firstOrNull;
    final division = '${s?['division'] ?? 'Visi'}';
    final name = '${s?['name'] ?? 'Etapas'}';
    return division == 'Visi' ? name : '$division, $name';
  }

  Future<void> _nextRound(RotationStage s) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pradėti kitą ratą dabar?'),
        content: Text(
          s.unfinished == 0
              ? 'Bus sudarytos naujos grupės, žaidėjai gaus pranešimą.'
              : 'Dar nebaigusių grupių: ${s.unfinished}. Jos galės sužaisti ir '
                  'vėliau, o visi žaidėjai jau gaus naujas grupes.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Atšaukti'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Pradėti'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    String text;
    try {
      text = await widget.service.nextRound(widget.tournamentId, s.id)
          ? 'Naujas ratas sudarytas, žaidėjams pranešta.'
          : 'Naujo rato sudaryti nepavyko.';
    } catch (e) {
      text = MatchProposalService.errorText(e);
    }
    messenger.showSnackBar(SnackBar(content: Text(text)));
    if (mounted) setState(() => _round = null);
    _changed();
  }

  Widget _chips<T>(Map<T, String> options, T selected, ValueChanged<T> onTap) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final e in options.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: e.key == selected,
                onSelected: (_) => onTap(e.key),
              ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final state = _state;
    Widget message(String text) => ListView(
          padding: const EdgeInsets.all(32),
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textSecondary, height: 1.4),
            ),
          ],
        );
    if (state == null) {
      return _error == null
          ? const Center(child: CircularProgressIndicator())
          : message(_error!);
    }
    if (state.isEmpty) {
      return message(widget.organizer
          ? 'Grupės dar nesudarytos.'
          : 'Grupės dar nesudarytos. Kai organizatorius pradės, čia matysite, '
              'su kuo žaidžiate.');
    }
    final mine = state.where((s) =>
        s.meetings.any((m) => m.has(widget.userId)));
    final stage = state.where((s) => s.id == _stageId).firstOrNull ??
        mine.firstOrNull ??
        state.first;
    final head = [
      if (state.length > 1)
        _chips({for (final s in state) s.id: _stageName(s.id)}, stage.id,
            (id) => setState(() {
                  _stageId = id;
                  _round = null;
                })),
    ];
    return RefreshIndicator(
      onRefresh: _load,
      child: widget.show == RotationShow.table
          ? _table(stage, head)
          : _meetings(stage, head),
    );
  }

  Widget _meetings(RotationStage s, List<Widget> head) {
    final p = context.qortPalette;
    final round = _round ?? s.round;
    final query = _query.trim().toLowerCase();
    // Žaidėjui pirmiausia rūpi jo paties grupės, iš bet kurio rato.
    final own = widget.organizer
        ? const <RotationMeeting>[]
        : [
            for (final m in s.meetings)
              if (m.has(widget.userId) && (!m.isDone || m.round == round)) m,
          ];
    final shown = [
      for (final m in s.meetings)
        if (m.round == round &&
            !own.contains(m) &&
            (query.isEmpty ||
                m.players.any((x) => x.name.toLowerCase().contains(query))))
          m,
    ];
    if (widget.organizer) {
      int order(RotationMeeting m) => switch (m.status) {
            'disputed' => 0,
            'waiting' => 1,
            'open' => 2,
            _ => 3,
          };
      shown.sort((a, b) {
        final c = order(a).compareTo(order(b));
        return c != 0 ? c : a.number.compareTo(b.number);
      });
    }
    Widget title(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 4),
          child: Text(
            text,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
    final big = s.meetings.where((m) => m.round == round).length > 5;
    final header = [
      ...head,
      if (own.isNotEmpty) title(own.length == 1 ? 'Mano grupė' : 'Mano grupės'),
      for (final m in own) _card(m),
      if (s.round > 1)
        _chips({
          for (var i = s.round; i >= 1; i--)
            i: i == s.round ? '$i ratas iš ${s.rounds}' : '$i ratas',
        }, round, (r) => setState(() => _round = r))
      else
        title('1 ratas iš ${s.rounds}'),
      if (widget.organizer &&
          !widget.closed &&
          !widget.helper &&
          s.round < s.rounds)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Kitas ratas prasidės pats: kai sužais visos grupės arba '
                'praeis terminas.',
                style: TextStyle(color: p.textSecondary, height: 1.4),
              ),
              TextButton.icon(
                onPressed: () => _nextRound(s),
                icon: const Icon(LucideIcons.shuffle, size: 16),
                label: const Text('Pradėti kitą ratą dabar'),
              ),
            ],
          ),
        ),
      if (big)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            onChanged: (v) => setState(() => _query = v),
            style: TextStyle(color: p.textPrimary),
            decoration: const InputDecoration(
              hintText: 'Ieškoti žaidėjo',
              prefixIcon: Icon(LucideIcons.search, size: 18),
            ),
          ),
        ),
    ];
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, 72 + MediaQuery.of(context).padding.bottom),
      itemCount: header.length + shown.length,
      itemBuilder: (_, i) =>
          i < header.length ? header[i] : _card(shown[i - header.length]),
    );
  }

  Widget _card(RotationMeeting m) => RotationCard(
        key: ValueKey(m.id),
        meeting: m,
        userId: widget.userId,
        organizer: widget.organizer,
        closed: widget.closed,
        substitutes: widget.substitutes,
        venueType: widget.venueType,
        service: widget.service,
        onChanged: _changed,
      );

  Widget _table(RotationStage s, List<Widget> head) {
    final p = context.qortPalette;
    final secondary = TextStyle(color: p.textSecondary, height: 1.4);
    final fewer = s.table.any((r) => !r.enough);
    final finalists = [
      for (final r in s.table)
        if (s.finalResults.containsKey(r.userId)) r,
    ];
    final others = [
      for (final r in s.table)
        if (!s.finalResults.containsKey(r.userId)) r,
    ];
    Widget title(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            text,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ...head,
        if (s.table.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'Rezultatų dar nėra.',
              textAlign: TextAlign.center,
              style: secondary,
            ),
          )
        else ...[
          if (finalists.isNotEmpty) ...[
            title('Finalas'),
            for (final r in finalists) _row(s, r, s.finalResults[r.userId]),
            const SizedBox(height: 8),
            if (others.isNotEmpty) title('Kitos vietos'),
          ],
          for (final r in others) _row(s, r),
          const SizedBox(height: 4),
          if (finalists.isNotEmpty || s.finalMeeting?.isDone == false)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                finalists.isNotEmpty
                    ? 'Pirmas vietas lėmė tik finalo mačai, kitas – visi '
                        'turnyro mačai.'
                    : 'Pirmas vietas lems finalas.',
                style: secondary,
              ),
            ),
          Text(
            s.scoring.sets
                ? 'Vietą lemia laimėtų mačų dalis, o jai sutapus – setų ir '
                    '${s.scoring.games ? 'geimų' : 'taškų'} skirtumas.'
                : 'Kiekvienas gauna savo poros taškus. Vietą lemia jų '
                    'vidurkis per mačą, todėl nesužaistas mačas nekenkia.',
            style: secondary,
          ),
        ],
        if (fewer) ...[
          const SizedBox(height: 12),
          Text(
            'Pilkai pažymėti sužaidė mažiau nei ${s.minGames} mačus, todėl '
            'stovi žemiau.',
            style: secondary,
          ),
        ],
      ],
    );
  }

  /// [last] — finalininko rezultatas finale: rodomas pirmas, nes lemia vietą.
  Widget _row(RotationStage s, RotationRow r, [RotationResult? last]) {
    final p = context.qortPalette;
    final mine = r.userId == widget.userId;
    final text = r.enough ? p.textPrimary : p.textSecondary;
    final medal = !r.enough
        ? null
        : switch (r.place) {
            1 => const Color(0xFFEAB308),
            2 => const Color(0xFF94A3B8),
            3 => const Color(0xFFC2773B),
            _ => null,
          };
    final (:games, :wins, :points, :against) = last ??
        (games: r.games, wins: r.wins, points: r.points, against: r.against);
    final diff = points - against;
    String number(double v) => v.toStringAsFixed(1).replaceFirst('.', ',');
    final (value, unit) = s.scoring.sets
        ? ('$wins iš $games', last == null ? 'laimėta' : 'laimėta finale')
        : (
            number(last == null ? r.average : points / games),
            last == null ? 'vidurkis' : 'vidurkis finale',
          );
    final detail = s.scoring.sets
        ? '${s.scoring.games ? 'Geimai' : 'Taškai'} $points:$against '
            '(${diff > 0 ? '+' : ''}$diff)'
        : '$games ${ltPlural(games, 'mačas', 'mačai', 'mačų')}, $points '
            '${ltPlural(points, 'taškas', 'taškai', 'taškų')}';
    final whole = last == null
        ? null
        : s.scoring.sets
            ? 'Visame turnyre ${r.wins} iš ${r.games}'
            : 'Visame turnyre vidurkis ${number(r.average)}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: QortTheme.card(p, borderColor: mine ? p.primary : null),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: medal ?? p.surfaceElevated,
              border: medal == null ? Border.all(color: p.border) : null,
            ),
            child: Text(
              '${r.place}',
              style: TextStyle(
                color: medal == null ? text : const Color(0xFF0B1220),
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  detail,
                  style: TextStyle(color: p.textSecondary, fontSize: 13),
                ),
                if (whole != null)
                  Text(
                    whole,
                    style: TextStyle(color: p.textSecondary, fontSize: 13),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value,
                style: TextStyle(
                  color: text,
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                unit,
                style: TextStyle(color: p.textSecondary, fontSize: 12),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Kai dalis divizionų žaidžia besikeičiančiomis poromis, o dalis — ne.
class RotationOr extends StatefulWidget {
  const RotationOr({
    super.key,
    required this.stages,
    required this.rotation,
    required this.other,
  });

  final List<dynamic> stages;
  final Widget rotation;
  final Widget Function() other;

  @override
  State<RotationOr> createState() => _RotationOrState();
}

class _RotationOrState extends State<RotationOr> {
  bool _other = false;

  @override
  Widget build(BuildContext context) {
    if (!hasRotation(widget.stages)) return widget.other();
    if (widget.stages.every((s) => s is Map && isRotatingFormat(s['format']))) {
      return widget.rotation;
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Besikeičiančios poros')),
              ButtonSegment(value: true, label: Text('Kiti mačai')),
            ],
            selected: {_other},
            onSelectionChanged: (v) => setState(() => _other = v.first),
          ),
        ),
        Expanded(child: _other ? widget.other() : widget.rotation),
      ],
    );
  }
}
