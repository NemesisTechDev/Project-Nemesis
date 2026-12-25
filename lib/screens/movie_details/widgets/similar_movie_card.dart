import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../services/jellyfin_services/media_service.dart';
import '../../../widgets/common/pressable.dart';
import '../../../services/cache/nemesis_image_cache.dart';

class SimilarMovieCard extends StatelessWidget {
  final dynamic item;
  final VoidCallback? onTap;

  const SimilarMovieCard({
    super.key,
    required this.item,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final id = item["Id"] ?? "";

    return Pressable(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Hero(
        tag: "poster_$id",
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: CachedNetworkImage(
            cacheManager: NemesisImageCache.instance,
            imageUrl: MediaService.getImageUrl(
              id,
              maxWidth: 400,
            ),
            width: 170,
            height: 255,
            fit: BoxFit.cover,
            // Card is 170px wide on screen — decoding the full 700px
            // source per poster (previously) was several times more
            // pixels than ever get displayed, and was a major source
            // of jank when sliding this row.
            memCacheWidth: 340,
            memCacheHeight: 510,
            fadeInDuration: const Duration(
              milliseconds: 250,
            ),
            placeholder: (_, __) => Container(
              width: 170,
              height: 255,
              color: const Color(0xff252525),
            ),
            errorWidget: (_, __, ___) => Container(
              width: 170,
              height: 255,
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
        ),
      ),
    );
  }
}