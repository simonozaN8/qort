import 'package:supabase_flutter/supabase_flutter.dart';

/// Partnerių kodų validacija organizatoriaus 49€ mokesčiui.
class PartnerCodeService {
  PartnerCodeService._();

  static final _client = Supabase.instance.client;

  /// Validuoja kodą — grąžina [partner_codes] įrašą arba null.
  static Future<Map<String, dynamic>?> validateCode(String code) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.isEmpty) return null;

    final result = await _client
        .from('partner_codes')
        .select()
        .eq('code', normalized)
        .eq('is_active', true)
        .maybeSingle();

    if (result == null) return null;
    return Map<String, dynamic>.from(result as Map);
  }

  /// Pažymi kodą kaip panaudotą (vienkartinis).
  static Future<void> markUsed(String code) async {
    await _client.rpc(
      'increment_partner_code_usage',
      params: {'code_arg': code.trim().toUpperCase()},
    );
  }
}
