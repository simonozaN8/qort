/// Vartotojo vardo formatavimas: „Vardas P.“ / „Vardas Pavardė“.
class DisplayNames {
  DisplayNames._();

  /// Kortelėms / sąrašams: „Simonas Z.“
  static String formatShort({
    String? firstName,
    String? lastName,
    String? nickname,
    String fallback = 'Anonimas',
  }) {
    final first = (firstName ?? '').trim();
    final last = (lastName ?? '').trim();
    final nick = (nickname ?? '').trim();

    if (first.isNotEmpty) {
      if (last.isNotEmpty) {
        return '$first ${last[0].toUpperCase()}.';
      }
      return first;
    }
    if (nick.isNotEmpty) return nick;
    return fallback;
  }

  /// Profiliui: „Simonas Zairys“
  static String formatFull({
    String? firstName,
    String? lastName,
    String? nickname,
    String fallback = 'Anonimas',
  }) {
    final first = (firstName ?? '').trim();
    final last = (lastName ?? '').trim();
    final nick = (nickname ?? '').trim();

    if (first.isNotEmpty) {
      if (last.isNotEmpty) return '$first $last';
      return first;
    }
    if (nick.isNotEmpty) return nick;
    return fallback;
  }

  /// Iš profiles / embed map (laukai: name, surname, nickname).
  static String shortFromMap(
    Map<String, dynamic>? profile, {
    String fallback = 'Anonimas',
  }) {
    if (profile == null) return fallback;
    return formatShort(
      firstName: profile['name']?.toString() ??
          profile['first_name']?.toString(),
      lastName: profile['surname']?.toString() ??
          profile['last_name']?.toString(),
      nickname: profile['nickname']?.toString(),
      fallback: fallback,
    );
  }

  static String fullFromMap(
    Map<String, dynamic>? profile, {
    String fallback = 'Anonimas',
  }) {
    if (profile == null) return fallback;
    return formatFull(
      firstName: profile['name']?.toString() ??
          profile['first_name']?.toString(),
      lastName: profile['surname']?.toString() ??
          profile['last_name']?.toString(),
      nickname: profile['nickname']?.toString(),
      fallback: fallback,
    );
  }
}
