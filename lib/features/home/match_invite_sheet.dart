import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/services/match_proposal_service.dart';
import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../../core/utils/datetime_utils.dart';
import '../../core/utils/match_deadline.dart';

typedef SendInvites = Future<InviteResult> Function({
  required List<String> matchIds,
  required DateTime when,
  required String location,
});

/// Vienas laikas ir aikštelė vienam ar keliems varžovams.
class MatchInviteSheet extends StatefulWidget {
  const MatchInviteSheet({
    super.key,
    required this.matches,
    this.send = MatchProposalService.send,
  });

  /// `id`, `opponent_name`, `tournament_name`, `deadline` ir, jei kvietimas
  /// jau išsiųstas, `waiting_since` (pasiūlytas laikas). Perkeliant suderintą
  /// mačą — dar `current_time` ir `current_location`.
  final List<Map<String, dynamic>> matches;
  final SendInvites send;

  static Future<void> show(
    BuildContext context, {
    required List<Map<String, dynamic>> matches,
    required VoidCallback onSent,
    SendInvites send = MatchProposalService.send,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await showModalBottomSheet<InviteResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.qortPalette.surface,
      builder: (_) => MatchInviteSheet(matches: matches, send: send),
    );
    if (result == null) return;
    messenger.showSnackBar(SnackBar(content: Text(result.message)));
    onSent();
  }

  @override
  State<MatchInviteSheet> createState() => _MatchInviteSheetState();
}

class _MatchInviteSheetState extends State<MatchInviteSheet> {
  late final Set<String> _selected = {
    if (widget.matches.length == 1) widget.matches.single['id'].toString(),
  };
  late final _location = TextEditingController(
    text: widget.matches.length == 1
        ? widget.matches.single['current_location']?.toString()
        : null,
  );

