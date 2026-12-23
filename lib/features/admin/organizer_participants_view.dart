import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_palette.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../tournament/tournament_placement.dart' show isByeMatch;
import 'organizer_matches_view.dart';
import 'organizer_overview.dart';

enum ParticipantFilter {
  all('Visi'),
  notArrived('Neatvyko'),
  unpaid('Nesumokėjo'),
  withoutDivision('Be diviziono'),
  notPlayed('Dar nežaidė'),
  injured('Traumuoti');

  const ParticipantFilter(this.label);
  final String label;

  List<Map<String, dynamic>> of(
    OrganizerOverview overview,
    List<Map<String, dynamic>> participants,
    Set<String> injuredIds,
  ) =>
      switch (this) {
        all => participants,
        notArrived => [
            for (final p in participants)
              if (p['is_checked_in'] != true) p,
          ],
        unpaid => overview.unpaid,
        withoutDivision => overview.withoutDivision,
        notPlayed => overview.notPlayed,
        injured => [
            for (final p in participants)
              if (p['is_injured'] == true ||
                  injuredIds.contains(p['user_id'].toString()))
                p,
          ],
      };
}

/// Pulto langas „Dalyviai“.
class OrganizerParticipantsView extends StatefulWidget {
  const OrganizerParticipantsView({
    super.key,
    required this.overview,
    required this.participants,
    required this.matches,
    required this.divisions,
    required this.injuredIds,
    required this.hasFee,
    required this.closed,
    required this.filter,
    required this.onFilter,
    required this.onAction,
    required this.onRemindPayment,
    required this.onDivisions,
    this.initialDivision,
    this.helper = false,
  });

  final OrganizerOverview overview;
  final List<Map<String, dynamic>> participants;
  final List<Map<String, dynamic>> matches;
  final List<String> divisions;

  /// Profilyje pažymėję traumą.
  final Set<String> injuredIds;
  final bool hasFee;
  final bool closed;
  final ParticipantFilter filter;
  final ValueChanged<ParticipantFilter> onFilter;
  final void Function(String action, Map<String, dynamic> participant) onAction;
  final ValueChanged<List<Map<String, dynamic>>> onRemindPayment;
  final VoidCallback onDivisions;
  final String? initialDivision;

  /// Padėjėjas sąrašą tik peržiūri, mokėjimų nemato.
  final bool helper;

  @override
  State<OrganizerParticipantsView> createState() =>
      _OrganizerParticipantsViewState();
}

class _OrganizerParticipantsViewState extends State<OrganizerParticipantsView> {
  String _query = '';
  late String? _division = widget.initialDivision;

