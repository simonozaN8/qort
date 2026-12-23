import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_palette.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/utils/datetime_utils.dart';
import '../tournament/match_scoring.dart';
import '../tournament/stage_mode.dart';
import '../tournament/tournament_placement.dart' show isByeMatch;
import 'organizer_overview.dart';

enum MatchFilter {
  open('Nebaigti'),
  today('Šiandien'),
  overdue('Laikas praėjo'),
  unscheduled('Be laiko'),
  unconfirmed('Laukia patvirtinimo'),
  disputed('Ginčijami'),
  done('Baigti'),
  all('Visi');

  const MatchFilter(this.label);
  final String label;

  List<Map<String, dynamic>> of(
    OrganizerOverview overview,
    List<Map<String, dynamic>> matches,
    DateTime now,
  ) =>
      switch (this) {
        open => overview.open,
        overdue => overview.overdue,
        unconfirmed => overview.unconfirmed,
        disputed => overview.disputed,
        unscheduled => [
            for (final m in overview.open)
              if (m['scheduled_time'] == null && _isWaiting(m)) m,
          ],
        today => [
            for (final m in matches)
              if (DateUtils.isSameDay(matchTime(m), now)) m,
          ],
        done => [
            for (final m in matches)
              if (m['status'] == 'completed' || m['status'] == 'cancelled') m,
          ],
        all => matches,
      };
}

DateTime? matchTime(Map m) => m['scheduled_time'] == null
    ? null
    : DateTimeUtils.fromIso(m['scheduled_time'].toString());

bool _isWaiting(Map m) => !const {
      'completed',
      'cancelled',
      'played_waiting',
      'disputed',
    }.contains(m['status']);

/// Ar priminimas žaidėjams ką nors duotų: jie turi patvirtinti rezultatą,
/// susitarti dėl laiko, atvykti arba įvesti rezultatą.
bool canRemindMatch(Map m, List<dynamic> stages, DateTime now) {
  if (m['player1_id'] == null || m['player2_id'] == null) return false;
  if (m['status'] == 'played_waiting') return true;
  if (!_isWaiting(m)) return false;
  if (StageMode.ofMatch(m, stages) != StageMode.organizer) return true;
  // Čia laiką skiria ir rezultatą įveda organizatorius.
  return matchTime(m)?.isAfter(now) ?? false;
}

/// Ar [userId] pats žaidžia šį mačą.
bool playsInMatch(Map m, String? userId) =>
    userId != null &&
    (m['player1_id'] == userId || m['player2_id'] == userId);

/// Pulto langas „Mačai“.
class OrganizerMatchesView extends StatefulWidget {
  const OrganizerMatchesView({
    super.key,
    required this.overview,
    required this.matches,
    required this.stages,
    required this.nameOf,
    required this.venueType,
    required this.now,
    required this.closed,
    required this.filter,
    required this.onFilter,
    required this.onResult,
    required this.onSchedule,
    required this.onDispute,
    required this.onRemind,
    this.ownId,
  });

  final OrganizerOverview overview;
  final List<Map<String, dynamic>> matches;
  final List<Map<String, dynamic>> stages;
  final String Function(dynamic userId) nameOf;
  final String venueType;
  final DateTime now;
  final bool closed;
  final MatchFilter filter;
  final ValueChanged<MatchFilter> onFilter;
  final ValueChanged<Map<String, dynamic>> onResult;
  final ValueChanged<Map<String, dynamic>> onSchedule;
  final ValueChanged<Map<String, dynamic>> onDispute;
  final ValueChanged<List<Map<String, dynamic>>> onRemind;

  /// Padėjėjas, kuris pats žaidžia: savo mačo rezultatą jis veda kaip žaidėjas.
  final String? ownId;

  @override
  State<OrganizerMatchesView> createState() => _OrganizerMatchesViewState();
}

class _OrganizerMatchesViewState extends State<OrganizerMatchesView> {
  String _query = '';
  String? _stage;
  String? _venue;

  static String _venueOf(Map m) => m['venue_name']?.toString().trim() ?? '';

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final real = widget.matches.where((m) => !isByeMatch(m)).toList();
    final lists = {
      for (final f in MatchFilter.values)
        f: f.of(widget.overview, real, widget.now),
    };
    final venues = {
      for (final m in real)
        if (_venueOf(m).isNotEmpty) _venueOf(m),
    }.toList()
      ..sort();
    final stages = {
      for (final s in widget.stages)
        if (real.any((m) => m['stage'] == s['id']))
          s['id'].toString(): _stageName(s),
    };
    final stage = stages.containsKey(_stage) ? _stage : null;
    final venue = venues.contains(_venue) ? _venue : null;
    final query = _query.trim().toLowerCase();

