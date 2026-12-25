import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../shared/nemesis_bottom_sheet.dart';
import 'playlist_picker_sheet.dart';
import '../../services/cache/nemesis_image_cache.dart';

const _gold = Color(0xffD4AF37);

/// Compact "hold to select" sheet shown on long-press of any song row in
/// the app (Music tab, search, favorites, playlists, downloads). Just the
/// two actions someone reaches for on a hold — Play Now and Add to
/// Playlist — with everything else (queue, download, go to album/artist,
/// remove from playlist) staying on the row's existing three-dot menu.
///
/// [onPlayNow] is left to the caller since "play now" means something
/// slightly different per screen — a plain library song builds a
/// standalone MediaItem via PlaybackService.playLibraryItem, while a
/// downloaded song needs DownloadManager's local-file MediaItem instead.
void showSongQuickActionsSheet(
  BuildContext context,
  Map song, {
  required VoidCallback onPlayNow,
}) {
  // Same chrome as the video player's Info sheet (see
  // showNemesisBottomSheet's doc comment) — rounded top corners, drag
  // handle, drag up/down to resize, tap-outside/back-gesture/drag-down
  // to close. Small fractions since this sheet only ever holds two
  // rows (Play Now, Add to Playlist).
  showNemesisBottomSheet<void>(
    context,
    initialChildSize: 0.32,
    minChildSize: 0.2,
    maxChildSize: 0.6,
    builder: (sheetContext, scrollController) => _SongQuickActionsSheet(
      song: song,
      onPlayNow: onPlayNow,
      scrollController: scrollController,
    ),
  );
}

class _SongQuickActionsSheet extends StatelessWidget {
  const _SongQuickActionsSheet({
    required this.song,
    required this.onPlayNow,
    this.scrollController,
  });

  final Map song;
  final VoidCallback onPlayNow;
  final ScrollController? scrollController;

  String get _songId => song["Id"].toString();

  String get _songName => song["Name"]?.toString() ?? "";

  @override
  Widget build(BuildContext context) {
    return ListView(
        controller: scrollController,
        children: [
          const NemesisSheetDragHandle(topMargin: 10, bottomMargin: 8),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: CachedNetworkImage(
                    cacheManager: NemesisImageCache.instance,
                    imageUrl: MediaService.getMusicImage(_songId, size: 100),
                    width: 46,
                    height: 46,
                    fit: BoxFit.cover,
                    memCacheWidth:
                    (46 * MediaQuery.devicePixelRatioOf(context)).round(),
                    memCacheHeight:
                    (46 * MediaQuery.devicePixelRatioOf(context)).round(),
                    placeholder: (_, __) => Container(
                      width: 46,
                      height: 46,
                      color: const Color(0xff2a2a2a),
                    ),
                    errorWidget: (_, __, ___) => Container(
                      width: 46,
                      height: 46,
                      color: const Color(0xff2a2a2a),
                      child: const Icon(
                        Icons.music_note,
                        color: Colors.white24,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _songName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const Divider(color: Colors.white12, height: 1),

          ListTile(
            leading: const Icon(Icons.play_circle_fill, color: _gold),
            title: const Text(
              "Play Now",
              style: TextStyle(color: Colors.white),
            ),
            onTap: () {
              Navigator.pop(context);
              onPlayNow();
            },
          ),

          ListTile(
            leading: const Icon(Icons.playlist_add, color: Colors.white70),
            title: const Text(
              "Add to Playlist",
              style: TextStyle(color: Colors.white),
            ),
            onTap: () {
              // Same "resolve the root nav context before popping" pattern
              // as the three-dot sheet — reusing `context` after pop()
              // risks looking up an ancestor on an about-to-be-deactivated
              // element.
              final rootNavContext =
                  Navigator.of(context, rootNavigator: true).context;
              Navigator.pop(context);
              showPlaylistPickerSheet(rootNavContext, song);
            },
          ),

          const SizedBox(height: 8),
        ],
      );
  }
}
