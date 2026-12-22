import 'package:intl/intl.dart';

/// Mačų rezultatų patvirtinimo laikai. Terminą nustato ir rezultatą užskaito
/// serveris (`auto_complete_stale_matches`), čia — tik rodymui.
class MatchConstants {
  MatchConstants._();

  /// Turnyro etapo patvirtinimo laikas, jei nenurodytas kitas.
  static const int defaultConfirmMinutes = 60;

  /// Pasirenkami etapo patvirtinimo laikai (`confirm_minutes`).
  static const Map<int, String> confirmMinutesOptions = {
    15: '15 min.',
    30: '30 min.',
    60: '1 val.',
    180: '3 val.',
    720: '12 val.',
    1440: '24 val.',
    2880: '48 val.',
  };

  /// Draugiško mačo (be turnyro ir be Blitz lobby) patvirtinimo laikas.
  /// Turi sutapti su DB `qort_friendly_confirm_timeout()`.
  static const Duration friendlyScoreConfirmationTimeout = Duration(hours: 24);

  /// Ar mačas draugiškas (ne turnyro ir ne Blitz lobby).
  static bool isFriendlyMatch(Map<String, dynamic> match) {
    final tId = match['tournament_id']?.toString();
    final details = match['match_details'];
    final lobbyId = details is Map ? details['lobby_id'] : null;
    return (tId == null || tId.isEmpty) && lobbyId == null;
  }

  /// Iki kada varžovas gali patvirtinti ar apskųsti įvestą rezultatą.
  static DateTime? confirmUntil(Map<String, dynamic> match) {
    DateTime? parse(dynamic v) => DateTime.tryParse('${v ?? ''}')?.toLocal();
    final details = match['match_details'];
    final own = details is Map ? details : const {};
    return parse(own['confirm_until']) ??
        (parse(match['submitted_at']) ?? parse(own['score_entered_at']))?.add(
          isFriendlyMatch(match)
              ? friendlyScoreConfirmationTimeout
              : const Duration(minutes: defaultConfirmMinutes),
        );
  }

  /// Pvz. „iki 22:55“, kitą dieną — „iki 12-23 22:55“.
  static String confirmUntilLabel(Map<String, dynamic> match, {DateTime? now}) {
    final until = confirmUntil(match);
    if (until == null) return 'laiku';
    final today = now ?? DateTime.now();
    final sameDay = until.year == today.year &&
        until.month == today.month &&
        until.day == today.day;
    return 'iki ${DateFormat(sameDay ? 'HH:mm' : 'MM-dd HH:mm').format(until)}';
  }

  /// Ką žino varžovas prieš patvirtindamas.
  static String confirmNotice(Map<String, dynamic> match) =>
      'Patvirtinkite arba apskųskite ${confirmUntilLabel(match)}. '
      '${isFriendlyMatch(match) ? 'Vėliau rezultatas bus užskaitytas automatiškai.' : 'Vėliau rezultatas bus užskaitytas ir apskųsti nebegalėsite.'}';

  /// Ką žino rezultatą įvedęs žaidėjas.
  static String waitingNotice(Map<String, dynamic> match) =>
      'Varžovas gavo pranešimą. Jei nepatvirtins ${confirmUntilLabel(match)}, '
      'rezultatas bus užskaitytas automatiškai.';

  /// Po šio intervalo nuo scheduled_time pending mačas tampa active.
  static const Duration matchActivationGracePeriod = Duration(minutes: 15);
}
