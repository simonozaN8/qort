import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import 'push_bridge_stub.dart' if (dart.library.html) 'push_bridge_web.dart'
    as bridge;

/// Ar šis įrenginys gauna pranešimus į telefoną.
enum PushState {
  /// Naršyklė nepalaiko.
  unsupported,

  /// iPhone: pirma QORT reikia įdėti į pradžios ekraną.
  install,

  /// Vartotojas uždraudė naršyklėje.
  denied,
  off,
  on,
}

class PushClient {
  PushClient._();

  static Future<PushState> state() async {
    try {
      return PushState.values.asNameMap()[await bridge.state()] ??
          PushState.unsupported;
    } catch (e) {
      debugPrint('push state: $e');
      return PushState.unsupported;
    }
  }

  /// Kviesti iškart paspaudus mygtuką: kitaip iPhone leidimo neparodys.
  static Future<PushState> enable() async {
    final sub = await bridge.subscribe('${SupabaseConfig.url}/functions/v1/send-push');
    if (sub != null) await _save(sub);
    return state();
  }

  /// Prenumerata priskiriama dabar prisijungusiam vartotojui.
  static Future<void> sync() async {
    try {
      final sub = await bridge.subscription();
      if (sub != null) await _save(sub);
    } catch (e) {
      debugPrint('push sync: $e');
    }
  }

  /// Atsijungus šis įrenginys ankstesnio vartotojo pranešimų nebegauna.
  static Future<void> disable() async {
    try {
      final sub = await bridge.subscription();
      if (sub == null) return;
      await Supabase.instance.client.rpc('delete_push_subscription',
          params: {'p_endpoint': sub['endpoint']});
      await bridge.unsubscribe();
    } catch (e) {
      debugPrint('push disable: $e');
    }
  }

  static Future<void> _save(Map<String, dynamic> sub) async {
    final keys = sub['keys'] as Map;
    await Supabase.instance.client.rpc('save_push_subscription', params: {
      'p_endpoint': sub['endpoint'],
      'p_p256dh': keys['p256dh'],
      'p_auth': keys['auth'],
    });
  }
}
