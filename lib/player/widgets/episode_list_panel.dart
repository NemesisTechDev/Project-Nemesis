import 'package:flutter/material.dart';

import '../player_manager.dart';
import '../models/media_item.dart';
import '../services/playback_queue.dart';
import '../../services/jellyfin_services/media_service.dart';
import '../../widgets/common/watched_badge.dart';
import '../../widgets/common/pressable.dart';
import '../../widgets/common/play_icon_overlay.dart';
import '../../widgets/common/artwork_image.dart';
import '../../casting/playback_coordinator.dart';

/// Right-side sliding panel listing the episodes in the current
/// playback queue (only relevant when playing a season/series). Tapping
/// an episode plays it immediately and closes the panel.
class EpisodeListPanel extends StatefulWidget {
  const EpisodeListPanel({super.key});

  @override
  State<EpisodeListPanel> createState() => _EpisodeListPanelState();
}

class _EpisodeListPanelState extends State<EpisodeListPanel> {
  static const _gold = Color(0xFFFFC107);

  List<dynamic> _seasons = [];
  String? _selectedSeasonId;
  String? _loadedForSeriesId;
  bool _loadingSeasons = false;
  bool _loadingEpisodes = false;

  Future<void> _ensureSeasonsLoaded(String seriesId, String? seasonId) async {
    if (_loadedForSeriesId == seriesId) return;

    _loadedForSeriesId = seriesId;

    setState(() {
      _loadingSeasons = true;
    });

    try {
      final seasons = await MediaService.getSeasons(seriesId);

      if (!mounted) return;

      setState(() {
        _seasons = seasons;
        _selectedSeasonId = seasonId ??
            (seasons.isNotEmpty ? seasons.first["Id"] as String? : null);
      });
    } finally {
      if (mounted) {
        setState(() {
          _loadingSeasons = false;
        });
      }
    }
  }

  // ROOT CAUSE (panel showing only 2-3 episodes, some twice, while casting):
  // a Play tap that is redirected to the TV only ever puts the single tapped
  // item into PlaybackQueue (PlaybackService.playItem), and repeated loads /
  // jumps can leave repeats behind. This panel just renders that queue, so
  // it showed whatever little the queue happened to hold. Once per season
  // the panel now compares the queue with the server's real episode list
  // and, if episodes are missing or duplicated, swaps in the full season.
  // Only a queue made purely of this season's episodes is touched — a
  // multi-season / series queue or another season being browsed is left
  // alone.
  String? _repairedKey;

  Future<void> _ensureFullSeasonQueue(MediaItem current) async {
    final seriesId = current.seriesId;
    final seasonId = current.seasonId;
    if (seriesId == null || seasonId == null || current.audioOnly) return;

    final key = '$seriesId:$seasonId';
    if (_repairedKey == key) return;
    _repairedKey = key;

    final queue = PlaybackQueue.instance;
    bool onlyThisSeason(List<MediaItem> items) =>
        items.every((i) => i.seasonId == seasonId);

    if (!onlyThisSeason(List<MediaItem>.from(queue.queueNotifier.value))) {
      return;
    }

    try {
      final episodes = await MediaService.getEpisodes(seriesId, seasonId);
      final full = MediaService.mediaItemsFromList(episodes);
      if (!mounted || full.isEmpty) return;

      // The queue may have changed while the request was in flight.
      final latest = List<MediaItem>.from(queue.queueNotifier.value);
      if (!onlyThisSeason(latest)) return;

      final ids = latest.map((e) => e.id).toList();
      final idSet = ids.toSet();
      final hasDuplicates = ids.length != idSet.length;
      final isMissingEpisodes =
          !idSet.containsAll(full.map((e) => e.id));
      if (!hasDuplicates && !isMissingEpisodes) return;

      final index = full.indexWhere((e) => e.id == current.id);
      queue.setQueue(
        full,
        startIndex: index < 0 ? 0 : index,
        source: queue.source == PlaybackSource.unknown
            ? PlaybackSource.season
            : queue.source,
        title: queue.title,
        artwork: queue.artwork,
      );
    } catch (_) {
      // Best effort — allow another attempt next time the panel opens.
      _repairedKey = null;
    }
  }

