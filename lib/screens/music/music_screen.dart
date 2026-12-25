import 'dart:async';

import 'package:flutter/material.dart';

import 'models/music_tab.dart';
import 'models/music_sort.dart';
import '../../services/jellyfin_services/media_service.dart';
import '../../utils/responsive.dart';
import '../../widgets/shared/selector_dropdown.dart';
import '../main_nav/navigation_controller.dart';
import 'music_detail_screen.dart';

import '../../widgets/music/album_card.dart';
import '../../widgets/music/artist_card.dart';
import '../../widgets/music/song_row.dart';
import '../../widgets/music/playlist_card.dart';
import '../../widgets/music/song_selection_bar.dart';
import '../../widgets/music/song_multi_select.dart';
import '../../widgets/music/playlist_picker_sheet.dart';
import '../../player/playback_service.dart';
import '../../player/player_manager.dart';
import '../../player/services/playback_queue.dart';
import '../../player/screens/audio_player_screen.dart';
import '../../player/models/media_item.dart';
import '../../services/download_manager.dart';
import '../../services/local_music_service.dart';
import '../../services/cache/library_cache.dart';
import '../../services/library_prefetcher.dart';
import '../../services/local_playlist_service.dart';
import '../../widgets/music/song_selection_actions.dart';
import '../../widgets/common/pressable.dart';
import '../../widgets/common/scaling_chip_row.dart';
import '../../widgets/common/empty_state.dart';
import '../../widgets/common/resistive_refresh.dart';
import '../../widgets/common/fade_scrollbar.dart';
import '../../widgets/common/category_swipe_switcher.dart';
import '../../widgets/common/collapsing_screen_label.dart';
import '../../utils/bottom_clearance.dart';
import '../../widgets/common/dustbin_icon.dart';

