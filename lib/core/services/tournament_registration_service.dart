import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/tournament_format_utils.dart';
import '../../features/teams/team_model.dart';

/// Rezultatas iš `register_for_tournament` RPC.
class TournamentRegistrationResult {
  final bool success;
  final String? errorCode;
  final String? errorMessage;
  final bool needsPayment;
  final num? entryFee;
  final String? tournamentName;
  final String? participantId;
  final String? paymentStatus;
  final Map<String, dynamic> raw;

  const TournamentRegistrationResult({
    required this.success,
    this.errorCode,
    this.errorMessage,
    this.needsPayment = false,
    this.entryFee,
    this.tournamentName,
    this.participantId,
    this.paymentStatus,
    this.raw = const {},
  });

  factory TournamentRegistrationResult.fromRpc(dynamic result) {
    final map = result is Map
        ? Map<String, dynamic>.from(result)
        : <String, dynamic>{};
    final success = map['success'] == true;
    final code = map['error']?.toString();
    return TournamentRegistrationResult(
      success: success,
      errorCode: code,
      errorMessage: success ? null : messageForError(code, map),
      needsPayment: map['needs_payment'] == true,
      entryFee: map['entry_fee'] as num?,
      tournamentName: map['tournament_name']?.toString(),
      participantId: map['participant_id']?.toString(),
      paymentStatus: map['payment_status']?.toString(),
      raw: map,
    );
  }

  static String messageForError(String? error, Map<String, dynamic> data) {
    switch (error) {
      case 'already_registered':
        return 'Jau esi užsiregistravęs šiame turnyre';
      case 'team_already_registered':
        return 'Ši komanda jau užregistruota';
      case 'not_team_member':
        return 'Nesi šios komandos narys';
      case 'tournament_full':
        return 'Turnyras pilnas (${data['current']}/${data['max']})';
      case 'deadline_passed':
        return 'Registracija baigėsi';
      case 'registration_closed':
        return 'Registracija uždaryta (status: ${data['status']})';
      case 'event_not_approved':
        return 'Renginys dar nepatvirtintas';
      case 'level_too_low':
        return 'Tavo lygis per žemas '
            '(${data['user_level']}, reikia bent ${data['required_min']})';
      case 'level_too_high':
        return 'Tavo lygis per aukštas '
            '(${data['user_level']}, maks ${data['required_max']})';
      case 'rp_too_low':
        return 'Nepakanka RP '
            '(${data['user_rp']}, reikia bent ${data['required_min']})';
      case 'sport_not_registered':
        return 'Nesi užregistravęs šio sporto (${data['sport']}) profilyje';
      case 'not_authenticated':
        return 'Reikia prisijungti';
      case 'tournament_not_found':
        return 'Turnyras nerastas';
      default:
        return 'Klaida: ${error ?? 'unknown'}';
    }
  }
}

/// Registracija į turnyrą per SECURITY DEFINER RPC (atominė + validacija).
class TournamentRegistrationService {
  TournamentRegistrationService._();

  static int countOccupiedSlots(
    List<dynamic> participants,
    Map<String, dynamic> tournament,
  ) {
    if (!TournamentFormatUtils.requiresTeamRegistration(tournament)) {
      return participants.length;
    }
    final teams = <String>{};
    var solo = 0;
    for (final p in participants) {
      final tid = p['team_id']?.toString();
      if (tid != null && tid.isNotEmpty) {
        teams.add(tid);
      } else {
        solo++;
      }
    }
    return teams.length + solo;
  }

  static bool isUserRegistered(
    String userId,
    List<dynamic> participants,
  ) {
    return participants.any((p) => p['user_id']?.toString() == userId);
  }

  static Future<List<Team>> fetchEligibleTeams({
    required String userId,
    required Map<String, dynamic> tournament,
  }) async {
    final client = Supabase.instance.client;
    final minRoster = TournamentFormatUtils.minRosterSize(tournament);

    final rows = await client
        .from('team_members')
        .select('role, teams(*)')
        .eq('user_id', userId);

    final teamIds = <String>[];
    final teams = <Team>[];

    for (final row in rows as List) {
      final teamMap = row['teams'];
      if (teamMap is! Map) continue;
      final team = Team.fromJson(Map<String, dynamic>.from(teamMap));

      if (!TournamentFormatUtils.teamMatchesTournament(
        _TeamAdapter(team),
        tournament,
      )) {
        continue;
      }

      teamIds.add(team.id);
      teams.add(team);
    }

    if (teamIds.isEmpty) return [];

    final memberRows = await client
        .from('team_members')
        .select('team_id')
        .inFilter('team_id', teamIds);
    final counts = <String, int>{};
    for (final row in memberRows as List) {
      final tid = row['team_id'].toString();
      counts[tid] = (counts[tid] ?? 0) + 1;
    }

    return teams
        .map((t) {
          final c = counts[t.id] ?? 0;
          return Team(
            id: t.id,
            name: t.name,
            sport: t.sport,
            creatorId: t.creatorId,
            level: t.level,
            description: t.description,
            logoUrl: t.logoUrl,
            createdAt: t.createdAt,
            format: t.format,
            playersOnCourt: t.playersOnCourt,
            maxTeamSize: t.maxTeamSize,
            city: t.city,
            memberCount: c,
          );
        })
        .where((t) => t.memberCount >= minRoster)
        .toList();
  }

