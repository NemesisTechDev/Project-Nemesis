import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../../services/cache/nemesis_image_cache.dart';

class PlaylistCollage extends StatelessWidget {
  final List songs;
  final double size;

  const PlaylistCollage({
    super.key,
    required this.songs,
    this.size = 160,
  });

  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: const Color(0xff252525),
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Icon(
          Icons.queue_music,
          color: Colors.white30,
          size: 60,
        ),
      );
    }

    // Pick up to 4 *distinct* covers, scanning the whole track list rather
    // than just the first 4 — playlists are often sorted so consecutive
    // tracks share an album, which made the collage render as 1-2 solid
    // blocks instead of a proper 2x2 mix of art.
    final seen = <String>{};
    final images = <dynamic>[];
    for (final song in songs) {
      final key = (song["AlbumId"] ?? song["Id"]).toString();
      if (seen.add(key)) {
        images.add(song);
        if (images.length == 4) break;
      }
    }

    final cellCount = images.length;

    // Each cell renders at roughly size/2, so request art sized for
    // that instead of a flat 300px regardless of the collage's actual
    // (often much smaller) on-screen size.
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cellPx = ((size / 2) * dpr).round();

    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: SizedBox(
        width: size,
        height: size,
        child: GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          itemCount: 4,
          gridDelegate:
          const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 2,
            mainAxisSpacing: 2,
            childAspectRatio: 1,
          ),
          itemBuilder: (_, index) {
            final song = images[index % cellCount];
            return CachedNetworkImage(
              cacheManager: NemesisImageCache.instance,
              imageUrl: MediaService.getMusicImage(
                song["Id"],
                size: cellPx,
              ),
              fit: BoxFit.cover,
              memCacheWidth: cellPx,
              memCacheHeight: cellPx,
              fadeInDuration: const Duration(milliseconds: 200),
              placeholder: (_, __) => Container(
                color: const Color(0xff2A2A2A),
              ),
              errorWidget: (_, __, ___) {
                return Container(
                  color: const Color(0xff2A2A2A),
                );
              },
            );
          },
        ),
      ),
    );
  }
}