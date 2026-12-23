import 'datetime_utils.dart';

/// Paskutinė diena, kai mačą galima sužaisti: etapo pabaiga, o jei ji
/// nenurodyta — turnyro. Atitinka serverio `qort_match_deadline`.
DateTime? matchDeadline(
  Map match, {
  required dynamic stages,
  dynamic tournamentEnd,
}) {
  final list = stages is List ? stages : [?stages];
  final own = list.whereType<Map>().where((s) =>
      s['id'] == match['stage'] ||
      // Piramidės iššūkiai etapo id neturi.
      (match['stage'] == 'ladder' &&
          RegExp('Ladder|Piramidė').hasMatch('${s['format']}')));
  return DateTimeUtils.parseDateOnly(own.firstOrNull?['end_date']) ??
      DateTimeUtils.parseDateOnly(tournamentEnd);
}

/// „Sužaisti iki 12-30“ arba „Terminas baigėsi 12-30“.
String deadlineLabel(DateTime deadline, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final date = DateTimeUtils.toDateOnly(deadline).substring(5);
  final late = DateTime(today.year, today.month, today.day).isAfter(deadline);
  return late ? 'Terminas baigėsi $date' : 'Sužaisti iki $date';
}
