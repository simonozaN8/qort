/// Centralizuota vietinio (LT) ir UTC laiko konversija Supabase timestamptz laukams.
class DateTimeUtils {
  DateTimeUtils._();

  /// LT laiką paverčia UTC ISO string DB rašymui.
  /// Naudoti VISADA prieš siunčiant į Supabase timestamptz lauką (su laiku).
  static String toIsoUtc(DateTime localDt) {
    return localDt.toUtc().toIso8601String();
  }

  /// DB ISO string paverčia LT DateTime rodymui.
  static DateTime fromIso(String iso) {
    return DateTime.parse(iso).toLocal();
  }

  /// Kalendorinė data be timezone: `YYYY-MM-DD` (etapai, deadline dienos).
  /// NENAUDOK `toIsoUtc` datoms be laiko — LT 14d 00:00 → UTC 13d 21:00.
  static String toDateOnly(DateTime localDate) {
    final y = localDate.year.toString().padLeft(4, '0');
    final m = localDate.month.toString().padLeft(2, '0');
    final d = localDate.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Skaito `YYYY-MM-DD` arba ISO timestamp → vietinė kalendorinė diena.
  static DateTime? parseDateOnly(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    try {
      // Gryna data: 2026-06-14
      final dateOnly = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
      if (dateOnly != null) {
        return DateTime(
          int.parse(dateOnly.group(1)!),
          int.parse(dateOnly.group(2)!),
          int.parse(dateOnly.group(3)!),
        );
      }
      // Senas ISO (galbūt UTC) — imam VIETINĘ kalendorinę dieną
      final dt = DateTime.parse(s).toLocal();
      return DateTime(dt.year, dt.month, dt.day);
    } catch (_) {
      return null;
    }
  }

  /// Rodymui: `yyyy-MM-dd` iš bet kokio saugoto formato.
  static String formatDateOnly(dynamic raw, {String fallback = '—'}) {
    final d = parseDateOnly(raw);
    if (d == null) return fallback;
    return toDateOnly(d);
  }
}
