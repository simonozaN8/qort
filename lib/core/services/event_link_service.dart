import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

enum EventLinkKind { event, tournament }

typedef EventLink = ({EventLinkKind kind, String id});

/// Nuorodos `/event/<id>` ir `/tournament/<id>`, su kuriomis atidaryta
/// programėlė. Privataus renginio `/event/` nuoroda yra ir pakvietimas.
class EventLinkService {
  EventLinkService._();

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  static bool _consumed = false;

  static EventLink? parse(Uri uri) {
    final s = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    if (s.length != 2 || !_uuid.hasMatch(s[1])) return null;
    return switch (s[0]) {
      'event' => (kind: EventLinkKind.event, id: s[1]),
      'tournament' => (kind: EventLinkKind.tournament, id: s[1]),
      _ => null,
    };
  }

  /// Pradinė nuoroda — grąžinama tik kartą per programėlės paleidimą.
  static EventLink? takeInitial() {
    if (!kIsWeb || _consumed) return null;
    _consumed = true;
    return parse(Uri.base);
  }

  /// Renginys, kurį vartotojas gali matyti; `null` — nerastas ar nematomas.
  static Future<Map<String, dynamic>?> resolve(EventLink link) async {
    final client = Supabase.instance.client;
    String? eventId = link.id;
    if (link.kind == EventLinkKind.tournament) {
      // Turnyro nuoroda pakvietimo nesuteikia: turi būti matomas ir taip.
      final row = await client
          .from('tournaments')
          .select('event_id')
          .eq('id', link.id)
          .maybeSingle();
      eventId = row?['event_id']?.toString();
    } else {
      final visible = await client
          .rpc('open_event_link', params: {'p_event_id': link.id});
      if (visible != true) return null;
    }
    if (eventId == null) return null;
    return client.from('events').select().eq('id', eventId).maybeSingle();
  }
}