    final shown = [
      for (final m in lists[widget.filter]!)
        if ((stage == null || m['stage'] == stage) &&
            (venue == null || _venueOf(m) == venue) &&
            (query.isEmpty ||
                [m['player1_id'], m['player2_id']].any((id) =>
                    widget.nameOf(id).toLowerCase().contains(query))))
          m,
    ]..sort(_byTime);
    final remind = widget.closed
        ? const <Map<String, dynamic>>[]
        : [
            for (final m in shown)
              if (canRemindMatch(m, widget.stages, widget.now)) m,
          ];

    final header = [
      OrganizerSearchField(
        hint: 'Ieškoti žaidėjo',
        onChanged: (v) => setState(() => _query = v),
      ),
      OrganizerFilterChips<MatchFilter>(
        values: [
          for (final f in MatchFilter.values)
            if (f == widget.filter ||
                f == MatchFilter.open ||
                f == MatchFilter.all ||
                lists[f]!.isNotEmpty)
              (f, f.label, lists[f]!.length),
        ],
        selected: widget.filter,
        onSelected: widget.onFilter,
      ),
      if (stages.length > 1)
        OrganizerDropdown(
          all: 'Visi etapai',
          values: stages,
          selected: stage,
          onChanged: (v) => setState(() => _stage = v),
        ),
      if (venues.length > 1)
        OrganizerDropdown(
          all: '${widget.venueType}: visi',
          values: {for (final v in venues) v: '${widget.venueType} $v'},
          selected: venue,
          onChanged: (v) => setState(() => _venue = v),
        ),
      if (remind.length > 1 &&
          (widget.filter == MatchFilter.overdue ||
              widget.filter == MatchFilter.unconfirmed ||
              widget.filter == MatchFilter.unscheduled))
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => widget.onRemind(remind),
            icon: const Icon(LucideIcons.bell, size: 16),
            label: Text('Priminti visiems, mačų: ${remind.length}'),
          ),
        ),
      if (shown.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Text(
            real.isEmpty ? 'Mačai dar nesudaryti.' : 'Tokių mačų nėra.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textSecondary),
          ),
        ),
    ];

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        72 + MediaQuery.of(context).padding.bottom,
      ),
      itemCount: header.length + shown.length,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: i < header.length ? header[i] : _row(p, shown[i - header.length]),
      ),
    );
  }

  int _byTime(Map<String, dynamic> a, Map<String, dynamic> b) {
    final ta = matchTime(a), tb = matchTime(b);
    if (ta != null && tb != null && ta != tb) return ta.compareTo(tb);
    if ((ta == null) != (tb == null)) return ta == null ? 1 : -1;
    int order(Map m) => widget.stages.indexWhere((s) => s['id'] == m['stage']);
    int number(Map m, String key) =>
        int.tryParse(m[key]?.toString() ?? '') ?? 0;
    for (final c in [
      order(a).compareTo(order(b)),
      number(a, 'round').compareTo(number(b, 'round')),
      number(a, 'match_num').compareTo(number(b, 'match_num')),
    ]) {
      if (c != 0) return c;
    }
    return a['id'].toString().compareTo(b['id'].toString());
  }

  String _stageName(Map s) {
    final division = s['division']?.toString() ?? 'Visi';
    final name = s['name']?.toString() ?? 'Etapas';
    return division == 'Visi' ? name : '$division, $name';
  }

  String _where(Map<String, dynamic> m) {
    final stage =
        widget.stages.where((s) => s['id'] == m['stage']).firstOrNull;
    final details = m['match_details'];
    final label = details is Map ? details['label']?.toString() ?? '' : '';
    final group = m['group_name']?.toString().trim() ?? '';
    final round = int.tryParse(m['round']?.toString() ?? '');
    return [
      m['stage'] == 'ladder'
          ? 'Piramidė'
          : stage == null
              ? 'Mačas'
              : _stageName(stage),
      if (group.isNotEmpty) group,
      if (label.isNotEmpty)
        label
      else if (group.isEmpty && round != null && round < 90)
        '$round ratas',
    ].join(' · ');
  }

  Widget _row(QortPalette p, Map<String, dynamic> m) {
    final status = m['status']?.toString();
    final time = matchTime(m);
    final hasScore = const {'completed', 'played_waiting', 'disputed'}
        .contains(status);
    final details = m['match_details'];
    final shown = shownScore(m['score_p1'], m['score_p2'],
        details is Map ? details['score_str'] : null);
    final known = m['player1_id'] != null && m['player2_id'] != null;
    final own = playsInMatch(m, widget.ownId);
    final overdue = widget.overview.overdue.contains(m);
    final (state, color) = switch (status) {
      'completed' => ('Baigtas', p.success),
      'cancelled' => ('Neįvyko', p.textSecondary),
      'disputed' => ('Ginčijamas', const Color(0xFFDC2626)),
      'played_waiting' => ('Laukia patvirtinimo', const Color(0xFFD97706)),
      _ when overdue => ('Laikas praėjo', const Color(0xFFD97706)),
      _ when !known => ('Laukia varžovo', p.textSecondary),
      _ => ('Nesužaistas', p.textSecondary),
    };
    final place = [
      if (time != null) DateFormat('MM-dd HH:mm').format(time),
      if ((m['location_name']?.toString() ?? '').isNotEmpty)
        m['location_name'].toString(),
      if (_venueOf(m).isNotEmpty) '${widget.venueType} ${_venueOf(m)}',
    ].join(' · ');

    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: p.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _where(m),
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  state,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final (id, score) in [
              (m['player1_id'], shown.a),
              (m['player2_id'], shown.b),
            ])
              Row(
                children: [
                  Expanded(
                    child: Text(
                      id == null ? 'Dar nežinomas' : widget.nameOf(id),
                      style: TextStyle(
                        color: id == null ? p.textSecondary : p.textPrimary,
                        fontSize: 15,
                        fontWeight: id != null && m['winner_id'] == id
                            ? FontWeight.bold
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  if (hasScore)
                    Text(
                      score,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                ],
              ),
            if (hasScore && shown.detail != null)
              Text(
                shown.detail!,
                style: TextStyle(color: p.textSecondary, fontSize: 12),
              ),
            const SizedBox(height: 4),
            Text(
              place.isEmpty ? 'Laikas nepaskirtas' : place,
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            if (own && !widget.closed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Jūsų mačas: rezultatą veskite turnyro lange kaip žaidėjas.',
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ),
            if (!widget.closed)
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  if (canRemindMatch(m, widget.stages, widget.now))
                    TextButton(
                      onPressed: () => widget.onRemind([m]),
                      child: const Text('Priminti'),
                    ),
                  if (_isWaiting(m))
                    TextButton(
                      onPressed: () => widget.onSchedule(m),
                      child: Text(time == null ? 'Skirti laiką' : 'Laikas'),
                    ),
                  if (own)
                    const SizedBox.shrink()
                  else if (status == 'disputed')
                    TextButton(
                      onPressed: () => widget.onDispute(m),
                      child: const Text('Spręsti ginčą'),
                    )
                  else if (known && status != 'cancelled')
                    TextButton(
                      onPressed: () => widget.onResult(m),
                      child: Text(
                        hasScore ? 'Taisyti rezultatą' : 'Įvesti rezultatą',
                      ),
                    ),
                ],
              )
            else
              const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}

class OrganizerSearchField extends StatelessWidget {
  const OrganizerSearchField({
    super.key,
    required this.hint,
    required this.onChanged,
  });

  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: p.border),
    );
    return TextField(
      onChanged: onChanged,
      style: TextStyle(color: p.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(color: p.textSecondary),
        prefixIcon: Icon(LucideIcons.search, size: 18, color: p.textSecondary),
        filled: true,
        fillColor: p.surface,
        border: border,
        enabledBorder: border,
      ),
    );
  }
}

