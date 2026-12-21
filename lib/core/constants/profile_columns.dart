import 'package:supabase_flutter/supabase_flutter.dart';

/// `profiles` stulpeliai, kuriuos klientas gali skaityti.
///
/// `email`, `contact_email`, `phone`, `birth_date` klientui neskaitomi
/// (migracija 20261222000007_hide_private_profile). Todėl `profiles`
/// užklausose nenaudoti `select()` / `select('*')` — tik šį sąrašą arba
/// konkrečius stulpelius. Pridėjus stulpelį DB, jį reikia GRANT'inti ir
/// įrašyti čia.
class ProfileColumns {
  ProfileColumns._();

  static const String publicSelect =
      'id, nickname, name, surname, photo_url, total_xp, q_coins, city, '
      'district, county, country, gender, height, dominant_side, created_at, '
      'location_preference, is_injured, is_on_vacation, availability, '
      'injury_end_date, vacation_end_date, rp, xp, blitz_points, '
      'shadow_rating, my_sports, win_streak, admin_limits, role, '
      'onboarding_complete, is_admin, is_super_admin, is_test_bot';

  /// Prisijungusio vartotojo pilnas profilis: vieši stulpeliai + jo paties
  /// privatūs laukai (per `get_my_private_profile`).
  static Future<Map<String, dynamic>> loadOwnFull(String userId) async {
    final client = Supabase.instance.client;
    final results = await Future.wait<dynamic>([
      client.from('profiles').select(publicSelect).eq('id', userId).single(),
      client.rpc('get_my_private_profile'),
    ]);
    final data = Map<String, dynamic>.from(results[0] as Map);
    final private = results[1];
    if (private is Map) {
      data.addAll(Map<String, dynamic>.from(private));
    }
    return data;
  }
}