  Future<void> _selectSeason(String seriesId, String seasonId) async {
    if (seasonId == _selectedSeasonId) return;

    setState(() {
      _selectedSeasonId = seasonId;
      _loadingEpisodes = true;
    });

    try {
      final episodes = await MediaService.getEpisodes(seriesId, seasonId);
      final items = MediaService.mediaItemsFromList(episodes);

      // Only browsing — this swaps the queue contents so the list shows
      // the newly selected season, without starting playback. Tapping an
      // episode below still plays it as usual.
      PlaybackQueue.instance.setQueue(
        items,
        startIndex: 0,
        source: PlaybackQueue.instance.source,
        title: PlaybackQueue.instance.title,
        artwork: PlaybackQueue.instance.artwork,
      );
    } finally {
      if (mounted) {
        setState(() {
          _loadingEpisodes = false;
        });
      }
    }
  }

  Widget _buildSeasonSelector(String seriesId) {
    if (_loadingSeasons) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    if (_seasons.length < 2) {
      // Nothing to switch between — don't clutter the panel with a
      // selector for a single season.
      return const SizedBox.shrink();
    }

    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: _seasons.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final season = _seasons[index];
          final seasonId = season["Id"] as String?;
          final selected = seasonId == _selectedSeasonId;

          return Pressable(
            borderRadius: BorderRadius.circular(30),
            onTap: seasonId == null
                ? null
                : () => _selectSeason(seriesId, seasonId),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: selected ? const Color(0x22FFC107) : Colors.transparent,
                borderRadius: BorderRadius.circular(30),
                border: Border.all(
                  color: selected ? _gold : Colors.white24,
                ),
              ),
              child: Text(
                season["Name"] ?? "",
                style: TextStyle(
                  color: selected ? _gold : Colors.white70,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final manager = PlayerManager.instance;
    final queue = PlaybackQueue.instance;

    // Aspect-scoped (MediaQuery.sizeOf) instead of the unscoped
    // MediaQuery.of(context) this used to call — that subscribed this
    // whole panel to every MediaQueryData field, including
    // viewInsets.bottom, which flips on every frame while any keyboard
    // animates anywhere on this same player screen (most commonly the
    // subtitle-search sheet). sizeOf only rebuilds when the actual
    // screen size changes, which is the only thing this width
    // calculation cares about.
    final width = MediaQuery.sizeOf(context).width * 0.34;

    return ValueListenableBuilder<bool>(
      valueListenable: manager.showEpisodeList,
      builder: (_, open, __) {
        return IgnorePointer(
          ignoring: !open,
          child: AnimatedSlide(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            offset: open ? Offset.zero : const Offset(1, 0),
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              opacity: open ? 1 : 0,
              child: Align(
                alignment: Alignment.centerRight,
                child: Container(
                  width: width.clamp(280.0, 420.0).toDouble(),
                  height: double.infinity,
                  color: const Color(0xf0141414),
                  // Was SafeArea(left: false) here — same fix, and same
                  // reasoning, as LiveChannelListPanel's identical swap:
                  // SafeArea's unscoped MediaQuery.of(context) was
                  // subscribing this whole seasons/episodes tree to
                  // every keyboard animation on this player screen (e.g.
                  // the subtitle-search sheet), not just real padding
                  // changes.
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      0,
                      MediaQuery.paddingOf(context).top,
                      MediaQuery.paddingOf(context).right,
                      MediaQuery.paddingOf(context).bottom,
                    ),
                    child: ValueListenableBuilder<MediaItem?>(
                      valueListenable: manager.currentItemNotifier,
                      builder: (_, currentItem, __) {
                        final seriesId = currentItem?.seriesId;

                        // Kick off the seasons fetch as a side effect of
                        // this build rather than tying it to panel-open
                        // state directly — this keeps it in sync if the
                        // playing item changes (e.g. next episode
                        // auto-plays) while the panel happens to be open.
                        if (open && seriesId != null) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (!mounted) return;
                            _ensureSeasonsLoaded(seriesId, currentItem?.seasonId);
                            if (currentItem != null) {
                              _ensureFullSeasonQueue(currentItem);
                            }
                          });
                        }

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 12, 8, 12),
                              child: Row(
                                children: [
                                  const Text(
                                    "Episodes",
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if (seriesId != null) ...[
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: _SeriesLogo(
                                        key: ValueKey(seriesId),
                                        seriesId: seriesId,
                                      ),
                                    ),
                                  ] else
                                    const Spacer(),
                                  IconButton(
                                    onPressed: () {
                                      manager.showEpisodeList.value = false;
                                    },
                                    icon: const Icon(
                                      Icons.close,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            if (seriesId != null) ...[
                              _buildSeasonSelector(seriesId),
                              const SizedBox(height: 10),
                            ],

                            const Divider(color: Colors.white12, height: 1),

                            Expanded(
                              child: _loadingEpisodes
                                  ? const Center(
                                      child: CircularProgressIndicator(),
                                    )
                                  : ValueListenableBuilder<List>(
                                      valueListenable: queue.queueNotifier,
                                      builder: (_, items, __) {
                                        if (items.isEmpty) {
                                          return const Center(
                                            child: Text(
                                              "No episodes",
                                              style: TextStyle(
                                                  color: Colors.white54),
                                            ),
                                          );
                                        }

                                        return ListView.builder(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 8),
                                          itemCount: items.length,
                                          itemBuilder: (context, index) {
                                            final item = items[index];
                                            final playing =
                                                item.id == currentItem?.id;

                                            // Same "some progress saved,
                                            // but not yet marked fully
                                            // played" definition
                                            // EpisodeCardCompact uses for
                                            // its progress bar.
                                            // item.resumePosition is only
                                            // ever populated via
                                            // MediaItem.copyWith's local-
                                            // casting-handoff path (see its
                                            // own doc comment) — for every
                                            // ordinary episode built from a
                                            // Jellyfin response it's stuck
                                            // at its Duration.zero default,
                                            // which made this bar never
                                            // show no matter how far into an
                                            // episode the person actually
                                            // was. item.playbackPosition is
                                            // the field mediaItemFromJellyfin
                                            // actually fills from
                                            // UserData.PlaybackPositionTicks.
                                            final position =
                                                item.playbackPosition ??
                                                    Duration.zero;
                                            final inProgress = !item.played &&
                                                position > Duration.zero &&
                                                item.runtime > Duration.zero;
                                            final progress = inProgress
                                                ? (position.inMilliseconds /
                                                        item.runtime
                                                            .inMilliseconds)
                                                    .clamp(0.0, 1.0)
                                                : 0.0;

                                            return Pressable(
                                              borderRadius: BorderRadius.circular(10),
                                              onTap: () async {
                                                manager.showEpisodeList.value =
                                                    false;

                                                if (playing) return;

                                                // Casting fix: this used to
                                                // unconditionally call
                                                // local playMedia(), even
                                                // while this content is
                                                // actively being cast —
                                                // tapping an episode here
                                                // just kept playing the old
                                                // one on the TV. QueueScreen
                                                // (the audio equivalent of
                                                // this panel) already has
                                                // this exact same "route to
                                                // the TV if casting"
                                                // treatment via
                                                // PlaybackCoordinator
                                                // .castJumpTo — it checks
                                                // CastManager.instance
                                                // .isCasting itself and
                                                // returns false when
                                                // nothing's connected *or*
                                                // when the send to the TV
                                                // itself failed (see its own
                                                // doc comment — this used to
                                                // always report success
                                                // regardless, which is why a
                                                // tap could silently do
                                                // nothing and need a second
                                                // tap to actually land), so
                                                // falling back to the local
                                                // path below is always safe
                                                // and this tap always
                                                // starts something playing
                                                // immediately, on the TV or
                                                // on this device.
                                                final castHandled =
                                                    await PlaybackCoordinator
                                                        .instance
                                                        .castJumpTo(index);
                                                if (castHandled) return;

                                                queue.jumpTo(index);

                                                await manager.playMedia(
                                                  queue.current!,
                                                );
                                              },
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 16,
                                                  vertical: 10,
                                                ),
                                                color: playing
                                                    ? Colors.white10
                                                    : Colors.transparent,
                                                child: Row(
                                                  children: [
                                                    // Fixed-size wrapper the
                                                    // Stack itself now
                                                    // inherits — matching
                                                    // EpisodeCardCompact's
                                                    // own
                                                    // SizedBox(width,height)
                                                    // + Stack construction.
                                                    // Without this, the bare
                                                    // Stack (a non-flex Row
                                                    // child, which gets an
                                                    // unbounded main-axis
                                                    // width constraint) let
                                                    // PlayIconOverlay's inner
                                                    // Center shrink-wrap
                                                    // down to just its own
                                                    // icon size instead of
                                                    // filling the thumbnail,
                                                    // so it rendered pinned
                                                    // to the Stack's default
                                                    // top-start corner
                                                    // instead of centered
                                                    // over it.
                                                    SizedBox(
                                                      width: 96,
                                                      height: 54,
                                                      child: Stack(
                                                      clipBehavior: Clip.none,
                                                      children: [
                                                        ClipRRect(
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(6),
                                                          child: SizedBox(
                                                            width: 96,
                                                            height: 54,
                                                            child: item.image !=
                                                                    null
                                                                // Bug fix: this
                                                                // used to be a
                                                                // bare
                                                                // Image.network,
                                                                // which silently
                                                                // fails (and
                                                                // falls through
                                                                // to the plain
                                                                // white12
                                                                // errorBuilder
                                                                // box below,
                                                                // with no play
                                                                // icon or
                                                                // progress bar
                                                                // on top of it
                                                                // either — see
                                                                // the two
                                                                // Positioned
                                                                // widgets
                                                                // further down,
                                                                // which never
                                                                // painted at
                                                                // all before
                                                                // this fix)
                                                                // whenever
                                                                // item.image is
                                                                // a local
                                                                // filesystem
                                                                // path rather
                                                                // than an http
                                                                // URL — exactly
                                                                // what
                                                                // DownloadManager
                                                                // .mediaItemFor
                                                                // hands back
                                                                // for a
                                                                // downloaded
                                                                // episode
                                                                // (record
                                                                // .posterPath).
                                                                // ArtworkImage
                                                                // is the same
                                                                // local-vs-
                                                                // network
                                                                // switch
                                                                // QueueScreen
                                                                // (this panel's
                                                                // audio
                                                                // equivalent)
                                                                // already uses.
                                                                ? ArtworkImage(
                                                                    path: item
                                                                        .image!,
                                                                    fit: BoxFit
                                                                        .cover,
                                                                    errorBuilder: (
                                                                      _,
                                                                      __,
                                                                      ___,
                                                                    ) =>
                                                                        Container(
                                                                      color: Colors
                                                                          .white12,
                                                                    ),
                                                                  )
                                                                : Container(
                                                                    color: Colors
                                                                        .white12,
                                                                  ),
                                                          ),
                                                        ),

                                                        // Same reference
                                                        // look the TV show
                                                        // detail screen's
                                                        // episode cards use
                                                        // (EpisodeCardCompact):
                                                        // a centered "tap to
                                                        // play" glyph over
                                                        // every thumbnail...
                                                        // except the row
                                                        // that's actually
                                                        // playing right now
                                                        // — the gold
                                                        // highlight/text and
                                                        // _EpisodeVisualizer
                                                        // already mark that
                                                        // one, so a "tap to
                                                        // play" glyph on top
                                                        // of its thumbnail
                                                        // read as a second,
                                                        // contradictory
                                                        // affordance. Applies
                                                        // the same way to a
                                                        // downloaded episode's
                                                        // thumbnail as a
                                                        // streamed one — both
                                                        // go through this
                                                        // same ArtworkImage
                                                        // branch above, so
                                                        // there's nothing
                                                        // download-specific
                                                        // to key off here.
                                                        if (!playing)
                                                          const PlayIconOverlay(
                                                              size: 22),

                                                        // ...and a bottom
                                                        // progress bar for
                                                        // an episode with
                                                        // saved position
                                                        // that isn't fully
                                                        // watched yet.
                                                        if (inProgress)
                                                          Positioned(
                                                            left: 3,
                                                            right: 3,
                                                            bottom: 3,
                                                            child: ClipRRect(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          3),
                                                              child:
                                                                  LinearProgressIndicator(
                                                                value:
                                                                    progress,
                                                                minHeight: 2,
                                                                backgroundColor:
                                                                    Colors
                                                                        .white24,
                                                                valueColor:
                                                                    const AlwaysStoppedAnimation<
                                                                            Color>(
                                                                        _gold),
                                                              ),
                                                            ),
                                                          ),

                                                        if (item.played)
                                                          const Positioned(
                                                            top: 3,
                                                            right: 3,
                                                            child: WatchedBadge(
                                                              size: 16,
                                                            ),
                                                          ),
                                                      ],
                                                      ),
                                                    ),

                                                    const SizedBox(width: 12),

                                                    Expanded(
                                                      child: Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Text(
                                                            "Episode ${item.episodeNumber ?? (index + 1)}",
                                                            style: TextStyle(
                                                              color: playing
                                                                  ? _gold
                                                                  : Colors
                                                                      .white54,
                                                              fontSize: 12,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                              height: 2),
                                                          Text(
                                                            item.title,
                                                            maxLines: 2,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style: TextStyle(
                                                              color: playing
                                                                  ? _gold
                                                                  : Colors
                                                                      .white,
                                                              fontSize: 14,
                                                              fontWeight: playing
                                                                  ? FontWeight
                                                                      .bold
                                                                  : FontWeight
                                                                      .normal,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),

                                                    if (playing)
                                                      const Padding(
                                                        padding:
                                                            EdgeInsets.only(
                                                                left: 8),
                                                        child:
                                                            _EpisodeVisualizer(),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            );
                                          },
                                        );
                                      },
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Series' transparent logo shown next to the "Episodes" header, sized
/// to fit within the header row without pushing the close button out
/// of place. Not every series has a logo asset uploaded in Jellyfin,
/// so this simply disappears (rather than showing a broken-image icon
/// or placeholder box) when the request 404s.
class _SeriesLogo extends StatelessWidget {
  final String seriesId;

  const _SeriesLogo({super.key, required this.seriesId});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 26,
      child: Align(
        alignment: Alignment.center,
        child: Image.network(
          MediaService.getLogoUrl(seriesId),
          fit: BoxFit.contain,
          alignment: Alignment.center,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  }
}

/// Small pulsing bar-equalizer shown next to the now-playing episode's
/// title, matching the audio player's now-playing visualizer (same
/// bar pulse animation and same collapse-into-dots behavior on
/// pause/resume), just in this panel's gold instead of green.
class _EpisodeVisualizer extends StatefulWidget {
  const _EpisodeVisualizer();

  @override
  State<_EpisodeVisualizer> createState() => _EpisodeVisualizerState();
}

class _EpisodeVisualizerState extends State<_EpisodeVisualizer>
    with TickerProviderStateMixin {
  static const _gold = Color(0xFFFFC107);

  late final AnimationController _pulseController;
  late final AnimationController _collapseController;

  static const double _dotSize = 3;
  static const double _maxBarHeight = 12;

  @override
  void initState() {
    super.initState();

    final isPlaying = PlayerManager.instance.playing.value;

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );

    _collapseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
      // Starts already-collapsed (dots) if the row appears while the
      // episode happens to be paused, otherwise starts as full bars.
      value: isPlaying ? 0.0 : 1.0,
    );

    if (isPlaying) _pulseController.repeat();

    PlayerManager.instance.playing.addListener(_onPlaybackStateChanged);
  }

  // Steps the bars and dots in and out of sync with actual playback:
  // pausing freezes the bar heights right where they are and eases
  // them down into three dots; resuming reverses that and kicks the
  // pulse back off.
  void _onPlaybackStateChanged() {
    if (PlayerManager.instance.playing.value) {
      _collapseController.reverse();
      _pulseController.repeat();
    } else {
      _pulseController.stop();
      _collapseController.forward();
    }
  }

  @override
  void dispose() {
    PlayerManager.instance.playing.removeListener(_onPlaybackStateChanged);
    _pulseController.dispose();
    _collapseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 14,
      height: _maxBarHeight,
      child: AnimatedBuilder(
        animation: Listenable.merge([_pulseController, _collapseController]),
        builder: (context, _) {
          // 0 = playing (full bars), 1 = paused (collapsed into dots).
          final collapse = Curves.easeOutCubic.transform(
            _collapseController.value,
          );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(3, (i) {
              final t = (_pulseController.value + i * 0.33) % 1.0;
              final barHeight = _dotSize + (9 * (0.5 - (t - 0.5).abs()) * 2);

              // Bars shrink down toward a same-size dot as `collapse`
              // goes to 1, so they settle at the bottom of the box
              // rather than disappearing or jumping.
              final height = barHeight + (_dotSize - barHeight) * collapse;

              // Rounds fully into a circle once fully collapsed, and
              // stays a soft pill shape while still a bar.
              final radius = 1 + (0.5 * _dotSize - 1) * collapse;

              return Container(
                width: _dotSize,
                height: height,
                decoration: BoxDecoration(
                  color: _gold,
                  borderRadius: BorderRadius.circular(radius),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}
