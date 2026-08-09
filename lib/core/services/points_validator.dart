import 'package:supabase_flutter/supabase_flutter.dart';

/// Tikrina ar `profiles.xp` / `blitz_points` sutampa su `points_ledger` sumomis.
class PointsValidator {
  PointsValidator._();

  static final _client = Supabase.instance.client;

  /// Grąžina `{ xp_db, xp_ledger, xp_match, bp_db, bp_ledger, bp_match }`.
  static Future<Map<String, dynamic>> validate(String userId) async {
    final profile = await _client
        .from('profiles')
        .select('xp, blitz_points')
        .eq('id', userId)
        .single();

    final dbXp = (profile['xp'] as num?)?.toInt() ?? 0;
    final dbBp = (profile['blitz_points'] as num?)?.toInt() ?? 0;

    final xpLedger = await _client
        .from('points_ledger')
        .select('amount')
        .eq('user_id', userId)
        .eq('point_type', 'xp');

    final bpLedger = await _client
        .from('points_ledger')
        .select('amount')
        .eq('user_id', userId)
        .eq('point_type', 'bp');

    final xpSum = (xpLedger as List).fold<int>(
      0,
      (sum, r) => sum + ((r['amount'] as num?)?.toInt() ?? 0),
    );
    final bpSum = (bpLedger as List).fold<int>(
      0,
      (sum, r) => sum + ((r['amount'] as num?)?.toInt() ?? 0),
    );

    final result = {
      'xp_db': dbXp,
      'xp_ledger': xpSum,
      'xp_match': dbXp == xpSum,
      'bp_db': dbBp,
      'bp_ledger': bpSum,
      'bp_match': dbBp == bpSum,
    };

    // ignore: avoid_print
    print('[PointsValidator] $result');
    return result;
  }
}
