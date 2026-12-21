/// Mačų rezultatų patvirtinimo ir auto-complete laiko konstantos.
class MatchConstants {
  MatchConstants._();

  /// Kiek laiko varžovas turi patvirtinti turnyro mačo rezultatą prieš
  /// auto-complete.
  static const Duration scoreConfirmationTimeout = Duration(hours: 1);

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

  /// Patvirtinimo laikas konkrečiam mačui.
  static Duration confirmationTimeoutFor(Map<String, dynamic> match) =>
      isFriendlyMatch(match)
          ? friendlyScoreConfirmationTimeout
          : scoreConfirmationTimeout;

  /// UI tekstas konkrečiam mačui (pvz. „24 val.“).
  static String confirmationTimeoutLabelFor(Map<String, dynamic> match) =>
      _label(confirmationTimeoutFor(match));

  static String _label(Duration d) {
    if (d.inHours > 0) return '${d.inHours} val.';
    return '${d.inMinutes} min.';
  }

  /// Po šio intervalo nuo scheduled_time pending mačas tampa active.
  static const Duration matchActivationGracePeriod = Duration(minutes: 15);

  /// UI tekstas lietuviškai (pvz. „1 val.“).
  static String get confirmationTimeoutLabel =>
      _label(scoreConfirmationTimeout);

  /// Užbaigimo pastaba auto-patvirtinimui.
  static String get autoConfirmCompletionNote =>
      'Auto-confirmed (${scoreConfirmationTimeout.inHours}h)';

  /// Užbaigimo pastaba auto-patvirtinimui konkrečiam mačui.
  static String autoConfirmCompletionNoteFor(Map<String, dynamic> match) =>
      'Auto-confirmed (${confirmationTimeoutFor(match).inHours}h)';
}
