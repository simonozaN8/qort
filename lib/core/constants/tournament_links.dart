/// Viešos turnyro nuorodos — keisti domain vienoje vietoje.
class TournamentLinks {
  TournamentLinks._();

  static const String baseUrl = 'https://app.qort.lt';

  static String tournamentUrl(String tournamentId) =>
      '$baseUrl/tournament/$tournamentId';

  /// Privataus renginio nuoroda yra ir pakvietimas (žr. EventLinkService).
  static String eventUrl(String eventId) => '$baseUrl/event/$eventId';
}
