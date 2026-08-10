import 'dart:math' show max;

/// Etapų rodymo / saugojimo tvarka: šaltiniai pirma, tada target'ai.
class TournamentStageOrder {
  TournamentStageOrder._();

  /// 0 = grupės/RR, 1 = paguoda, 2 = atkrintamosios/finalas.
  static int formatRank(Map<String, dynamic> stage) {
    final hay =
        '${stage['format'] ?? ''} ${stage['name'] ?? ''}'.toLowerCase();
    if (hay.contains('grup') ||
        hay.contains('round robin') ||
        hay.contains('swiss') ||
        hay.contains('kvalifik') ||
        hay.contains('ladder')) {
      return 0;
    }
    if (hay.contains('paguod') || hay.contains('consolation')) {
      return 1;
    }
    if (hay.contains('atkrint') ||
        hay.contains('elimination') ||
        hay.contains('final') ||
        hay.contains('playoff')) {
      return 2;
    }
    return 3;
  }

  /// Rikiuoja: topological depth (kas feed'ina — pirma), tada formatRank.
  static List<Map<String, dynamic>> sortedForDisplay(List<dynamic> stages) {
    final list = stages
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    if (list.length <= 1) return list;

    int depthOf(String id, [Set<String>? visiting]) {
      visiting ??= <String>{};
      if (!visiting.add(id)) return 0;
      var maxD = 0;
      for (final s in list) {
        final sid = s['id']?.toString();
        if (sid == null) continue;
        if (s['advance_to']?.toString() == id ||
            s['drop_to']?.toString() == id) {
          maxD = max(maxD, depthOf(sid, visiting) + 1);
        }
      }
      visiting.remove(id);
      return maxD;
    }

    list.sort((a, b) {
      final da = depthOf(a['id']?.toString() ?? '');
      final db = depthOf(b['id']?.toString() ?? '');
      if (da != db) return da.compareTo(db);
      final fa = formatRank(a);
      final fb = formatRank(b);
      if (fa != fb) return fa.compareTo(fb);
      return (a['name']?.toString() ?? '')
          .compareTo(b['name']?.toString() ?? '');
    });
    return list;
  }
}
