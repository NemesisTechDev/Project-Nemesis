import 'package:flutter/material.dart';

import '../../services/profile_avatar_service.dart';

/// The picture inside a profile circle. Put it as the child of an
/// already-clipped circular container:
///
///  - chose an avatar -> that avatar
///  - otherwise       -> [fallback] (the profile image from the server, or the
///                       plain person icon)
class ProfileAvatarBody extends StatelessWidget {
  const ProfileAvatarBody({super.key, required this.fallback});

  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final service = ProfileAvatarService.instance;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final preset = service.preset;
        if (preset != null) {
          return SizedBox.expand(child: preset.build());
        }
        return fallback;
      },
    );
  }
}
