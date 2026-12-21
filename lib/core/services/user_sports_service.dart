import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// XP / RP skiriami tik serveryje. Klientas tik praneša apie įvykį —
/// serveris pats patikrina, kam ir kiek priklauso (žr. migraciją
/// `20261221000002_server_side_points.sql`).
class UserSportsService {
  static SupabaseClient get _client => Supabase.instance.client;

  /// XP už paties vartotojo veiksmą ([actionCode] iš `xp_rules`),
  /// susietą su konkrečiu objektu ([referenceId]: skelbimas, lobby, įrašas).
  /// Serveris skiria XP 1 kartą vienam objektui ir taiko dienos limitą.
  /// Grąžina skirtą XP (0 — jei nepriklauso arba jau gauta).
  static Future<int> claimActionXp(String actionCode, String referenceId) async {
    try {
      final result = await _client.rpc('claim_action_xp', params: {
        'p_action_code': actionCode,
        'p_reference_id': referenceId,
      });
      return (result as num?)?.toInt() ?? 0;
    } catch (e) {
      debugPrint('RPC claim_action_xp ($actionCode) nepavyko: $e');
      return 0;
    }
  }

  /// XP abiem pusėms, kai prisijungiama prie atviro skelbimo.
  /// Grąžina prisijungusiam skirtą XP.
  static Future<int> claimOpenMatchJoinXp(String noticeId) async {
    try {
      final result = await _client.rpc('claim_open_match_join_xp', params: {
        'p_notice_id': noticeId,
      });
      return (result as num?)?.toInt() ?? 0;
    } catch (e) {
      debugPrint('RPC claim_open_match_join_xp nepavyko: $e');
      return 0;
    }
  }
}
