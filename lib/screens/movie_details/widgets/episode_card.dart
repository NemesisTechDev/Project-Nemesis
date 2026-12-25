import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../services/jellyfin_services/media_service.dart';
import '../../../services/download_manager.dart';
import '../../../widgets/common/download_button.dart';
import '../../../widgets/common/watched_badge.dart';
import '../../../widgets/common/pressable.dart';
import '../../../services/cache/nemesis_image_cache.dart';

class EpisodeCard extends StatelessWidget {
  final dynamic episode;
  final VoidCallback? onTap;

  const EpisodeCard({
    super.key,
    required this.episode,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final id = episode["Id"] ?? "";
    final name = episode["Name"] ?? "";
    final overview = episode["Overview"] ?? "";
    final number = episode["IndexNumber"]?.toString() ?? "";
    final runtime = MediaService.formatRuntime(
      episode["RunTimeTicks"],
    );
    final played = episode["UserData"]?["Played"] == true;

    return Pressable(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          vertical: 10,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            /// Thumbnail
            Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: CachedNetworkImage(
                    cacheManager: NemesisImageCache.instance,
                    imageUrl:
                    MediaService.getEpisodeThumbUrl(id),
                    width: 140,
                    height: 80,
                    fit: BoxFit.cover,
                    // Thumbnail is a fixed 140x80 on screen — cap the
                    // decoded bitmap to roughly that (at 2x for retina)
                    // instead of decoding the full source image, which
                    // is a real cost when episode lists scroll.
                    memCacheWidth: 280,
                    memCacheHeight: 160,
                    placeholder: (_, __) => Container(
                      width: 140,
                      height: 80,
                      color: const Color(0xff252525),
                    ),
                    errorWidget: (_, __, ___) => Container(
                      width: 140,
                      height: 80,
                      color: const Color(0xff252525),
                      child: const Icon(
                        Icons.movie_creation_outlined,
                        color: Colors.white38,
                      ),
                    ),
                  ),
                ),

                if (played)
                  const Positioned(
                    top: 4,
                    right: 4,
                    child: WatchedBadge(),
                  ),
              ],
            ),

            const SizedBox(width: 14),

            Expanded(
              child: Column(
                crossAxisAlignment:
                CrossAxisAlignment.start,
                children: [
                  Text(
                    number.isEmpty
                        ? name
                        : "Episode $number • $name",
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),

                  const SizedBox(height: 6),

                  if (runtime.isNotEmpty)
                    Text(
                      runtime,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),

                  const SizedBox(height: 8),

                  Text(
                    overview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),

            /// Download
            SizedBox(
              height: 80,
              child: Center(
                child: DownloadButton(
                  item: Map<String, dynamic>.from(episode),
                  kind: DownloadKind.episode,
                  color: Colors.white70,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}