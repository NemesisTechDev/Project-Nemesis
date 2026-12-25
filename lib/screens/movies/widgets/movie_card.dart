import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../services/jellyfin_services/media_service.dart';
import '../../../widgets/common/pressable.dart';
import '../../../services/cache/nemesis_image_cache.dart';

class MovieCard extends StatelessWidget {
  final dynamic item;
  final VoidCallback? onTap;

  const MovieCard({
    super.key,
    required this.item,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final id = (item["Id"] ?? "").toString();

    // A TMDB-only filmography credit (see
    // CastCrewDetailScreen._tmdbFilmography — no matching Jellyfin
    // item, so no server id to build an image URL from) carries its
    // own already-complete TMDB poster URL instead. Every other
    // caller's item has a real "Id" and never sets "ImageUrl", so
    // this only changes behavior for that one case.
    final overrideImageUrl = item["ImageUrl"] as String?;
    final imageUrl = (id.isEmpty &&
            overrideImageUrl != null &&
            overrideImageUrl.isNotEmpty)
        ? overrideImageUrl
        : MediaService.getImageUrl(id, maxWidth: 300);

    final ratio =
        (item["PrimaryImageAspectRatio"] as num?)
            ?.toDouble() ??
            (2 / 3);

    return Pressable(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Hero(
        // Id-less TMDB credits have nothing unique to key off besides
        // their own name — two different id-less credits sharing an
        // exact title is rare enough not to worry about here, and a
        // shared/duplicate Hero tag only risks a mistimed transition,
        // not a crash.
        tag: "poster_${id.isNotEmpty ? id : item["Name"]}",
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: AspectRatio(
            aspectRatio: ratio,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CachedNetworkImage(
                  cacheManager: NemesisImageCache.instance,
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                  // Card is ~130 logical px wide in every row that uses it.
                  // Capping the decode target keeps posters sharp on retina
                  // screens while avoiding decoding a full oversized bitmap
                  // per card, which is the main cause of slide/scroll jank.
                  memCacheWidth: 260,
                  fadeInDuration:
                  const Duration(milliseconds: 250),
                  placeholder: (_, __) => Container(
                    color: const Color(0xff252525),
                  ),
                  errorWidget: (_, __, ___) => Container(
                    color: const Color(0xff252525),
                    child: const Center(
                      child: Icon(
                        Icons.movie_creation_outlined,
                        color: Colors.white38,
                        size: 42,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}