  static String _name(Map p) => p['team_name']?.toString() ?? 'Dalyvis';

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final lists = {
      for (final f in ParticipantFilter.values)
        f: f.of(widget.overview, widget.participants, widget.injuredIds),
    };
    final played = <String, int>{};
    final total = <String, int>{};
    for (final m in widget.matches) {
      if (isByeMatch(m)) continue;
      for (final id in [m['player1_id'], m['player2_id']]) {
        if (id == null) continue;
        total.update('$id', (n) => n + 1, ifAbsent: () => 1);
        if (m['status'] == 'completed') {
          played.update('$id', (n) => n + 1, ifAbsent: () => 1);
        }
      }
    }
    final division =
        widget.divisions.length > 1 && widget.divisions.contains(_division)
            ? _division
            : null;
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final x in lists[widget.filter]!)
        if ((division == null || x['division'] == division) &&
            _name(x).toLowerCase().contains(query))
          x,
    ]..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));

    final header = [
      OrganizerSearchField(
        hint: 'Ieškoti dalyvio',
        onChanged: (v) => setState(() => _query = v),
      ),
      OrganizerFilterChips<ParticipantFilter>(
        values: [
          for (final f in ParticipantFilter.values)
            if (f == widget.filter ||
                f == ParticipantFilter.all ||
                lists[f]!.isNotEmpty)
              if (!widget.helper || f != ParticipantFilter.unpaid)
                (f, f.label, lists[f]!.length),
        ],
        selected: widget.filter,
        onSelected: widget.onFilter,
      ),
      if (widget.divisions.length > 1)
        OrganizerDropdown(
          all: 'Visi divizionai',
          values: {for (final d in widget.divisions) d: d},
          selected: division,
          onChanged: (v) => setState(() => _division = v),
        ),
      if (widget.filter == ParticipantFilter.unpaid && shown.length > 1)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => widget.onRemindPayment(shown),
            icon: const Icon(LucideIcons.bell, size: 16),
            label: Text('Priminti apie mokestį visiems: ${shown.length}'),
          ),
        ),
      if (!widget.helper &&
          widget.filter == ParticipantFilter.withoutDivision &&
          lists[ParticipantFilter.withoutDivision]!.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: widget.onDivisions,
            icon: const Icon(LucideIcons.userCheck, size: 16),
            label: const Text('Parinkti divizionus'),
          ),
        ),
      if (shown.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Text(
            widget.participants.isEmpty
                ? 'Dalyvių dar nėra.'
                : 'Tokių dalyvių nėra.',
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
      itemBuilder: (_, i) {
        if (i < header.length) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: header[i],
          );
        }
        final x = shown[i - header.length];
        final id = x['user_id'].toString();
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _row(p, x, played[id] ?? 0, total[id] ?? 0),
        );
      },
    );
  }

  Widget _row(
    QortPalette p,
    Map<String, dynamic> x,
    int played,
    int total,
  ) {
    const amber = Color(0xFFD97706);
    final readOnly = widget.closed || widget.helper;
    final injured = x['is_injured'] == true ||
        widget.injuredIds.contains(x['user_id'].toString());
    final online = x['payment_status'] == 'paid_online';
    final paid = !widget.helper && (online || isPaidToOrganizer(x));
    final unpaid = !widget.helper && widget.hasFee && isUnpaidParticipant(x);
    final arrived = x['is_checked_in'] == true;
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: p.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _name(x),
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        [
                          if (widget.divisions.length > 1)
                            x['division']?.toString() ?? 'Be diviziono',
                          total == 0
                              ? 'Mačų dar nėra'
                              : 'Sužaista $played iš $total',
                          if (paid)
                            online ? 'Sumokėjo internetu' : 'Sumokėjo',
                          if (unpaid) 'Nesumokėjo',
                          if (injured) 'Trauma',
                        ].join(' · '),
                        style: TextStyle(
                          color: injured
                              ? const Color(0xFFDC2626)
                              : unpaid
                                  ? amber
                                  : p.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!readOnly) _menu(p, x, paid: paid, online: online),
              ],
            ),
            if (!readOnly)
              Wrap(
                spacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: () => widget.onAction('toggle_checkin', x),
                    icon: Icon(
                      arrived ? LucideIcons.checkCircle2 : LucideIcons.circle,
                      size: 16,
                    ),
                    label: Text(arrived ? 'Atvyko' : 'Žymėti, kad atvyko'),
                    style: TextButton.styleFrom(
                      foregroundColor: arrived ? p.success : p.primary,
                    ),
                  ),
                  if (unpaid)
                    TextButton(
                      onPressed: () => widget.onAction('toggle_payment', x),
                      child: const Text('Gauta grynais'),
                    ),
                  if (unpaid)
                    TextButton(
                      onPressed: () => widget.onRemindPayment([x]),
                      child: const Text('Priminti'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _menu(
    QortPalette p,
    Map<String, dynamic> x, {
    required bool paid,
    required bool online,
  }) {
    PopupMenuItem<String> item(String value, String text) => PopupMenuItem(
          value: value,
          child: Text(text, style: TextStyle(color: p.textPrimary)),
        );
    return PopupMenuButton<String>(
      icon: Icon(LucideIcons.moreVertical, color: p.textSecondary),
      color: p.surface,
      onSelected: (action) => widget.onAction(action, x),
      itemBuilder: (_) => [
        if (!online)
          item(
            'toggle_payment',
            paid ? 'Atšaukti mokėjimą' : 'Sumokėjo grynais',
          ),
        item('replace', 'Pakeisti kitu žaidėju'),
        x['is_injured'] == true
            ? item('undo_wo', 'Atšaukti traumą')
            : item('wo', 'Pažymėti traumą (pergalės varžovams)'),
        if (widget.matches.isEmpty) item('delete', 'Pašalinti iš turnyro'),
      ],
    );
  }
}