class MusicScreen extends StatefulWidget {
  const MusicScreen({super.key});

  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends State<MusicScreen> {

  MusicTab currentTab = MusicTab.albums;
  MusicSort currentSort = MusicSort.az;

  // Lets the portrait tab row auto-scroll to bring the selected tab
  // into view, the same way LibraryChips slides Movies' library row to
  // the tapped library — needed here because landing on "Playlists"
  // from Home's Playlists tile (via pendingMusicTab) can select a tab
  // that's scrolled off the edge of this row, with no manual scroll to
  // reveal it otherwise.
  final ScrollController _tabScrollController = ScrollController();

  // BUGFIX: this used to be one ScrollController shared across every
  // MusicTab's content view (Albums/Artists/Songs/Playlists/Most
  // Played/Local Files), on the assumption that only one tab's
  // scrollable is ever actually attached at a time since buildContent()
  // is a plain switch/return, not an IndexedStack. That held for a
  // GridView swapping for another GridView, but Songs/Most Played/
  // Local Files additionally wrap their ListView in a
  // ValueListenableBuilder<MediaItem?> (for the "now playing" equalizer
  // row) that Albums/Artists/Playlists don't have — a different wrapper
  // shape at the same tree position — so switching into or out of one
  // of those tabs doesn't reliably detach the old Scrollable from the
  // controller before the new one attaches, which is exactly what
  // "ScrollController attached to multiple scroll views" means. A
  // dedicated controller per tab makes that impossible by construction,
  // and as a side effect each tab now remembers its own scroll position
  // when you switch away and back, instead of inheriting whatever
  // position the last-viewed tab happened to leave the shared
  // controller at.
  final Map<MusicTab, ScrollController> _contentScrollControllers = {
    for (final tab in MusicTab.values) tab: ScrollController(),
  };

  ScrollController get _contentScrollController =>
      _contentScrollControllers[currentTab]!;
  final Map<MusicTab, GlobalKey> _tabKeys = {
    for (final tab in MusicTab.values) tab: GlobalKey(),
  };

  // True only until the very first tab's data has arrived — after that,
  // tab/sort switches never show a full-screen spinner again. Each
  // switch either paints instantly from `_cache` or shows a small
  // inline spinner scoped to just the content area (see buildContent).
  bool loading = true;

  String? musicLibraryId;

  // Every list is cached by "tab|sort" so switching back to a tab (or a
  // sort you've already used) is instant instead of re-hitting the
  // server. Only the active tab's own data is ever fetched on a
  // tap — switching tabs used to reload all five lists sequentially on
  // every tap, which is what made it feel slow.
  final Map<String, List> _cache = {};
  final Set<String> _loadingKeys = {};

  // Keys in `_cache` that were filled from LibraryCache's copy of the
  // previous session (or the background prewarm's not-yet-refreshed one)
  // rather than from a request made by this screen. They paint instantly,
  // and _ensureTabLoaded refreshes each of them exactly once, quietly,
  // the first time it's asked for that tab/sort.
  final Set<String> _staleKeys = {};

  // Search text is applied on top of whatever's already cached for the
  // current tab/sort — same "search-as-you-type over an in-memory list"
  // approach as AllChannelsScreen, just without a network refetch since
  // the data's already local. Debounced the same way (300ms) so rapid
  // typing doesn't thrash setState on long lists.
  String search = "";
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  Timer? _searchDebounce;

  // Hold-select-delete for playlists: long-pressing a PlaylistCard enters
  // selection mode, further taps toggle membership instead of opening
  // the detail screen, and a trash action in the header bulk-deletes
  // everything selected. Scoped to the playlists tab only.
  bool _selectionMode = false;
  final Set<String> _selectedPlaylistIds = {};
  bool _deletingPlaylists = false;

  // Hold-to-multi-select for songs, scoped to the Songs, Most Played and
  // On This Device tabs. Separate from the playlist selection above
  // since the two tabs' rows are entirely different widgets with
  // different bulk actions available (play/queue/playlist/download vs.
  // delete). On This Device rows offer Remove instead of Download.
  final SongMultiSelect _songSelect = SongMultiSelect();

  void _enterSongSelection(String id) {
    setState(() => _songSelect.enter(id));
  }

  void _toggleSongSelection(String id) {
    setState(() => _songSelect.toggle(id));
  }

  void _exitSongSelection() {
    setState(() => _songSelect.clear());
  }

  List<Map<String, dynamic>> get _selectedSongs => _currentItems
      .where((s) => _songSelect.selectedIds.contains(s["Id"].toString()))
      .map((s) => Map<String, dynamic>.from(s))
      .toList();

  Future<void> _bulkAddSelectedSongsToQueue() async {
    final songs = _selectedSongs;
    if (songs.isEmpty) return;

    final messenger = ScaffoldMessenger.maybeOf(context);

    // Same reasoning as the single-song "Add to Queue" action — nothing
    // playing means there's no "current song" for these to queue up
    // after, so tell the user to start playback first instead of
    // silently starting it on their behalf.
    if (PlayerManager.instance.currentItem == null) {
      _exitSongSelection();
      messenger?.showSnackBar(
        const SnackBar(
          content: Text("Play something first to add songs to the queue"),
        ),
      );
      return;
    }

    // Per-song local/server branch — the On This Device tab's rows are
    // local files that MediaService's Jellyfin builders can't play.
    final items = mediaItemsFromMixedSongs(songs);
    for (final item in items) {
      PlaybackQueue.instance.addToQueue(item);
    }

    _exitSongSelection();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          '${items.length} song${items.length == 1 ? '' : 's'} added to queue',
        ),
      ),
    );
  }

  /// "Play selected": a brand-new queue of exactly the selected songs,
  /// in the order they appear in the list.
  Future<void> _playSelectedSongs() async {
    final songs = _selectedSongs;
    if (songs.isEmpty) return;

    final queue = mediaItemsFromMixedSongs(songs);

    _searchFocusNode.unfocus();
    _exitSongSelection();
    await playSelectionAsQueue(context, queue);
  }

  /// Bulk "Remove from App" for On This Device rows — same effect as
  /// the three-dot menu's single-song version (hidden from the app and
  /// from its playlists; the files themselves are untouched).
  Future<void> _bulkRemoveSelectedLocalSongs() async {
    final removed =
        await confirmRemoveLocalSongsFromApp(context, _selectedSongs);
    if (removed == null || !mounted) return;

    for (final id in removed) {
      _removeLocalSongFromCache(id);
    }
    _exitSongSelection();

    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          removed.length == 1
              ? 'Removed 1 song from the app'
              : 'Removed ${removed.length} songs from the app',
        ),
      ),
    );
  }

  Future<void> _bulkDownloadSelectedSongs() async {
    final songs = _selectedSongs;
    if (songs.isEmpty) return;

    setState(() => _songSelect.busy = true);

    for (final song in songs) {
      try {
        await DownloadManager.instance.downloadSong(song);
      } catch (e) {
        debugPrint(e.toString());
      }
    }

    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _exitSongSelection();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${songs.length} song${songs.length == 1 ? '' : 's'} downloaded',
        ),
      ),
    );
  }

  void _bulkAddSelectedSongsToPlaylist() {
    final songs = _selectedSongs;
    if (songs.isEmpty) return;

    showPlaylistPickerSheetMulti(context, songs);
    _exitSongSelection();
  }

  void _enterPlaylistSelection(String id) {
    setState(() {
      _selectionMode = true;
      _selectedPlaylistIds
        ..clear()
        ..add(id);
    });
  }

  void _togglePlaylistSelection(String id) {
    setState(() {
      if (_selectedPlaylistIds.contains(id)) {
        _selectedPlaylistIds.remove(id);
        if (_selectedPlaylistIds.isEmpty) _selectionMode = false;
      } else {
        _selectedPlaylistIds.add(id);
      }
    });
  }

  void _exitPlaylistSelection() {
    setState(() {
      _selectionMode = false;
      _selectedPlaylistIds.clear();
    });
  }

  Future<void> _confirmDeleteSelectedPlaylists() async {
    if (_selectedPlaylistIds.isEmpty) return;

    final count = _selectedPlaylistIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xff232323),
        title: Text(
          "Delete playlist${count == 1 ? '' : 's'}?",
          style: const TextStyle(color: Colors.white),
        ),
        content: Text(
          count == 1
              ? "This playlist will be permanently deleted."
              : "$count playlists will be permanently deleted.",
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              "Cancel",
              style: TextStyle(color: Colors.white70),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              "Delete",
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final idsToDelete = Set<String>.from(_selectedPlaylistIds);

    setState(() {
      _deletingPlaylists = true;
    });

    final failedIds = <String>[];
    for (final id in idsToDelete) {
      try {
        // A device-only playlist has no server item — deleting it is
        // purely local. For a server playlist, the server delete comes
        // first (so a failure keeps the on-device overlay intact), then
        // its on-device songs' overlay is dropped too.
        if (!LocalPlaylistService.isLocalPlaylistId(id)) {
          await MediaService.deletePlaylist(id);
        }
        await LocalPlaylistService.instance.deletePlaylist(id);
      } catch (e) {
        debugPrint(e.toString());
        failedIds.add(id);
      }
    }

    // Strip successfully-deleted playlists out of every cached
    // tab/sort combination for playlists, not just the one on screen,
    // so switching sort chips afterward doesn't briefly resurrect them
    // from a stale cache entry.
    final removedIds = idsToDelete.difference(failedIds.toSet());
    for (final sort in _sortOptionsForTab[MusicTab.playlists] ?? const []) {
      final key = _cacheKey(MusicTab.playlists, sort);
      final cached = _cache[key];
      if (cached == null) continue;
      cached.removeWhere((item) => removedIds.contains(item["Id"]));
    }

    if (!mounted) return;

    setState(() {
      _deletingPlaylists = false;
      _selectionMode = false;
      _selectedPlaylistIds.clear();
    });

    if (failedIds.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failedIds.length == idsToDelete.length
                ? "Failed to delete playlist${idsToDelete.length == 1 ? '' : 's'}."
                : "Deleted ${removedIds.length}, failed to delete ${failedIds.length}.",
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            removedIds.length == 1
                ? "Playlist deleted."
                : "${removedIds.length} playlists deleted.",
          ),
        ),
      );
    }
  }

  String _cacheKey(MusicTab tab, MusicSort sort) => '${tab.name}|${sort.name}';

  // Local Files now has two sorts (A–Z, New), so — same as playlist
  // deletion above — this has to sweep every sort variant the tab can
  // be viewed in, not just one cache entry.
  void _removeLocalSongFromCache(String id) {
    setState(() {
      for (final sort in _sortOptionsForTab[MusicTab.localFiles] ?? const []) {
        final key = _cacheKey(MusicTab.localFiles, sort);
        _cache[key]?.removeWhere((s) => s["Id"].toString() == id);
      }
    });
  }

  List get _currentItems {
    final key = _cacheKey(currentTab, currentSort);
    final cached = _cache[key] ?? [];

    if (currentTab != MusicTab.playlists) return cached;
    // Still waiting on the server list — don't flash local-only
    // playlists alone first and then reshuffle when it lands.
    if (!_cache.containsKey(key) && _loadingKeys.contains(key)) return cached;

    // Device-only playlists never exist on the server, so they're
    // merged in live here rather than stored in `_cache` — that keeps
    // them current the moment one is created/changed (see
    // _onLocalPlaylistsChanged) and lets them show even if the server
    // list failed to load.
    return LocalPlaylistService.instance.mergePlaylists(
      cached,
      newestFirst: currentSort == MusicSort.newest,
    );
  }

  // Filters the active tab's cached list by name — same field every card
  // type (album/artist/song/playlist) surfaces as its title.
  List get _filteredItems {
    final items = _currentItems;
    if (search.isEmpty) return items;

    final query = search.toLowerCase();
    return items.where((item) {
      final name = (item["Name"] ?? "").toString().toLowerCase();
      return name.contains(query);
    }).toList();
  }

  bool get _currentTabLoading =>
      _loadingKeys.contains(_cacheKey(currentTab, currentSort)) &&
          !_cache.containsKey(_cacheKey(currentTab, currentSort));

  // Mirrors exactly the sort chips each tab shows (see the sort-chip row
  // in build()) — used to warm the cache for every filter option a tab
  // exposes, not just its default A–Z sort.
  static const Map<MusicTab, List<MusicSort>> _sortOptionsForTab = {
    MusicTab.albums: [
      MusicSort.az,
      MusicSort.newest,
      MusicSort.rating,
      MusicSort.year,
    ],
    MusicTab.artists: [MusicSort.az, MusicSort.newest],
    MusicTab.songs: [MusicSort.az, MusicSort.newest, MusicSort.album],
    MusicTab.playlists: [MusicSort.az, MusicSort.newest],
    MusicTab.mostPlayed: [MusicSort.az],
    // No server-side sort query to vary (it's a local MediaStore scan),
    // but A–Z and New are both meaningful over that scan's results —
    // see _fetchTabData's localFiles case, which sorts client-side.
    MusicTab.localFiles: [MusicSort.az, MusicSort.newest],
  };

  // Landscape's tab/sort dropdowns need the same labels and icons the
  // portrait chip rows already use (buildTab / buildSortButton below),
  // just addressable by value instead of hardcoded per button.
  static const Map<MusicTab, String> _tabLabels = {
    MusicTab.albums: "Albums",
    MusicTab.artists: "Artists",
    MusicTab.songs: "Songs",
    MusicTab.playlists: "Playlists",
    MusicTab.mostPlayed: "Most Played",
    MusicTab.localFiles: "On This Device",
  };

  static const Map<MusicTab, IconData> _tabIcons = {
    MusicTab.albums: Icons.album,
    MusicTab.artists: Icons.person,
    MusicTab.songs: Icons.music_note,
    MusicTab.playlists: Icons.queue_music,
    MusicTab.mostPlayed: Icons.trending_up,
    MusicTab.localFiles: Icons.smartphone,
  };

  static const Map<MusicSort, String> _sortLabels = {
    MusicSort.az: "A–Z",
    MusicSort.newest: "New",
    MusicSort.rating: "Rating",
    MusicSort.year: "Year",
    MusicSort.album: "Album",
  };

  // Most Played only ever exposes MusicSort.az, but labels it "All
  // Time" rather than "A–Z" — same special case buildSortButton's call
  // site hardcodes for that tab.
  String _sortLabelFor(MusicTab tab, MusicSort sort) {
    if (tab == MusicTab.mostPlayed && sort == MusicSort.az) return "All Time";
    return _sortLabels[sort] ?? sort.name;
  }

  // Delegates to the centralized, rail-aware Responsive breakpoints
  // (Phase 2) — this used to hand-roll the same 480/700/1000 ladder
  // duplicated in album_grid.dart and all_channels_screen.dart, reading
  // raw MediaQuery width and never accounting for the landscape
  // NavigationRail. Kept as a thin wrapper (rather than replacing every
  // call site below) so this diff stays scoped to the calculation
  // itself.
  int _getGridColumns(BuildContext context) {
    return Responsive.gridColumnsForType(context, GridContentType.album);
  }

  // AlbumCard/PlaylistCard are both: a square cover (== the cell's
  // width, whatever that ends up being per breakpoint) followed by a
  // fixed-height label block — an 8px gap, one line of title, one line
  // of subtitle. That label block's height doesn't scale with the
  // card's width, but a plain `childAspectRatio` cell does (it's a
  // ratio of the cell's own width), so a single fixed ratio only ever
  // matches the content at one specific card width and overshoots at
  // every other breakpoint — that mismatch was the large empty gap
  // under the labels. Computing an explicit `mainAxisExtent` (cover +
  // this constant) instead keeps every breakpoint tight to the actual
  // content. Verified against Chivo bodyMedium/labelSmall metrics
  // (~20px + ~17px line heights) with headroom to spare for normal
  // text-scale settings before either line would clip.
  static const double _squareCardLabelHeight = 48;

  // Takes the grid's own available width (from a LayoutBuilder wrapping
  // it) rather than the full MediaQuery device width — landscape's nav
  // rail eats into the space actually left for the grid, and computing
  // this from device width would overstate the real cell width there.
  double _squareCardCellWidth(double availableWidth, int crossAxisCount) {
    const horizontalPadding = 32.0; // 16 left + 16 right, matches the grids' own padding
    const crossAxisSpacing = 12.0;
    final usableWidth = availableWidth -
        horizontalPadding -
        crossAxisSpacing * (crossAxisCount - 1);
    return usableWidth / crossAxisCount;
  }

  double _squareCardMainAxisExtent(double availableWidth, int crossAxisCount) {
    return _squareCardCellWidth(availableWidth, crossAxisCount) +
        _squareCardLabelHeight;
  }

  // Every tab/sort-iterating loop (portrait chips indirectly via the
  // conditional below, the landscape dropdown, and prefetching) should
  // skip Local Files entirely while the person hasn't turned the
  // setting on — this is the single place that decides "is it visible
  // right now" so none of those call sites have to check
  // LocalMusicService directly.
  List<MusicTab> get _visibleTabs => MusicTab.values
      .where((t) => t != MusicTab.localFiles || LocalMusicService.instance.enabled)
      .toList();

  @override
  void initState() {
    super.initState();
    NavigationController.instance.addListener(_onNavigationChanged);
    LocalMusicService.instance.enabledNotifier.addListener(_onLocalFilesToggled);
    LocalPlaylistService.instance.addListener(_onLocalPlaylistsChanged);
    LocalPlaylistService.instance.ensureLoaded();
    // Mutate directly rather than via setState — this runs before the
    // first build, so there's nothing to mark dirty yet; the initial
    // build will already reflect the field values set here.
    _consumePendingTab();
    // Anything the prewarm already has in memory is on screen in the very
    // first frame (see _seedFromMemory); the rest follows from _bootstrap.
    _seedFromMemory();
    _scrollToSelectedTabAfterFrame();
    _bootstrap();
  }

  // Keeps this screen in sync if the Local Files setting is flipped
  // from the Settings screen while Music stays alive underneath (the
  // bottom nav keeps every tab's screen mounted). Bumping off the
  // local tab if it was active avoids landing on a chip that just
  // disappeared out from under the person.
  void _onLocalFilesToggled() {
    if (!mounted) return;
    setState(() {
      if (!LocalMusicService.instance.enabled &&
          currentTab == MusicTab.localFiles) {
        currentTab = MusicTab.albums;
        currentSort = MusicSort.az;
      }
    });
  }

  // Device-only playlists are created/changed from the shared playlist
  // picker, far from this screen — rebuild so the Playlists grid picks
  // the change up without needing a pull-to-refresh.
  void _onLocalPlaylistsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    NavigationController.instance.removeListener(_onNavigationChanged);
    LocalMusicService.instance.enabledNotifier.removeListener(_onLocalFilesToggled);
    LocalPlaylistService.instance.removeListener(_onLocalPlaylistsChanged);
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _tabScrollController.dispose();
    for (final controller in _contentScrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// Brings the chip for [currentTab] into view in the portrait tab
  /// row, centering it the same way LibraryChips centers a
  /// programmatically-selected library. Posted to after the current
  /// frame since it relies on the chip's GlobalKey having a live
  /// context, which may not exist yet the moment currentTab changes
  /// (e.g. on the very first build, before the row has laid out).
  void _scrollToSelectedTabAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      final targetContext = _tabKeys[currentTab]?.currentContext;
      if (targetContext == null) return;

      Scrollable.ensureVisible(
        targetContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // Closes the keyboard/cursor the moment another screen opens, rather
  // than leaving the search field focused underneath the pushed route —
  // otherwise the keyboard can stay up and interfere with the new
  // screen's layout, and (since nothing re-requests focus on pop) it
  // stays deactivated until the search field is tapped again.
  void _openDetail(Widget page) {
    _searchFocusNode.unfocus();
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => page),
    );
  }

  void _onSearchChanged(String value) {
    search = value;

    // Debounced exactly like AllChannelsScreen's search field, so it
    // feels the same even though this one filters an already-cached
    // in-memory list instead of re-querying the server.
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {});
    });
  }

  void _onNavigationChanged() {
    if (NavigationController.instance.pendingMusicTab == null) return;
    setState(_consumePendingTab);
    _scrollToSelectedTabAfterFrame();
    _ensureTabLoaded(currentTab, currentSort);
  }

  /// Switches to the tab requested via NavigationController.pendingMusicTab
  /// (set when the Music or Playlists tile is tapped on Home), if one is
  /// waiting. Clears the request once applied. Callers are responsible for
  /// wrapping this in setState() when called after the first build.
  void _consumePendingTab() {
    final pending = NavigationController.instance.pendingMusicTab;
    if (pending == null) return;

    NavigationController.instance.pendingMusicTab = null;

    final match = MusicTab.values.where((t) => t.name == pending).toList();
    if (match.isNotEmpty) {
      currentTab = match.first;
      currentSort = NavigationController.instance.pendingNewestSort
          ? MusicSort.newest
          : MusicSort.az;
    }
    NavigationController.instance.pendingNewestSort = false;
  }

  /// Resolves the music library once, loads just the active tab so the
  /// screen paints as fast as possible, then quietly warms the cache for
  /// every other tab in the background so later switches are instant
  /// instead of triggering a fresh network round trip.
  Future<void> _bootstrap() async {
    // 1. Instant paint: whatever a previous session left on disk for the
    //    tab on screen (anything already in memory was applied
    //    synchronously in initState).
    await _seedCurrentTabFromDisk();
    if (!mounted) return;
    if (_cache.containsKey(_cacheKey(currentTab, currentSort)) && loading) {
      setState(() {
        loading = false;
      });
    }
    // The other tabs/sorts load in the background so tab and sort chips
    // are instant too, without holding anything up here.
    unawaited(_seedRemainingFromDisk());

    // 2. The Music library id. ROOT CAUSE of the slow first paint: every
    //    tab's request waited behind this lookup (a full /Views round trip)
    //    even though the id practically never changes. A remembered id
    //    lets the tab's request go out immediately; it's still re-checked
    //    in the background.
    if (musicLibraryId != null) {
      unawaited(_verifyMusicLibraryId());
    } else {
      try {
        final library = await LibraryFeeds.musicLibrary();
        if (!mounted) return;

        musicLibraryId =
            library.isNotEmpty ? library.first["Id"]?.toString() : null;
      } catch (e) {
        debugPrint(e.toString());
      }
    }

    // 3. Fetch the active tab (or, if it was seeded, refresh it quietly).
    await _ensureTabLoaded(currentTab, currentSort);

    if (!mounted) return;
    setState(() {
      loading = false;
    });

    _prefetchEverything();
  }

  /// Server-backed tabs only — "On This Device" is a MediaStore scan, never
  /// cached here.
  Iterable<MapEntry<MusicTab, MusicSort>> get _cacheableTabSorts sync* {
    for (final tab in _visibleTabs) {
      if (tab == MusicTab.localFiles) continue;
      for (final sort in _sortOptionsForTab[tab] ?? const [MusicSort.az]) {
        yield MapEntry(tab, sort);
      }
    }
  }

  /// Synchronous: applies whatever LibraryCache already holds in memory
  /// (the background prewarm, or a previous visit). Runs from initState,
  /// before the first build, so it assigns fields directly.
  void _seedFromMemory() {
    final cache = LibraryCache.instance;

    final library = cache.peek(LibraryFeeds.musicLibraryKey);
    if (library is List && library.isNotEmpty) {
      musicLibraryId = library.first["Id"]?.toString();
    }

    for (final entry in _cacheableTabSorts) {
      final key = _cacheKey(entry.key, entry.value);
      final cacheKey = LibraryFeeds.musicKey(entry.key.name, entry.value.name);
      final data = cache.peek(cacheKey);
      if (data is! List || _cache.containsKey(key)) continue;

      _cache[key] = data;
      if (!cache.isFresh(cacheKey)) _staleKeys.add(key);
    }

    if (_cache.containsKey(_cacheKey(currentTab, currentSort))) {
      loading = false;
    }
  }

  Future<void> _seedOneFromDisk(MusicTab tab, MusicSort sort) async {
    final key = _cacheKey(tab, sort);
    if (_cache.containsKey(key)) return;

    final cacheKey = LibraryFeeds.musicKey(tab.name, sort.name);
    final data = await LibraryCache.instance.read(cacheKey);
    if (!mounted || data is! List) return;

    // A request of this screen's own may have landed while the file was
    // being read — that one is newer, keep it.
    if (_cache.containsKey(key)) return;

    _cache[key] = data;
    if (!LibraryCache.instance.isFresh(cacheKey)) _staleKeys.add(key);

    if (tab == currentTab && sort == currentSort) {
      setState(() {});
    }
  }

  Future<void> _seedCurrentTabFromDisk() async {
    // The library id too (when the memory pass didn't already find it).
    if (musicLibraryId == null) {
      final library =
          await LibraryCache.instance.read(LibraryFeeds.musicLibraryKey);
      if (!mounted) return;
      if (library is List && library.isNotEmpty && musicLibraryId == null) {
        musicLibraryId = library.first["Id"]?.toString();
      }
    }

    if (currentTab == MusicTab.localFiles) return;
    await _seedOneFromDisk(currentTab, currentSort);
  }

  Future<void> _seedRemainingFromDisk() async {
    for (final entry in _cacheableTabSorts) {
      if (!mounted) return;
      await _seedOneFromDisk(entry.key, entry.value);
    }
  }

  /// Re-checks the remembered Music library id. In the (rare) case it
  /// changed, everything cached belongs to the old library: mark it all
  /// stale and reload what's on screen.
  Future<void> _verifyMusicLibraryId() async {
    try {
      final library = await LibraryFeeds.musicLibrary();
      if (!mounted) return;

      final fresh =
          library.isNotEmpty ? library.first["Id"]?.toString() : null;
      if (fresh != null && fresh != musicLibraryId) {
        musicLibraryId = fresh;
        _staleKeys.addAll(_cache.keys);
        unawaited(_refreshCurrentTab());
      }
    } catch (e) {
      debugPrint(e.toString());
    }
  }

  /// Warms the cache for every sort option on the tab currently on
  /// screen first (since that's the filter row the person is looking
  /// at), then every other tab and its sort options, one request at a
  /// time. Because _ensureTabLoaded no-ops on anything already cached
  /// or in flight, this is safe to run alongside taps — it just fills
  /// in whatever the person hasn't already triggered themselves, so
  /// filter chips end up feeling as instant as the tabs did.
  Future<void> _prefetchEverything() async {
    await _prefetchSortsForTab(currentTab);

    for (final tab in _visibleTabs) {
      if (tab == currentTab) continue;
      await _prefetchSortsForTab(tab);
    }
  }

  Future<void> _prefetchSortsForTab(MusicTab tab) async {
    for (final sort in _sortOptionsForTab[tab] ?? const [MusicSort.az]) {
      if (!mounted) return;
      await _ensureTabLoaded(tab, sort);
      // A short pause between background requests so a big list landing
      // (and being decoded) never lines up with the next one starting
      // while the person is scrolling.
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  /// Fetches just one tab's data at one sort and stores it in `_cache`.
  /// No-ops if that combination is already cached or already in flight,
  /// so prefetching and user taps can never race each other into a
  /// duplicate request.
  Future<void> _ensureTabLoaded(MusicTab tab, MusicSort sort) async {
    final key = _cacheKey(tab, sort);

    if (_loadingKeys.contains(key)) return;

    if (_cache.containsKey(key)) {
      // Already showable. If it's only the previous session's copy, it's
      // refreshed once, quietly, with the old items staying on screen
      // until the new ones replace them.
      if (_staleKeys.remove(key)) await _refreshKey(tab, sort);
      return;
    }

    _loadingKeys.add(key);
    if (mounted && tab == currentTab && sort == currentSort) {
      // Only repaint if this is the tab actually on screen — a
      // background prefetch for some other tab shouldn't cause a
      // visible rebuild.
      setState(() {});
    }

    try {
      final data = await _fetchTabData(tab, sort);
      _cache[key] = data;
    } catch (e) {
      debugPrint(e.toString());
      // Left uncached on failure so switching back to this tab/sort
      // retries instead of getting stuck on an empty list forever.
    } finally {
      _loadingKeys.remove(key);
      // Only the tab/sort actually on screen needs a repaint — a
      // background prefetch finishing for some other tab used to rebuild
      // this whole screen (header, chips and list) for nothing, once per
      // finished request.
      if (mounted && tab == currentTab && sort == currentSort) {
        setState(() {});
      }
    }
  }

  /// Quietly re-fetches one cached tab/sort (see [_staleKeys]) without
  /// ever showing a spinner: the cached items stay on screen and are only
  /// replaced when the fresh ones arrive. A failure keeps what's cached.
  Future<void> _refreshKey(MusicTab tab, MusicSort sort) async {
    final key = _cacheKey(tab, sort);
    if (_loadingKeys.contains(key)) return;
    _loadingKeys.add(key);

    try {
      final data = await _fetchTabData(tab, sort);
      if (!mounted) return;
      _cache[key] = data;
    } catch (e) {
      debugPrint(e.toString());
    } finally {
      _loadingKeys.remove(key);
      if (mounted && tab == currentTab && sort == currentSort) {
        setState(() {});
      }
    }
  }

  /// Force-refetches just the tab/sort currently on screen, bypassing
  /// the "already cached" no-op in [_ensureTabLoaded] — that's what
  /// pull-to-refresh needs (re-hit the server even though this
  /// tab/sort's data is already cached), whereas prefetching and tab
  /// switches should keep no-oping like before. The old cached items
  /// stay on screen and visible the whole time, only getting replaced
  /// once the fresh data actually lands, so the list doesn't blank out
  /// mid-refresh the way it would if the cache entry were cleared first.
  Future<void> _refreshCurrentTab() async {
    final tab = currentTab;
    final sort = currentSort;
    final key = _cacheKey(tab, sort);

    if (_loadingKeys.contains(key)) return;
    _loadingKeys.add(key);

    try {
      final data = await _fetchTabData(tab, sort);
      if (!mounted) return;
      _cache[key] = data;
    } catch (e) {
      debugPrint(e.toString());
      // Left as whatever was cached before — a failed refresh shouldn't
      // wipe out a list that was already showing something.
    } finally {
      _loadingKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<List> _fetchTabData(MusicTab tab, MusicSort sort) async {
    switch (tab) {
      // Albums / Artists / Songs / Most Played / Playlists: the request
      // itself lives in LibraryFeeds.musicTab so the background prewarm
      // and this screen share one definition, one cache key, and one
      // in-flight request when they overlap — and the result is persisted
      // for the next launch.
      case MusicTab.albums:
      case MusicTab.artists:
      case MusicTab.songs:
      case MusicTab.mostPlayed:
      case MusicTab.playlists:
        return LibraryFeeds.musicTab(
          tab: tab.name,
          sort: sort.name,
          libraryId: musicLibraryId,
          sortQuery: MediaService.musicSortToQuery(sort),
        );

      case MusicTab.localFiles:
        // A local MediaStore query, not a Jellyfin call — musicLibraryId
        // doesn't apply and sortBy/sortOrder (Jellyfin query params) are
        // ignored. LocalMusicService returns its scan pre-sorted A–Z by
        // title, which covers MusicSort.az as-is; New is applied here by
        // sorting the same list on the 'DateAdded' each song carries,
        // latest first.
        final songs = await LocalMusicService.instance.scanAndGetSongs();
        if (sort == MusicSort.newest) {
          final sorted = List<Map<String, dynamic>>.from(songs);
          sorted.sort((a, b) {
            final aDate = (a['DateAdded'] as num?)?.toInt() ?? 0;
            final bDate = (b['DateAdded'] as num?)?.toInt() ?? 0;
            return bDate.compareTo(aDate);
          });
          return sorted;
        }
        return songs;
    }
  }

  Future<void> _playSongs(
      List songList, {
        int startIndex = 0,
      }) async {
    if (songList.isEmpty) return;

    // Mirrors the same "was something already playing" check used on the
    // album/artist/playlist detail screen — only jump into the full
    // player automatically when nothing was playing yet, otherwise just
    // let the mini player update in place.
    _searchFocusNode.unfocus();

    final wasAlreadyPlaying = PlayerManager.instance.currentItem != null;

    // Local songs need their own MediaItem builder (a plain file path,
    // no Jellyfin stream URL) — everything else about queueing/playing
    // is identical, so this is the only branch point in the whole
    // playback path.
    final queue = (songList.isNotEmpty && songList.first["IsLocal"] == true)
        ? LocalMusicService.mediaItemsFromList(songList)
        : MediaService.mediaItemsFromList(songList);

    if (!wasAlreadyPlaying) {
      // Pushes the player immediately with a loading preview instead of
      // waiting on playQueue() to actually open the stream first — same
      // pattern the video player already uses for "Play". playQueue()
      // below overwrites the preview with the real resolved item, and
      // any failure surfaces via the error overlay on AudioPlayerScreen
      // itself rather than a SnackBar back here.
      PlayerManager.instance.showLoadingPreview(queue[startIndex]);

      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(
          builder: (_) => const AudioPlayerScreen(),
        ),
      );

      await PlaybackService.playQueue(
        queue,
        startIndex: startIndex,
        source: PlaybackSource.unknown,
      );
      return;
    }

    // Already playing something, so there's no screen being pushed here
    // to show an error overlay on — surface a failure with a SnackBar
    // instead.
    await PlaybackService.playQueue(
      queue,
      startIndex: startIndex,
      source: PlaybackSource.unknown,
    );

    if (!mounted) return;

    final error = PlayerManager.instance.lastError.value;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error)),
      );
    }
  }

  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      focusNode: _searchFocusNode,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 13,
      ),
      decoration: InputDecoration(
        isDense: true,
        hintText: "Search...",
        hintStyle: const TextStyle(
          color: Colors.white54,
          fontSize: 13,
        ),
        prefixIcon: const Icon(
          Icons.search,
          color: Colors.white70,
          size: 18,
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 32,
          minHeight: 32,
        ),
        filled: true,
        fillColor: const Color(0xff252525),
        contentPadding: const EdgeInsets.symmetric(
          vertical: 8,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(30),
          borderSide: BorderSide.none,
        ),
      ),
      onChanged: _onSearchChanged,
    );
  }

  /// Landscape header: tab chips and sort chips collapse into two
  /// dropdown pills sharing a single row with the search field — same
  /// state and change-handlers as the portrait buildTab/buildSortButton
  /// rows above, just a more compact control so the grid gets the
  /// vertical space back. Mirrors the Movies screen's landscape row.
  Widget _buildLandscapeFiltersRow() {
    final sortValues = _sortOptionsForTab[currentTab] ?? const [MusicSort.az];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          SelectorDropdown<MusicTab>(
            label: _tabLabels[currentTab]!,
            leadingIcon: _tabIcons[currentTab],
            selectedValue: currentTab,
            options: _visibleTabs
                .map(
                  (tab) => DropdownOption(
                    value: tab,
                    label: _tabLabels[tab]!,
                    icon: _tabIcons[tab],
                  ),
                )
                .toList(),
            onSelected: _changeTab,
          ),

          const SizedBox(width: 10),

          SelectorDropdown<MusicSort>(
            label: _sortLabelFor(currentTab, currentSort),
            leadingIcon: Icons.sort_rounded,
            selectedValue: currentSort,
            options: sortValues
                .map(
                  (sort) => DropdownOption(
                    value: sort,
                    label: _sortLabelFor(currentTab, sort),
                  ),
                )
                .toList(),
            onSelected: (sort) {
              setState(() => currentSort = sort);
              _ensureTabLoaded(currentTab, sort);
            },
          ),

          const Spacer(),

          SizedBox(
            width: 180,
            height: 34,
            child: _buildSearchField(),
          ),
        ],
      ),
    );
  }

  /// Switches the active tab — shared by the portrait tab row's tap
  /// handler, the landscape mode dropdown, and swipe-to-switch, so all
  /// three ways of changing tabs reset sort/selection state and warm
  /// the cache identically instead of the logic drifting apart between
  /// three separate copies.
  void _changeTab(MusicTab tab) {
    setState(() {
      currentTab = tab;
      // Every tab defaults back to A–Z on switch, matching the sort
      // chips shown for it.
      currentSort = MusicSort.az;
      // Leaving the playlists tab drops any in-progress selection
      // rather than leaving it active but hidden underneath.
      _selectionMode = false;
      _selectedPlaylistIds.clear();
      _songSelect.clear();
    });
    _scrollToSelectedTabAfterFrame();

    // Paints instantly if _prefetchEverything already warmed this
    // combination; otherwise fetches just this one tab's data instead
    // of reloading all five lists like before.
    _ensureTabLoaded(tab, currentSort);
    // Quietly warm this tab's other sort chips too, so tapping
    // "New"/"Rating"/"Year" right after switching feels instant
    // instead of triggering a fresh request.
    _prefetchSortsForTab(tab);
  }

  /// Swipe axis: the same left-to-right order the tab row (buildTab)
  /// and its landscape dropdown already list tabs in, via
  /// _visibleTabs — so "On This Device" is only reachable by swipe
  /// exactly when it has a chip to begin with. Clamped at either end
  /// rather than wrapping around.
  void _swipeTab(int delta) {
    final tabs = _visibleTabs;
    final index = tabs.indexOf(currentTab);
    if (index == -1) return;

    final nextIndex = index + delta;
    if (nextIndex < 0 || nextIndex >= tabs.length) return;

    _changeTab(tabs[nextIndex]);
  }

  Widget buildTab(
      MusicTab tab,
      String title,
      IconData icon,
      ) {

    final selected = currentTab == tab;

    return Pressable(
      key: _tabKeys[tab],
      borderRadius: BorderRadius.circular(30),
      onTap: () => _changeTab(tab),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 10,
        ),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFFFC107)
              : const Color(0xff2A2A2A),
          borderRadius:
          BorderRadius.circular(30),
        ),
        child: Row(
          children: [

            Icon(
              icon,
              size: 18,
              color: selected
                  ? Colors.black
                  : Colors.white70,
            ),

            const SizedBox(width: 6),

            Text(
              title,
              style: TextStyle(
                color: selected
                    ? Colors.black
                    : Colors.white70,
                fontWeight: FontWeight.bold,
              ),
            )

          ],
        ),
      ),
    );
  }
  // Search field width in the sort-buttons+search row, as a fraction
  // of the row's own available width (clamped) rather than the flat
  // 150dp this used to be. A flat width assumed the Pixel 6 "smallest"
  // Display size canvas the screen was tuned against — at the default
  // Display size the same physical row reports less logical width, so
  // the fixed 150dp field left too little room for the sort buttons and
  // the last one (or two) sat cropped past the row's scrollable edge.
  // The buttons row itself now scales down to fit whatever's left (see
  // ScalingChipRow), but keeping the field's own width tunable and
  // slightly narrower on average means it doesn't need to lean on that
  // shrink as hard. Tune these three to change how the row splits
  // width between buttons and search. Mirrors movies_screen.dart's
  // identical fix for its SortChips+search row.
  static const double _kSearchWidthFraction = 0.32;
  static const double _kMinSearchWidth = 110;
  static const double _kMaxSearchWidth = 150;
  static const double _kButtonsSearchGap = 8;

  double _searchFieldWidth(double rowWidth) {
    // Same clamp() shape Responsive.emptyStateHeight already uses.
    return (rowWidth * _kSearchWidthFraction)
        .clamp(_kMinSearchWidth, _kMaxSearchWidth);
  }

  Widget buildSortButton(
      MusicSort sort,
      String title,
      ) {
    final selected = currentSort == sort;

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        borderRadius: BorderRadius.circular(30),
        onTap: () {
          setState(() {
            currentSort = sort;
          });

          // Only the active tab refetches — switching sort used to
          // reload all five tabs' data every time.
          _ensureTabLoaded(currentTab, sort);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 8,
          ),
          decoration: BoxDecoration(
            color: selected
                ? const Color(0xffD4AF37).withOpacity(.2)
                : Colors.transparent,
            border: Border.all(
              color: selected
                  ? const Color(0xffD4AF37)
                  : Colors.white12,
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            title,
            style: TextStyle(
              color: selected
                  ? const Color(0xffD4AF37)
                  : Colors.white60,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Aspect-scoped — only rebuilds this screen when device padding
    // itself changes (rotation, notch/gesture-area changes), never on
    // keyboard insets. See the `viewPadding` swap below for why that
    // distinction is the whole fix.
    final viewPadding = MediaQuery.paddingOf(context);

    return Scaffold(

      backgroundColor:
      const Color(0xff161616),

      // No bottom padding is added below (see the Padding replacing
      // SafeArea further down) — without that, the glass bottom nav bar
      // would have nothing behind it to blur, so it'd read as a flat
      // solid color instead of frosted glass. Each tab's list below adds
      // its own dynamic bottom padding instead, so content still clears
      // the bar without being kept from ever appearing behind it.
      // Tapping anywhere outside the search field dismisses its focus
      // (and the keyboard) so it deactivates until tapped again — the
      // opaque GestureDetector catches taps that land on empty space
      // between/around widgets, not just on other tappable ones.
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => FocusScope.of(context).unfocus(),
        // Was SafeArea(bottom: false) here. SafeArea's own build() calls
        // the *unscoped* MediaQuery.of(context) internally, which
        // subscribes it to every MediaQueryData field — including
        // viewInsets.bottom, which the framework updates on every single
        // frame while the on-screen keyboard is sliding open or closed
        // (this search field is what triggers it). Each of those frames
        // marked this SafeArea dirty and forced its *entire* child —
        // the tab row, sort chips, and the whole albums/songs/playlists
        // grid underneath, images included — to rebuild from scratch in
        // lockstep with the keyboard's own animation. That's what was
        // surfacing as the keyboard's slide dragging the bottom nav bar
        // and stuttering instead of gliding cleanly: two full-tree
        // rebuilds racing the same frame budget the keyboard's own
        // animation needed. A plain Padding using the aspect-scoped
        // `viewPadding` above gets the identical top/left/right safe-area
        // values (bottom was already excluded) but only rebuilds when
        // device padding itself actually changes, so this subtree is
        // completely inert while the keyboard animates — same fix
        // already applied to MainNavScreen's own shell for the same
        // symptom.
        child: Padding(
        padding: EdgeInsets.only(
          top: viewPadding.top,
          left: viewPadding.left,
          right: viewPadding.right,
        ),

        // LabelCollapseScope: the "Music" label slides away on scroll
        // down and returns on scroll up (see collapsing_screen_label.dart);
        // the tab row and sort/search row stay pinned. resetKey brings the
        // label back when another tab becomes visible.
        child: LabelCollapseScope(
        resetKey: currentTab,
        child: Column(

          children: [

            // 8 stays above the pinned rows even while the label is
            // collapsed; the other 7 of the old 15 top margin belongs
            // to the collapsing label (or, in the selection-bar
            // branches below, is added back so those bars sit exactly
            // where they always did and never collapse).
            const SizedBox(height: kCollapsedLabelTopGap),

            if (_selectionMode && currentTab == MusicTab.playlists) ...[
              const SizedBox(height: 7),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: _deletingPlaylists
                          ? null
                          : _exitPlaylistSelection,
                      icon: const Icon(Icons.close, color: Colors.white),
                    ),
                    Expanded(
                      child: Text(
                        "${_selectedPlaylistIds.length} selected",
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    _deletingPlaylists
                        ? const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 16),
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xffD4AF37),
                              ),
                            ),
                          )
                        : IconButton(
                            onPressed: _selectedPlaylistIds.isEmpty
                                ? null
                                : _confirmDeleteSelectedPlaylists,
                            icon: const DustbinIcon(color: Colors.redAccent),
                          ),
                  ],
                ),
              ),
              // Matches the tab-row-to-sort-row gap below (15).
              const SizedBox(height: 15),
            ]
            else if (_songSelect.active &&
                (currentTab == MusicTab.songs ||
                    currentTab == MusicTab.mostPlayed ||
                    currentTab == MusicTab.localFiles)) ...[
              const SizedBox(height: 7),
              SongSelectionBar(
                count: _songSelect.count,
                busy: _songSelect.busy,
                onClose: _exitSongSelection,
                onPlaySelected: _playSelectedSongs,
                onAddToQueue: _bulkAddSelectedSongsToQueue,
                // An on-device song is already on the phone and has no
                // Jellyfin item to download, so Download is hidden as
                // soon as any selected row is one — Remove takes its
                // place.
                onDownload: songsContainLocal(_selectedSongs)
                    ? null
                    : _bulkDownloadSelectedSongs,
                onAddToPlaylist: _bulkAddSelectedSongsToPlaylist,
                onDelete: songsContainLocal(_selectedSongs)
                    ? _bulkRemoveSelectedLocalSongs
                    : null,
                deleteLabel: "Remove from App",
              ),
              const SizedBox(height: 15),
            ]
            else
              // Matches the tab-row-to-sort-row gap below (15) instead
              // of its own larger value, so the label doesn't sit
              // noticeably further from the tab row than the tab row
              // sits from the sort/search row under it. That gap is
              // part of the collapsing block.
              const CollapsibleLabel(
                topPadding: 7,
                bottomPadding: 10,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: 20),
                  child: Align(
                    alignment:
                    Alignment.centerLeft,
                    child: Text(
                      "Music",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight:
                        FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ),

            if (Responsive.isLandscape(context))
              // Landscape: the tab row and sort-chip row collapse into
              // two dropdown pills sharing a single row with the
              // search field — same state and handlers as the
              // portrait tabs/chips below, just a more compact control
              // so the grid gets the vertical space back. Matches the
              // Movies screen's landscape header for consistency.
              _buildLandscapeFiltersRow()
            else ...[

            SizedBox(

              height: 48,

              child: ListView(

                controller: _tabScrollController,

                scrollDirection:
                Axis.horizontal,

                padding:
                const EdgeInsets.symmetric(
                    horizontal: 16),

                children: [

                  buildTab(
                    MusicTab.albums,
                    "Albums",
                    Icons.album,
                  ),

                  const SizedBox(width: 10),

                  buildTab(
                    MusicTab.artists,
                    "Artists",
                    Icons.person,
                  ),

                  const SizedBox(width: 10),

                  buildTab(
                    MusicTab.songs,
                    "Songs",
                    Icons.music_note,
                  ),

                  const SizedBox(width: 10),

                  buildTab(
                    MusicTab.playlists,
                    "Playlists",
                    Icons.queue_music,
                  ),

                  const SizedBox(width: 10),

                  buildTab(
                    MusicTab.mostPlayed,
                    "Most Played",
                    Icons.trending_up,
                  ),

                  if (LocalMusicService.instance.enabled) ...[
                    const SizedBox(width: 10),
                    buildTab(
                      MusicTab.localFiles,
                      "On This Device",
                      Icons.smartphone,
                    ),
                  ],

                ],
              ),
            ),

            const SizedBox(height: 8),

            Padding(
              padding: const EdgeInsets.only(left: 16, right: 16),
              // LayoutBuilder so the search field's width (and, in
              // turn, how much room the sort buttons have left) is
              // derived from this row's *actual* available width on
              // this device/Display-size setting instead of a flat
              // constant — see _searchFieldWidth's doc comment above.
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final searchWidth = _searchFieldWidth(constraints.maxWidth);

                  return Row(
                    children: [

                      // ScalingChipRow (FittedBox(scaleDown) under the
                      // hood) instead of the old fixed-height
                      // horizontal ListView: that only ever looked
                      // right at the Pixel 6 "smallest" Display size
                      // this screen was tuned against — at the default
                      // Display size there wasn't enough logical width
                      // left for every button, and the last one sat
                      // cropped past the row's scrollable edge instead
                      // of requiring a scroll. Scaling the whole row
                      // down keeps every button fully visible without
                      // that scroll. See ScalingChipRow's doc comment
                      // for the full rationale.
                      Expanded(
                        child: ScalingChipRow(
                          children: [

                            if (currentTab == MusicTab.albums) ...[
                              buildSortButton(MusicSort.az, "A–Z"),
                              buildSortButton(MusicSort.newest, "New"),
                              buildSortButton(MusicSort.rating, "Rating"),
                              buildSortButton(MusicSort.year, "Year"),
                            ],

                            if (currentTab == MusicTab.artists) ...[
                              buildSortButton(MusicSort.az, "A–Z"),
                              buildSortButton(MusicSort.newest, "New"),
                            ],

                            if (currentTab == MusicTab.songs) ...[
                              buildSortButton(MusicSort.az, "A–Z"),
                              buildSortButton(MusicSort.newest, "New"),
                              buildSortButton(MusicSort.album, "Album"),
                            ],

                            if (currentTab == MusicTab.playlists) ...[
                              buildSortButton(MusicSort.az, "A–Z"),
                              buildSortButton(MusicSort.newest, "New"),
                            ],

                            if (currentTab == MusicTab.mostPlayed) ...[
                              buildSortButton(MusicSort.az, "All Time"),
                            ],

                            if (currentTab == MusicTab.localFiles) ...[
                              buildSortButton(MusicSort.az, "A–Z"),
                              buildSortButton(MusicSort.newest, "New"),
                            ],

                          ],
                        ),
                      ),

                      const SizedBox(width: _kButtonsSearchGap),

                      SizedBox(
                        width: searchWidth,
                        height: 36,
                        child: _buildSearchField(),
                      ),

                    ],
                  );
                },
              ),
            ),

            ],

            // Portrait: 5 between the sort/search row and the grid;
            // landscape: 8.
            SizedBox(height: Responsive.isLandscape(context) ? 8 : 5),

            Expanded(
              child: loading
                  ? const Center(
                child: CircularProgressIndicator(
                  color: Color(0xffD4AF37),
                ),
              )
                  : CategorySwipeSwitcher(
                categoryKey: currentTab,
                onSwipeNext: () => _swipeTab(1),
                onSwipePrevious: () => _swipeTab(-1),
                child: ResistiveRefresh(
                onRefresh: _refreshCurrentTab,
                color: const Color(0xffD4AF37),
                backgroundColor: const Color(0xff232323),
                child: FadeScrollbar(
                  controller: _contentScrollController,
                  child: buildContent(),
                ),
              ),
              ),
            )

          ],
        ),
        ),
        ),
      ),
    );
  }

  // Every "nothing to show" branch below used to just return a bare
  // Center(...) as ResistiveRefresh/RefreshIndicator's direct child. A
  // Center on its own contains no Scrollable, so there was nothing for
  // the pull gesture to attach to — pulling down on an empty tab, or on
  // a search with no results, silently did nothing. Routing every empty
  // state through a real (if minimal) scrollable, same as Favorites'
  // _buildEmptyState/_buildError, keeps the refresh gesture live no
  // matter what's currently on screen.
  Widget _scrollableEmpty(Widget child) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        SizedBox(
          height: MediaQuery.sizeOf(context).height * .6,
          child: child,
        ),
      ],
    );
  }

  Widget buildContent() {
    final items = _filteredItems;

    // BUGFIX (red Flutter error screen on Artists / Songs / Most Played /
    // On This Device, mostly while casting): the per-tab controller must be
    // captured HERE, once, for the tab this content was built for — not
    // read through the `_contentScrollController` getter inside the
    // builder closures below. CategorySwipeSwitcher (AnimatedSwitcher)
    // keeps the outgoing tab mounted for ~220ms, and its nested
    // ValueListenableBuilder / BottomClearanceBuilder closures re-run
    // whenever PlayerManager's notifiers fire (constantly during casting).
    // Re-running the getter then resolved to the *incoming* tab's
    // controller, so the fading-out list and the new list were attached to
    // the same ScrollController ("attached to multiple scroll views") and
    // FadeScrollbar's `controller.position` threw. Re-clicking the tab
    // rebuilt after the old list was gone, which is why the error
    // disappeared on the second tap.
    final scrollController = _contentScrollController;

    // Scoped to just the grid/list area — the header, tabs, and sort
    // chips stay fully interactive while a not-yet-cached tab loads,
    // instead of the whole screen blanking out like it used to.
    if (_currentTabLoading && items.isEmpty) {
      return _scrollableEmpty(
        const Center(
          child: CircularProgressIndicator(
            color: Color(0xffD4AF37),
          ),
        ),
      );
    }

    if (items.isEmpty && search.isNotEmpty) {
      return _scrollableEmpty(
        const Center(
          child: EmptyState(
            icon: Icons.search_off,
            title: "No results found",
            subtitle: "Try a different title or artist name.",
          ),
        ),
      );
    }

    // Genuinely empty library for this tab (not a search miss) — each
    // tab gets its own icon/copy instead of silently rendering a blank
    // grid, matching Downloads/Favorites' empty-content indicators.
    if (items.isEmpty) {
      switch (currentTab) {
        case MusicTab.albums:
          return _scrollableEmpty(
            const Center(
              child: EmptyState(
                icon: Icons.album_outlined,
                title: "No albums fetched",
                subtitle: "Albums from your music library will show up here.",
              ),
            ),
          );
        case MusicTab.artists:
          return _scrollableEmpty(
            const Center(
              child: EmptyState(
                icon: Icons.person_outline,
                title: "No artists fetched",
                subtitle: "Artists from your music library will show up here.",
              ),
            ),
          );
        case MusicTab.songs:
          return _scrollableEmpty(
            const Center(
              child: EmptyState(
                icon: Icons.music_note_outlined,
                title: "No songs fetched",
                subtitle: "Songs from your music library will show up here.",
              ),
            ),
          );
        case MusicTab.playlists:
          return _scrollableEmpty(
            const Center(
              child: EmptyState(
                icon: Icons.queue_music_outlined,
                title: "No playlists yet",
                subtitle: "Playlists you create or save will show up here.",
              ),
            ),
          );
        case MusicTab.mostPlayed:
          return _scrollableEmpty(
            const Center(
              child: EmptyState(
                icon: Icons.trending_up,
                title: "No most played songs",
                subtitle: "Songs you listen to will start showing up here.",
              ),
            ),
          );
        case MusicTab.localFiles:
          return _scrollableEmpty(
            const Center(
              child: EmptyState(
                icon: Icons.smartphone,
                title: "No local songs found",
                subtitle: "Audio files on your device will show up here.",
              ),
            ),
          );
      }
    }

    switch (currentTab) {

      case MusicTab.albums:

        // LayoutBuilder (not MediaQuery) for the width that feeds the
        // cell-height calc below — in landscape the nav rail eats into
        // this widget's own available width, and MediaQuery's device
        // width wouldn't reflect that.
        return LayoutBuilder(
          builder: (context, constraints) {
            final crossAxisCount = _getGridColumns(context);
            final cellWidth =
                _squareCardCellWidth(constraints.maxWidth, crossAxisCount);

            // BottomClearanceBuilder rather than a one-shot
            // BottomClearance.of(context) here: this GridView isn't
            // wrapped in anything else that listens to PlayerManager (no
            // ValueListenableBuilder like the Songs/Most Played/Local
            // tabs below), and this whole tab can sit mounted-but-hidden
            // in MainNavScreen's IndexedStack while playback starts on
            // another tab — without its own listener, the padding would
            // stay stuck at whatever it was the last time this widget
            // happened to rebuild for an unrelated reason.
            return BottomClearanceBuilder(
              builder: (context, bottomClearance) => GridView.builder(
              controller: scrollController,

              // A GridView/ListView that doesn't fill the viewport isn't
              // "scrollable" by default, so ResistiveRefresh's drag never
              // gets a scroll notification to grab onto — pull-to-refresh
              // silently did nothing on any tab with a small library.
              // AlwaysScrollableScrollPhysics keeps the pull gesture live
              // no matter how few items are in it (same fix as the empty
              // states via _scrollableEmpty above).
              physics: const AlwaysScrollableScrollPhysics(),

              padding: EdgeInsets.fromLTRB(
                16, 16, 16,
                16 + MediaQuery.paddingOf(context).bottom + bottomClearance,
              ),

              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisExtent: _squareCardMainAxisExtent(
                  constraints.maxWidth,
                  crossAxisCount,
                ),
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),

              itemCount: items.length,

              itemBuilder: (_, i) {

                return AlbumCard(
                  album: items[i],
                  decodeWidth: cellWidth,
                  onTap: () => _openDetail(
                    MusicDetailScreen(
                      itemId: items[i]["Id"],
                      initialItem: Map<String, dynamic>.from(items[i]),
                    ),
                  ),
                );

              },

              ),
            );
          },
        );

      case MusicTab.artists:

        return BottomClearanceBuilder(
          builder: (context, bottomClearance) => GridView.builder(
          controller: scrollController,

          physics: const AlwaysScrollableScrollPhysics(),

          padding: EdgeInsets.fromLTRB(
            16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom + bottomClearance,
          ),

          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(

            crossAxisCount: _getGridColumns(context),

            childAspectRatio: .8,

            crossAxisSpacing: 12,

            mainAxisSpacing: 20,

          ),

          itemCount: items.length,

          itemBuilder: (_, i) {

            return ArtistCard(
              artist: items[i],
              onTap: () => _openDetail(
                MusicDetailScreen(
                  itemId: items[i]["Id"],
                  initialItem: Map<String, dynamic>.from(items[i]),
                ),
              ),
            );
          },

          ),
        );

      case MusicTab.songs:

        return ValueListenableBuilder<MediaItem?>(
          valueListenable: PlayerManager.instance.currentItemNotifier,
          builder: (context, currentItem, _) {
            return ListView.builder(
              controller: scrollController,
              // Build rows (and so start their artwork) a screen-height
              // ahead of the viewport so art is ready before a row
              // scrolls into view instead of arriving after its text.
              cacheExtent: MediaQuery.sizeOf(context).height,

              physics: const AlwaysScrollableScrollPhysics(),

              padding: EdgeInsets.fromLTRB(
                10, 10, 10, 10 + MediaQuery.paddingOf(context).bottom + BottomClearance.of(context),
              ),

              itemCount: items.length,

              itemBuilder: (_, i) {

                final song = items[i];
                final id = song["Id"].toString();
                final selected = _songSelect.isSelected(id);

                return SongRow(
                  song: song,
                  playing: currentItem != null &&
                      currentItem.id == song["Id"],
                  showDownloadStatus: true,
                  selectionMode: _songSelect.active,
                  selected: selected,
                  onLongPress: _songSelect.active
                      ? null
                      : () => _enterSongSelection(id),
                  onTap: _songSelect.active
                      ? () => _toggleSongSelection(id)
                      : () => _playSongs(items, startIndex: i),
                );

              },

            );
          },
        );

      case MusicTab.playlists:

        // Same LayoutBuilder-driven cell-height calc as the Albums
        // grid above, for the same reason (landscape's nav rail).
        return LayoutBuilder(
          builder: (context, constraints) {
            final crossAxisCount = _getGridColumns(context);

            // See the Albums grid's identical comment above — this tab
            // has no listener of its own on PlayerManager either.
            return BottomClearanceBuilder(
              builder: (context, bottomClearance) => GridView.builder(
              controller: scrollController,

              physics: const AlwaysScrollableScrollPhysics(),

              padding: EdgeInsets.fromLTRB(
                16, 16, 16,
                16 + MediaQuery.paddingOf(context).bottom + bottomClearance,
              ),

              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(

                crossAxisCount: crossAxisCount,

                mainAxisExtent: _squareCardMainAxisExtent(
                  constraints.maxWidth,
                  crossAxisCount,
                ),

                crossAxisSpacing: 12,

                mainAxisSpacing: 12,

              ),

              itemCount: items.length,

              itemBuilder: (_, i) {

                final id = items[i]["Id"].toString();
                final selected = _selectedPlaylistIds.contains(id);

                return PlaylistCard(
                  playlist: items[i],
                  selectionMode: _selectionMode,
                  selected: selected,
                  onLongPress: _selectionMode
                      ? null
                      : () => _enterPlaylistSelection(id),
                  onTap: _selectionMode
                      ? () => _togglePlaylistSelection(id)
                      : () => _openDetail(
                            MusicDetailScreen(
                              itemId: items[i]["Id"],
                              initialItem: Map<String, dynamic>.from(items[i]),
                            ),
                          ),
                );

              },

              ),
            );
          },
        );

      case MusicTab.mostPlayed:

        return ValueListenableBuilder<MediaItem?>(
          valueListenable: PlayerManager.instance.currentItemNotifier,
          builder: (context, currentItem, _) {
            return ListView.builder(
              controller: scrollController,
              // Build rows (and so start their artwork) a screen-height
              // ahead of the viewport so art is ready before a row
              // scrolls into view instead of arriving after its text.
              cacheExtent: MediaQuery.sizeOf(context).height,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                10, 10, 10, 10 + MediaQuery.paddingOf(context).bottom + BottomClearance.of(context),
              ),
              itemCount: items.length,
              itemBuilder: (_, i) {
                final song = items[i];
                final id = song["Id"].toString();
                final selected = _songSelect.isSelected(id);

                return SongRow(
                  song: song,
                  playing: currentItem != null &&
                      currentItem.id == song["Id"],
                  showPlayCount: true,
                  showDownloadStatus: true,
                  selectionMode: _songSelect.active,
                  selected: selected,
                  onLongPress: _songSelect.active
                      ? null
                      : () => _enterSongSelection(id),
                  onTap: _songSelect.active
                      ? () => _toggleSongSelection(id)
                      : () => _playSongs(items, startIndex: i),
                );
              },
            );
          },
        );

      case MusicTab.localFiles:

        // Multi-select works here too, minus Download (nothing to
        // download — the file is already on the device), with Remove
        // from App in its place. Playlists accept these rows via
        // LocalPlaylistService, which keeps them in the app's own
        // storage since the server can't hold them.
        return ValueListenableBuilder<MediaItem?>(
          valueListenable: PlayerManager.instance.currentItemNotifier,
          builder: (context, currentItem, _) {
            return ListView.builder(
              controller: scrollController,
              // Build rows (and so start their artwork) a screen-height
              // ahead of the viewport so art is ready before a row
              // scrolls into view instead of arriving after its text.
              cacheExtent: MediaQuery.sizeOf(context).height,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                10, 10, 10, 10 + MediaQuery.paddingOf(context).bottom + BottomClearance.of(context),
              ),
              itemCount: items.length,
              itemBuilder: (_, i) {
                final song = items[i];
                final id = song["Id"].toString();
                final selected = _songSelect.isSelected(id);

                return SongRow(
                  song: song,
                  playing: currentItem != null &&
                      currentItem.id == song["Id"],
                  showGoToAlbum: false,
                  selectionMode: _songSelect.active,
                  selected: selected,
                  onLongPress: _songSelect.active
                      ? null
                      : () => _enterSongSelection(id),
                  onTap: _songSelect.active
                      ? () => _toggleSongSelection(id)
                      : () => _playSongs(items, startIndex: i),
                  onRemovedFromApp: () =>
                      _removeLocalSongFromCache(song["Id"].toString()),
                );
              },
            );
          },
        );

    }

  }

}