  static Future<TournamentRegistrationResult> registerTeam({
    required String tournamentId,
    required String userId,
    required Team team,
    required List<dynamic> currentParticipants,
    required Map<String, dynamic> tournament,
    String? division,
  }) async {
    // Greitos client-side patikros (RPC vis tiek validuoja)
    final maxP =
        int.tryParse(tournament['max_participants']?.toString() ?? '') ?? 16;
    final occupied = countOccupiedSlots(currentParticipants, tournament);
    if (occupied >= maxP) {
      return const TournamentRegistrationResult(
        success: false,
        errorCode: 'tournament_full',
        errorMessage: 'Turnyras pilnas!',
      );
    }
    if (currentParticipants.any((p) => p['team_id']?.toString() == team.id)) {
      return const TournamentRegistrationResult(
        success: false,
        errorCode: 'team_already_registered',
        errorMessage: 'Ši komanda jau užregistruota.',
      );
    }
    final minRoster = TournamentFormatUtils.minRosterSize(tournament);
    if (team.memberCount < minRoster) {
      return TournamentRegistrationResult(
        success: false,
        errorCode: 'roster_too_small',
        errorMessage: 'Komandoje turi būti bent $minRoster nariai.',
      );
    }

    final client = Supabase.instance.client;
    final membership = await client
        .from('team_members')
        .select('role')
        .eq('team_id', team.id)
        .eq('user_id', userId)
        .maybeSingle();
    if (membership == null) {
      return const TournamentRegistrationResult(
        success: false,
        errorCode: 'not_team_member',
        errorMessage: 'Nesi šios komandos narys.',
      );
    }

    try {
      final result = await client.rpc(
        'register_for_tournament',
        params: {
          'p_tournament_id': tournamentId,
          'p_team_name': team.name,
          'p_division': division,
          'p_team_id': team.id,
        },
      );
      return TournamentRegistrationResult.fromRpc(result);
    } catch (e) {
      return TournamentRegistrationResult(
        success: false,
        errorCode: 'rpc_failed',
        errorMessage: 'Nepavyko užsiregistruoti: $e',
      );
    }
  }

  static Future<TournamentRegistrationResult> registerIndividual({
    required String tournamentId,
    required String userId,
    required String displayName,
    required List<dynamic> currentParticipants,
    required Map<String, dynamic> tournament,
    String? division,
  }) async {
    final maxP =
        int.tryParse(tournament['max_participants']?.toString() ?? '') ?? 16;
    if (countOccupiedSlots(currentParticipants, tournament) >= maxP) {
      return const TournamentRegistrationResult(
        success: false,
        errorCode: 'tournament_full',
        errorMessage: 'Turnyras pilnas!',
      );
    }
    if (isUserRegistered(userId, currentParticipants)) {
      return const TournamentRegistrationResult(
        success: false,
        errorCode: 'already_registered',
        errorMessage: 'Jau užsiregistravote.',
      );
    }

    try {
      final result = await Supabase.instance.client.rpc(
        'register_for_tournament',
        params: {
          'p_tournament_id': tournamentId,
          'p_team_name': displayName,
          'p_division': division,
        },
      );
      return TournamentRegistrationResult.fromRpc(result);
    } catch (e) {
      return TournamentRegistrationResult(
        success: false,
        errorCode: 'rpc_failed',
        errorMessage: 'Nepavyko užsiregistruoti: $e',
      );
    }
  }

  static Future<TournamentRegistrationResult> markPaymentAsPaid({
    required String participantId,
    String paymentMethod = 'cash',
  }) async {
    try {
      final result = await Supabase.instance.client.rpc(
        'mark_payment_as_paid',
        params: {
          'p_participant_id': participantId,
          'p_payment_method': paymentMethod,
        },
      );
      return TournamentRegistrationResult.fromRpc(result);
    } catch (e) {
      return TournamentRegistrationResult(
        success: false,
        errorCode: 'rpc_failed',
        errorMessage: 'Nepavyko pažymėti mokėjimo: $e',
      );
    }
  }
}

class _TeamAdapter implements TeamLike {
  final Team _t;
  _TeamAdapter(this._t);
  @override
  String get id => _t.id;
  @override
  String get name => _t.name;
  @override
  String get sport => _t.sport;
  @override
  String? get format => _t.format;
  @override
  int get memberCount => _t.memberCount;
  @override
  String get creatorId => _t.creatorId;
}
