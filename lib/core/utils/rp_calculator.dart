/// Dinaminis turnyro RP pool ir juostų paskirstymas.
class RpCalculator {
  RpCalculator._();

  /// Rekomenduojamas RP pool pagal dalyvių skaičių.
  static int recommendedPool(int participantCount) {
    final n = participantCount < 2 ? 2 : participantCount;
    return n * 10;
  }

  /// Juostų procentai pagal vietą (0.0–1.0 nuo pool).
  static double percentForPlace(int place) {
    if (place <= 0) return 0.001;
    if (place == 1) return 0.25;
    if (place == 2) return 0.15;
    if (place <= 4) return 0.08;
    if (place <= 8) return 0.04;
    if (place <= 16) return 0.02;
    if (place <= 32) return 0.01;
    if (place <= 64) return 0.005;
    if (place <= 128) return 0.0025;
    return 0.001;
  }

  /// RP suma pagal vietą ir pool (min. 1).
  static int rpForPlace(int place, int pool) {
    if (pool <= 0) return 1;
    final rp = (pool * percentForPlace(place)).round();
    return rp < 1 ? 1 : rp;
  }

  /// Paskirstyti RP visiems dalyviams.
  /// [participants] — sąrašas su `final_place` ir `user_id`.
  static Map<String, int> distributeRp({
    required List<Map<String, dynamic>> participants,
    required int pool,
  }) {
    final result = <String, int>{};

    for (final p in participants) {
      final place = p['final_place'] is int
          ? p['final_place'] as int
          : int.tryParse(p['final_place']?.toString() ?? '') ?? 0;
      final userId = p['user_id']?.toString();
      if (userId == null || userId.isEmpty) continue;

      if (place > 0) {
        result[userId] = rpForPlace(place, pool);
      } else {
        result[userId] = 1;
      }
    }

    return result;
  }

  /// Preview juostos UI lentelėi.
  static List<Map<String, dynamic>> previewTable({
    required int participantCount,
    required int pool,
  }) {
    final bands = <(int, int)>[
      (1, 1),
      (2, 2),
      (3, 4),
      (5, 8),
      (9, 16),
      (17, 32),
      (33, 64),
      (65, 128),
    ];

    final rows = <Map<String, dynamic>>[];
    for (final band in bands) {
      final from = band.$1;
      final to = band.$2;
      if (from > participantCount) break;

      final effectiveTo = to > participantCount ? participantCount : to;
      final rp = rpForPlace(from, pool);
      final label = from == effectiveTo
          ? '$from vieta'
          : '$from–$effectiveTo vieta';

      rows.add({
        'label': label,
        'rp': rp,
        'percent': '${(percentForPlace(from) * 100).toStringAsFixed(1)}%',
      });
    }

    return rows;
  }

  /// Pool saugojimui: 0 = dinaminis (skaičiuojama pagal realų dalyvių sk.).
  static int resolvePool({
    required int storedRpValue,
    required int participantCount,
  }) {
    if (storedRpValue > 0) return storedRpValue;
    return recommendedPool(participantCount);
  }
}
