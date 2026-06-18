import 'package:supabase_flutter/supabase_flutter.dart';

/// Blitz lobby CRUD — kūrėjas moka už talpą, dalyviams nemokama.
class BlitzService {
  BlitzService._();

  static final _client = Supabase.instance.client;
  static const maxLobbyDuration = Duration(days: 3);

  /// Aktyvūs lobby (ne pasibaigę, atviri ar vykstantys).
  static Future<List<Map<String, dynamic>>> loadActiveLobbies({
    String? sport,
  }) async {
    var query = _client
        .from('blitz_lobbies')
        .select(
          '*, host_profile:profiles!host_id(nickname, photo_url), '
          'blitz_participants(count)',
        )
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .inFilter('status', ['open', 'in_progress']);

    if (sport != null && sport.isNotEmpty && sport != 'VISI') {
      query = query.eq('sport', sport);
    }

    final data = await query.order('created_at', ascending: false);
    return (data as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  /// Sukuria lobby — iš karto, be draft/approval.
  static Future<Map<String, dynamic>> createLobby({
    required String sport,
    required String format,
    required int maxParticipants,
    required int matchesToWin,
    required Duration validFor,
    String? name,
    String? teamSize,
  }) async {
    final hostId = _client.auth.currentUser?.id;
    if (hostId == null) {
      throw Exception('Neprisijungta');
    }

    final tier = await _fetchPricingTier(maxParticipants);
    final priceEur = (tier?['price_eur'] as num?)?.toDouble() ?? 0;
    final tierId = tier?['id']?.toString();

    final joinCode = _generateJoinCode();
    final duration =
        validFor > maxLobbyDuration ? maxLobbyDuration : validFor;
    final expiresAt = DateTime.now().toUtc().add(duration);
    final paymentStatus = priceEur > 0 ? 'unpaid' : 'free';

    final data = <String, dynamic>{
      'host_id': hostId,
      'sport': sport,
      'format': format,
      'max_teams': maxParticipants,
      'matches_to_win': matchesToWin,
      'join_code': joinCode,
      'expires_at': expiresAt.toIso8601String(),
      'status': priceEur > 0 ? 'pending_payment' : 'open',
      if (tierId != null) 'pricing_tier_id': tierId,
      'price_paid_eur': priceEur,
      'payment_status': paymentStatus,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (teamSize != null && teamSize.trim().isNotEmpty)
        'team_size': teamSize.trim(),
    };

    if (priceEur > 0) {
      data['payment_code'] = _generatePaymentCode(hostId);
    }

    final result = await _client
        .from('blitz_lobbies')
        .insert(data)
        .select()
        .single();

    return Map<String, dynamic>.from(result as Map);
  }

  /// Prisijungia prie lobby pagal join kodą.
  static Future<Map<String, dynamic>> joinLobby(String joinCode) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Neprisijungta');
    }

    final normalized = joinCode.trim().toUpperCase();
    final lobbyRow = await _client
        .from('blitz_lobbies')
        .select()
        .eq('join_code', normalized)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .maybeSingle();

    if (lobbyRow == null) {
      throw Exception('Lobby nerasta arba pasibaigė');
    }

    final lobby = Map<String, dynamic>.from(lobbyRow as Map);

    if (lobby['status'] == 'pending_payment') {
      throw Exception('Lobby dar neapmokėtas');
    }

    final lobbyId = lobby['id'].toString();

    final existing = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', lobbyId)
        .eq('user_id', userId)
        .maybeSingle();

    if (existing != null) {
      return lobby;
    }

    final participants = await _client
        .from('blitz_participants')
        .select('id')
        .eq('lobby_id', lobbyId);

    final currentCount = (participants as List).length;
    final maxAllowed = lobby['max_teams'] as int? ?? 999;

    if (currentCount >= maxAllowed) {
      throw Exception('Lobby pilnas');
    }

    final profile = await _client
        .from('profiles')
        .select('blitz_points')
        .eq('id', userId)
        .maybeSingle();

    final bpSnapshot = (profile?['blitz_points'] as num?)?.toInt() ?? 0;

    await _client.from('blitz_participants').insert({
      'lobby_id': lobbyId,
      'user_id': userId,
      'bp_snapshot': bpSnapshot,
    });

    return lobby;
  }

  /// Pažymi lobby apmokėtu (super admin / webhook).
  static Future<void> markLobbyPaid(String lobbyId) async {
    await _client.from('blitz_lobbies').update({
      'payment_status': 'paid',
      'paid_at': DateTime.now().toUtc().toIso8601String(),
      'paid_by': _client.auth.currentUser?.id,
      'status': 'open',
    }).eq('id', lobbyId);
  }

  /// Aktyvūs kainų tier'ai (admin UI).
  static Future<List<Map<String, dynamic>>> loadPricingTiers() async {
    final data = await _client
        .from('blitz_pricing_tiers')
        .select()
        .eq('is_active', true)
        .order('display_order');

    return (data as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  /// Kaina pagal tier sąrašą (be RPC) — UI preview.
  static double calculatePrice(
    List<Map<String, dynamic>> tiers,
    int participantCount,
  ) {
    for (final tier in tiers) {
      final min = (tier['min_participants'] as num?)?.toInt() ?? 0;
      final max = (tier['max_participants'] as num?)?.toInt();
      if (participantCount >= min && (max == null || participantCount <= max)) {
        return (tier['price_eur'] as num?)?.toDouble() ?? 0;
      }
    }
    return 0;
  }

  static Future<Map<String, dynamic>?> _fetchPricingTier(int count) async {
    final result = await _client.rpc(
      'get_blitz_pricing_tier',
      params: {'participant_count': count},
    );

    if (result == null) return null;
    if (result is List) {
      if (result.isEmpty) return null;
      return Map<String, dynamic>.from(result.first as Map);
    }
    if (result is Map) {
      return Map<String, dynamic>.from(result);
    }
    return null;
  }

  static String _generateJoinCode() {
    final random = DateTime.now().millisecondsSinceEpoch.toString();
    return random.substring(random.length - 6).toUpperCase();
  }

  static String _generatePaymentCode(String userId) {
    final year = DateTime.now().year;
    final userShort = userId.replaceAll('-', '').length >= 4
        ? userId.replaceAll('-', '').substring(0, 4).toUpperCase()
        : userId.toUpperCase();
    final random = (DateTime.now().millisecondsSinceEpoch % 9999)
        .toString()
        .padLeft(4, '0');
    return 'BLITZ-$year-$userShort-$random';
  }
}
