import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../common/pressable.dart';
import '../../services/cache/nemesis_image_cache.dart';

class PersonCard extends StatelessWidget {
  final Map person;
  final VoidCallback? onTap;

  const PersonCard({
    super.key,
    required this.person,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final image = MediaService.getPrimaryImage(person["Id"], size: 220);
    final role = (person["Role"] ?? "").toString();

    return Pressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(60),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipOval(
            child: SizedBox(
              width: 96,
              height: 96,
              child: CachedNetworkImage(
                cacheManager: NemesisImageCache.instance,
                imageUrl: image,
                fit: BoxFit.cover,
                // Avatar is a fixed 96x96 circle on screen.
                memCacheWidth: 200,
                memCacheHeight: 200,
                fadeInDuration: const Duration(milliseconds: 200),
                placeholder: (_, __) => Container(
                  color: const Color(0xff252525),
                ),
                errorWidget: (_, __, ___) => Container(
                  color: const Color(0xff252525),
                  child: const Icon(
                    Icons.person,
                    color: Colors.white38,
                    size: 40,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: 96,
            child: Text(
              person["Name"] ?? "",
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
          if (role.isNotEmpty)
            SizedBox(
              width: 96,
              child: Text(
                role,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white38,
                  fontSize: 11,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