  /// Perkeliamo mačo sutartas laikas.
  late final String? _current = widget.matches.length == 1
      ? widget.matches.single['current_time']?.toString()
      : null;
  DateTime? _date;
  TimeOfDay? _time;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _location.dispose();
    super.dispose();
  }

  List<String> get _free => [
        for (final m in widget.matches)
          if (m['waiting_since'] == null) m['id'].toString(),
      ];

  DateTime? get _when => _date == null || _time == null
      ? null
      : DateTime(
          _date!.year, _date!.month, _date!.day, _time!.hour, _time!.minute);

  /// Vėliausias pasirinktų mačų terminas, bet ne ankstesnis nei šiandien.
  DateTime _lastDate(DateTime today) {
    final far = today.add(const Duration(days: 90));
    final picked =
        widget.matches.where((m) => _selected.contains(m['id'].toString()));
    final ends = [
      for (final m in picked.isEmpty ? widget.matches : picked)
        if (m['deadline'] case final DateTime d when !d.isBefore(today)) d
        else far,
    ];
    return ends.reduce((a, b) => a.isAfter(b) ? a : b);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final last = _lastDate(today);
    final initial = _date ?? today.add(const Duration(days: 1));
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(last) ? last : initial,
      firstDate: today,
      lastDate: last,
      builder: (context, child) =>
          Theme(data: QortTheme.pickerTheme(context), child: child!),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time ?? const TimeOfDay(hour: 18, minute: 0),
      builder: (context, child) => Theme(
        data: QortTheme.pickerTheme(context),
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
      ),
    );
    if (picked != null) setState(() => _time = picked);
  }

  Future<void> _submit() async {
    final when = _when;
    final location = _location.text.trim();
    final error = _selected.isEmpty
        ? 'Pažymėkite bent vieną varžovą.'
        : when == null
            ? 'Pasirinkite dieną ir laiką.'
            : !when.isAfter(DateTime.now())
                ? 'Pasirinkite laiką ateityje.'
                : location.isEmpty
                    ? 'Nurodykite aikštelę.'
                    : null;
    setState(() => _error = error);
    if (error != null) return;
    setState(() => _busy = true);
    try {
      final result = await widget.send(
        matchIds: _selected.toList(),
        when: when!,
        location: location,
      );
      if (!mounted) return;
      if (result.sent > 0) {
        Navigator.pop(context, result);
        return;
      }
      setState(() => _error = result.message);
    } catch (e) {
      if (mounted) setState(() => _error = MatchProposalService.errorText(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    final secondary = TextStyle(color: p.textSecondary, height: 1.4);
    final many = widget.matches.length > 1;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _current == null ? 'Kviesti žaisti' : 'Perkelti mačą',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (_free.length > 1)
                TextButton(
                  onPressed: () => setState(() {
                    final all = _free.every(_selected.contains);
                    all ? _selected.clear() : _selected.addAll(_free);
                  }),
                  child: Text(_free.every(_selected.contains)
                      ? 'Nužymėti visus'
                      : 'Pažymėti visus'),
                ),
            ],
          ),
          if (many)
            Text(
              'Laiką gauna pirmas priėmęs varžovas, kitiems kvietimas '
              'atšaukiamas.',
              style: secondary,
            ),
          if (_current != null)
            Text(
              'Kol nesutikta, galioja sutartas laikas: '
              '${DateFormat('MM-dd HH:mm').format(DateTimeUtils.fromIso(_current))}.',
              style: secondary,
            ),
          const SizedBox(height: 8),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [for (final m in widget.matches) _opponent(m)],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _picker(
                  LucideIcons.calendar,
                  _date == null
                      ? 'Diena'
                      : DateFormat('yyyy-MM-dd').format(_date!),
                  _pickDate,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _picker(
                  LucideIcons.clock,
                  _time == null
                      ? 'Laikas'
                      : '${'${_time!.hour}'.padLeft(2, '0')}:'
                          '${'${_time!.minute}'.padLeft(2, '0')}',
                  _pickTime,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _location,
            maxLength: 120,
            style: TextStyle(color: p.textPrimary),
            decoration: const InputDecoration(
              labelText: 'Aikštelė',
              hintText: 'Pvz., SEB arena, 3 kortas',
              counterText: '',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
          const SizedBox(height: 14),
          FilledButton(
            onPressed: _busy ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: Text(_busy
                ? 'Siunčiama…'
                : 'Siųsti kvietimą${_selected.length > 1 ? ' (${_selected.length})' : ''}'),
          ),
        ],
      ),
    );
  }

  Widget _opponent(Map<String, dynamic> m) {
    final p = context.qortPalette;
    final id = m['id'].toString();
    final deadline = m['deadline'] as DateTime?;
    final waiting = m['waiting_since'] as String?;
    final tooLate = _date != null &&
        deadline != null &&
        !deadline.isBefore(DateTime.now().subtract(const Duration(days: 1))) &&
        _date!.isAfter(deadline);
    final details = [
      ?m['tournament_name']?.toString(),
      if (deadline != null) deadlineLabel(deadline),
      if (waiting != null)
        'Laukiama atsakymo: '
            '${DateFormat('MM-dd HH:mm').format(DateTimeUtils.fromIso(waiting))}',
    ].join(' · ');
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: _selected.contains(id),
      onChanged: (on) => setState(
          () => on == true ? _selected.add(id) : _selected.remove(id)),
      title: Text(
        m['opponent_name']?.toString() ?? 'Varžovas',
        style: TextStyle(color: p.textPrimary),
      ),
      subtitle: details.isEmpty
          ? null
          : Text(
              details,
              style: TextStyle(
                color: tooLate ? Colors.redAccent : p.textSecondary,
                fontSize: 12,
              ),
            ),
    );
  }

  Widget _picker(IconData icon, String label, VoidCallback onPressed) =>
      OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: context.qortPalette.textPrimary,
          minimumSize: const Size.fromHeight(48),
        ),
      );
}