class OrganizerFilterChips<T> extends StatelessWidget {
  const OrganizerFilterChips({
    super.key,
    required this.values,
    required this.selected,
    required this.onSelected,
  });

  /// Reikšmė, pavadinimas ir kiekis.
  final List<(T, String, int)> values;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final (value, label, count) in values)
          ChoiceChip(
            label: Text('$label $count'),
            selected: value == selected,
            showCheckmark: false,
            selectedColor: p.chipSelected,
            backgroundColor: p.chipUnselectedBg,
            side: BorderSide(
              color: value == selected ? p.chipSelected : p.border,
            ),
            labelStyle: TextStyle(
              color: value == selected ? Colors.white : p.chipUnselectedText,
              fontSize: 13,
            ),
            onSelected: (_) => onSelected(value),
          ),
      ],
    );
  }
}

class OrganizerDropdown extends StatelessWidget {
  const OrganizerDropdown({
    super.key,
    required this.all,
    required this.values,
    required this.selected,
    required this.onChanged,
  });

  /// Pasirinkimo „nefiltruoti“ pavadinimas.
  final String all;
  final Map<String, String> values;
  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: selected,
          isExpanded: true,
          dropdownColor: p.surface,
          style: TextStyle(color: p.textPrimary, fontSize: 14),
          items: [
            DropdownMenuItem(value: null, child: Text(all)),
            for (final e in values.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}
