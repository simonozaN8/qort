import 'package:supabase_flutter/supabase_flutter.dart';

/// Teisė organizuoti turnyrus. Suteikia ir atima tik super adminas; serveris
/// be jos neleidžia kurti renginių ir turnyrų.
class OrganizerPermissionService {
  OrganizerPermissionService._();

  static SupabaseClient get _client => Supabase.instance.client;

  /// Ar prisijungęs vartotojas gali kurti renginius.
  static Future<bool> canOrganize() async =>
      await _client.rpc('qort_caller_can_organize') == true;

  /// Super adminui: be [query] — turintys teisę, su [query] — paieškos rezultatai.
  static Future<List<Map<String, dynamic>>> list({String? query}) async {
    final res = await _client.rpc(
      'list_organizer_candidates',
      params: {'p_query': query},
    );
    return List<Map<String, dynamic>>.from(res as List);
  }

  static Future<void> setAllowed(String userId, bool allowed) =>
      _client.rpc('set_organizer_permission', params: {
        'p_user_id': userId,
        'p_allowed': allowed,
      });

  /// Paskelbia savo renginį. Grąžina naują būseną: `approved` arba `pending`
  /// (anksčiau atmestą renginį vėl peržiūri administratorius).
  static Future<String> publishEvent(String eventId) async {
    final res = await _client.rpc(
      'publish_event',
      params: {'p_event_id': eventId},
    );
    return res.toString();
  }
}
