import 'package:flutter/material.dart';

import '../../core/services/tournament_helper_service.dart';
import 'user_permission_screen.dart';

/// Organizatorius skiria turnyro padėjėjus.
class TournamentHelpersScreen extends StatelessWidget {
  const TournamentHelpersScreen({super.key, required this.tournamentId});

  final String tournamentId;

  @override
  Widget build(BuildContext context) => UserPermissionScreen(
        title: 'Padėjėjai',
        intro: 'Padėjėjai įveda rezultatus, skiria mačų laikus, sprendžia '
            'ginčus ir primena apie mačus. Mokėjimų, dalyvių ir etapų jie '
            'nekeičia, turnyro neužbaigia.',
        allowedKey: 'is_helper',
        load: (query) => TournamentHelperService.list(
          tournamentId,
          query: query,
        ),
        setAllowed: (userId, allowed) =>
            TournamentHelperService.setHelper(tournamentId, userId, allowed),
        emptyText: 'Padėjėjų dar nėra. Suraskite vartotoją ir įjunkite '
            'jungiklį: jis gaus pranešimą.',
        revokeTitle: 'Pašalinti padėjėją?',
        revokeText: (name) =>
            '$name nebegalės vesti šio turnyro rezultatų ir laikų. Jau '
            'įvesti rezultatai lieka.',
        revokeAction: 'Pašalinti',
      );
}
