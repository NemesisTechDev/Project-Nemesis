import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../utils/app_fonts.dart';
import '../../../services/cache/nemesis_image_cache.dart';
import '../../../widgets/common/blurred_backdrop_image.dart';

const Color _pageBg = Color(0xff111111);

/// Landscape-only header for the cast/crew detail screen.
///
/// Portrait keeps BackdropHeader's bottom-left poster+title layout —
/// there's no equivalent "big cast" of info (runtime, genres, a logo)
/// to fill that space with here, so in landscape it's redone as a
/// simple centered portrait: the person's photo, their name beneath
/// it, sitting over the same heavily-blurred full-bleed backdrop
/// treatment [LandscapeBackdropBackground] uses on the movie/series
/// detail screen's landscape layout, rather than the sharp backdrop +
/// gradient BackdropHeader paints.
class CastCrewLandscapeHeader extends StatelessWidget {
  final String backdropUrl;
  final String photoUrl;
  final String name;
  final double expandedHeight;
  final VoidCallback onBack;

  const CastCrewLandscapeHeader({
    super.key,
    required this.backdropUrl,
    required this.photoUrl,
    required this.name,
    required this.expandedHeight,
    required this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;

    return SliverPersistentHeader(
      pinned: true,
      delegate: _CastCrewLandscapeHeaderDelegate(
        backdropUrl: backdropUrl,
        photoUrl: photoUrl,
        name: name,
        onBack: onBack,
        topPadding: topPadding,
        expandedHeight: expandedHeight,
      ),
    );
  }
}

class _CastCrewLandscapeHeaderDelegate extends SliverPersistentHeaderDelegate {
  final String backdropUrl;
  final String photoUrl;
  final String name;
  final VoidCallback onBack;
  final double topPadding;
  final double expandedHeight;

  _CastCrewLandscapeHeaderDelegate({
    required this.backdropUrl,
    required this.photoUrl,
    required this.name,
    required this.onBack,
    required this.topPadding,
    required this.expandedHeight,
  });

  double get _collapsedHeight => topPadding + 56;

  @override
  double get minExtent => _collapsedHeight;

  @override
  double get maxExtent => expandedHeight;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final range = (maxExtent - minExtent).clamp(1.0, double.infinity);
    final t = (shrinkOffset / range).clamp(0.0, 1.0);

    // Photo diameter shrinks a little as it heads toward the collapsed
    // bar, same "everything eases out together" feel BackdropHeader's
    // poster/title block has on the movie screen.
    final photoSize = 96.0 - (t * 24.0);

    return SizedBox(
      height: expandedHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // SCROLL/TRANSITION STUTTER FIX: same issue and same fix as
          // CenteredLandscapeHeader (see that file's doc comment on its
          // own RepaintBoundary for the full explanation) — this sigma-32
          // blur shared an unprotected repaint region with the
          // photo/name block's Opacity below, which animates every frame
          // this header collapses, forcing the blur to be redone from
          // scratch on every scroll frame and on every page-transition
          // frame that first mounts it.
          RepaintBoundary(
            child: Stack(
              fit: StackFit.expand,
              children: [
                /// Heavily blurred backdrop — same full-bleed treatment
                /// as the movie/series landscape split layout's
                /// background, scaled up slightly so the blur never
                /// reveals the plain page background at the image's own
                /// edges.
                // Blurred once (see BlurredBackdropImage) rather than by
                // a live sigma-32 ImageFilter redone every frame.
                Transform.scale(
                  scale: 1.15,
                  child: BlurredBackdropImage(
                    url: backdropUrl,
                    placeholder: Container(color: _pageBg),
                  ),
                ),

                /// Dark scrim so the centered photo/name stay legible
                /// over the blurred art regardless of how bright it is.
                Container(color: Colors.black.withValues(alpha: .55)),

                /// Smooth fade into the page at the bottom, same as
                /// BackdropHeader, so the header blends into the
                /// scrolled content below rather than ending on a hard
                /// edge.
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.0, 0.5, 0.8, 1.0],
                      colors: [
                        Colors.transparent,
                        Colors.transparent,
                        Color(0xAA111111),
                        Color(0xff111111),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          /// Centered photo + name — fades out on the way to
          /// collapsed, same as BackdropHeader's info block.
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.only(top: topPadding),
              child: Opacity(
                opacity: (1 - t).clamp(0.0, 1.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: photoSize,
                      height: photoSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withOpacity(.25),
                          width: 2,
                        ),
                      ),
                      child: ClipOval(
                        child: CachedNetworkImage(
                          cacheManager: NemesisImageCache.instance,
                          imageUrl: photoUrl,
                          fit: BoxFit.cover,
                          fadeInDuration: const Duration(milliseconds: 200),
                          placeholder: (_, __) => Container(
                            color: const Color(0xff2A2A2A),
                            child: const Icon(
                              Icons.person,
                              color: Colors.white38,
                              size: 40,
                            ),
                          ),
                          errorWidget: (_, __, ___) => Container(
                            color: const Color(0xff2A2A2A),
                            child: const Icon(
                              Icons.person,
                              color: Colors.white38,
                              size: 40,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 40),
                      child: Text(
                        name,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.dosis(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          /// Back button — fixed position, always visible, matching
          /// BackdropHeader's placement/style exactly.
          Positioned(
            top: topPadding + 6,
            left: 18,
            child: CircleAvatar(
              radius: 22,
              backgroundColor: Colors.black45,
              child: IconButton(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _CastCrewLandscapeHeaderDelegate oldDelegate) {
    return oldDelegate.backdropUrl != backdropUrl ||
        oldDelegate.photoUrl != photoUrl ||
        oldDelegate.name != name ||
        oldDelegate.topPadding != topPadding ||
        oldDelegate.expandedHeight != expandedHeight;
  }
}
