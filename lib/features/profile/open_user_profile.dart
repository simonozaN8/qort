import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'user_profile_screen.dart';

/// Atidaro kito vartotojo profilį. Jei [userId] == aš — nieko nedaro.
Future<void> openUserProfile(BuildContext context, String? userId) async {
  if (userId == null || userId.isEmpty) return;

  final myId = Supabase.instance.client.auth.currentUser?.id;
  if (myId != null && myId == userId) return;

  if (!context.mounted) return;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => UserProfileScreen(userId: userId),
    ),
  );
}
