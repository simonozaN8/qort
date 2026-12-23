import 'package:flutter/material.dart';

import '../../core/services/organizer_permission_service.dart';
import 'user_permission_screen.dart';

/// Super adminas suteikia ir atima teisę organizuoti turnyrus.
class OrganizerPermissionsScreen extends StatelessWidget {
  const OrganizerPermissionsScreen({super.key});

  @override
  Widget build(BuildContext context) => UserPermissionScreen(
        title: 'Organizatoriai',
        allowedKey: 'can_organize',
        load: (query) => OrganizerPermissionService.list(query: query),
        setAllowed: OrganizerPermissionService.setAllowed,
        emptyText: 'Teisės organizuoti dar niekam nesuteikta. '
            'Suraskite vartotoją ir įjunkite jungiklį.',
        revokeTitle: 'Atimti teisę?',
        revokeText: (name) => '$name nebegalės kurti ir redaguoti renginių. '
            'Jau vykstančius turnyrus galės užbaigti.',
        revokeAction: 'Atimti',
      );
}
