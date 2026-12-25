import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../common/pressable.dart';
import '../../services/cache/nemesis_image_cache.dart';

class MusicRecommendationCard extends StatelessWidget {
  final Map media;
  final VoidCallback? onTap;

  const MusicRecommendationCard({
    super.key,
    required this.media,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {

    // This card renders at ~185x104 (16:9), so a 700px source image was
    // far larger than ever needed — right-sizing this cuts both the
    // download and decode cost substantially.
    final image = MediaService.getMusicImage(
      media["Id"],
      size: 370,
    );

    String subtitle = "";

    switch (media["Type"]) {

      case "MusicAlbum":
        subtitle = media["AlbumArtist"] ?? "";
        break;

      case "MusicArtist":
        subtitle = "Artist";
        break;

      case "Playlist":
        subtitle = "Playlist";
        break;
    }

    return Pressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        width: 185,
        child: Column(
          crossAxisAlignment:
          CrossAxisAlignment.start,
          children: [

            ClipRRect(
              borderRadius:
              BorderRadius.circular(18),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final dpr = MediaQuery.devicePixelRatioOf(context);
                    return CachedNetworkImage(
                      cacheManager: NemesisImageCache.instance,
                      imageUrl: image,
                      fit: BoxFit.cover,
                      memCacheWidth: constraints.maxWidth.isFinite
                          ? (constraints.maxWidth * dpr).round()
                          : null,
                      memCacheHeight: constraints.maxHeight.isFinite
                          ? (constraints.maxHeight * dpr).round()
                          : null,
                      fadeInDuration: const Duration(milliseconds: 250),
                      placeholder: (_, __) => Container(
                        color: const Color(0xff252525),
                      ),
                      errorWidget:
                          (_, __, ___) =>
                          Container(
                            color:
                            const Color(0xff252525),
                            child: const Center(
                              child: Icon(
                                Icons.music_note,
                                color:
                                Colors.white30,
                              ),
                            ),
                          ),
                    );
                  },
                ),
              ),
            ),

            const SizedBox(height: 10),

            Text(
              media["Name"] ?? "",
              maxLines: 1,
              overflow:
              TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight:
                FontWeight.w600,
              ),
            ),

            const SizedBox(height: 3),

            Text(
              subtitle,
              maxLines: 1,
              overflow:
              TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}