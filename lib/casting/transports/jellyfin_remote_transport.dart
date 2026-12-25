import 'dart:async';

import '../../player/models/media_item.dart';
import '../../services/jellyfin_services/jellyfin_client.dart';
import '../default_subtitle.dart';
import '../models/cast_capability.dart';
import '../models/cast_device.dart';
import '../models/cast_session.dart';
import '../models/cast_states.dart';
import 'cast_transport.dart';
import 'closed_caption_capable.dart';

/// Casts to another live Jellyfin client session (the official Android TV
/// app, another Nemesis install, etc.) by driving Jellyfin's own
/// `/Sessions` remote-control API — no new auth path, no media URL
/// construction on our side. Per the Phase 2 architecture doc: we hand the
/// target session an `ItemId` and it resolves/streams the media itself.
///
/// Reuses [JellyfinClient.dio] directly, exactly as Phase 2 specified —
/// this is the ONLY transport that talks to the existing Jellyfin
/// plumbing; Google Cast and Nemesis Native (Phases 5/6) don't touch it.
///
/// **State-sync note (see PHASE4 handoff):** this implementation polls
/// `/Sessions` every few seconds rather than subscribing to Jellyfin's
/// `/socket` WebSocket push events. The Phase 2 doc recommended the
/// socket as the preferred approach with polling as a fallback; polling
/// was chosen here as the correct-and-verifiable first cut, with the
/// socket-based upgrade flagged as follow-up work rather than shipped
/// without the ability to test it end-to-end in this environment.
class JellyfinRemoteTransport
    implements CastTransport, ClosedCaptionCapableTransport {
  @override
  CastTransportKind get kind => CastTransportKind.jellyfinRemote;

  /// [CastDevice.id] namespace for every device this transport produces —
  /// e.g. `jellyfinRemote:3f9a1c...`. The suffix is the live Jellyfin
  /// session's own `Id`, which is tied to that session's connection and
  /// is NOT a stable per-device identifier the way a future Nemesis
  /// Native `DeviceId` would be (see Phase 2 §4) — reconnecting the same
  /// physical TV can produce a new session Id. Acceptable for Phase 4:
  /// no cross-transport merge exists yet for this device to participate
  /// in, and the device picker only needs the id to be stable for the
  /// lifetime of one discovery pass, not across app restarts.
  static const _idPrefix = 'jellyfinRemote:';

  static const _discoveryPollInterval = Duration(seconds: 5);
  static const _sessionSyncInterval = Duration(seconds: 3);

  // QUEUE TOP-UP: the receiver's own internal queue only ever holds
  // whatever batch loadQueue()/[_appendMoreToQueue] last sent it (capped
  // at [_maxQueueItems] per request — see loadQueue()'s own doc comment
  // on why that cap exists). [_remoteQueueFull] is the *complete*,
  // already-rotated local queue [loadQueue] was called with — the same
  // ordering PlaybackQueue.instance holds, just kept here too so this
  // transport can work out what still hasn't been handed to the
  // receiver yet. [_remoteQueueSent] is how many items (from the front
  // of that list) have actually been sent so far. Both are reset to
  // null/0 by [load] (single-item play, no queue at all) and
  // [disconnect], and replaced wholesale by the next [loadQueue] call —
  // there's only ever one active queue-casting session at a time, so
  // these don't need to be keyed by session id.
  List<MediaItem>? _remoteQueueFull;
  int _remoteQueueSent = 0;

  // CASTING FIX (miniplayer disappears / needs a second Play tap when
  // switching items mid-session): [load]/[loadQueue] set playbackState
  // to `.loading` and currentItem to the new item immediately, so the
  // UI reflects the switch right away — but the session-sync poll below
  // runs independently every [_sessionSyncInterval] and can land while
  // the *target* session is still mid-transition: Jellyfin briefly
  // reports no `NowPlayingItem` at all between the old item being torn
  // down server-side and the new one actually starting on the receiver.
  // Before this fix, that poll's "nothing playing" snapshot clobbered
  // the just-set optimistic state straight back to `.idle` with
  // `currentItem = null` — which is exactly the miniplayer vanishing,
  // and why the receiver's own subsequent "now playing" report only
  // seemed to take effect once the person tapped Play again (that tap's
  // togglePlayPause() forced a fresh, correct state, papering over the
  // poll that had wrongly reset things). Tracking when a load was last
  // issued lets [_applySessionState] tell "genuinely stopped" apart
  // from "still catching up to a load we just sent" and ignore the
  // latter instead of acting on it.
  DateTime? _lastLoadIssuedAt;
  static const _loadSettleGrace = Duration(seconds: 8);
  bool _topUpInFlight = false;

  // How many items go out per request — matches loadQueue()'s own cap,
  // since the same URL-length ceiling applies to a top-up PlayLast
  // request as it does to the original PlayNow one.
  static const _maxQueueItems = 200;

  // Trigger the next top-up once the receiver's reported now-playing
  // item is this close to the end of what's already been sent — e.g. at
  // 20 songs to go, there's still a comfortable margin for the ~3s poll
  // cadence and the append request itself to land before the receiver
  // could actually run out and stop advancing.
  static const _topUpThreshold = 20;

  StreamController<List<CastDevice>>? _discoveryController;
  Timer? _discoveryTimer;

  Timer? _syncTimer;

  @override
  Stream<List<CastDevice>> discover() {
    // A fresh call (CastManager.acquireDiscovery -> _startDiscovery calls
    // this again on every discovery re-acquire) replaces whatever ran
    // before rather than layering timers.
    _discoveryTimer?.cancel();
    unawaited(_discoveryController?.close());

    final controller = StreamController<List<CastDevice>>.broadcast();
    _discoveryController = controller;

    Future<void> poll() async {
      if (controller.isClosed) return;
      try {
        final devices = await _fetchDevices();
        if (!controller.isClosed) controller.add(devices);
      } catch (_) {
        // A single missed poll (transient network blip, server briefly
        // unreachable) shouldn't tear down discovery — the next tick
        // just tries again. CastManager only ever sees the devices list
        // as of the last successful tick.
      }
    }

    unawaited(poll());
    _discoveryTimer = Timer.periodic(_discoveryPollInterval, (_) => poll());

    return controller.stream;
  }

  @override
  Future<void> stopDiscovery() async {
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
    await _discoveryController?.close();
    _discoveryController = null;
  }

  Future<List<CastDevice>> _fetchDevices() async {
    final response = await JellyfinClient.dio.get('/Sessions');
    if (response.statusCode != 200) return const [];

    final sessions = List<dynamic>.from(response.data ?? const []);
    final ownDeviceId = JellyfinClient.deviceId;

    final devices = <CastDevice>[];
    for (final raw in sessions) {
      if (raw is! Map) continue;
      final session = Map<String, dynamic>.from(raw);

      // Never list this exact install as something it could cast to.
      if (session['DeviceId'] == ownDeviceId) continue;

      // Per the master prompt: "Only expose controls that the target
      // actually supports" — a session that doesn't support remote
      // control at all isn't a valid cast target, not even to show in
      // the picker as unreachable.
      if (session['SupportsRemoteControl'] != true) continue;

      final id = session['Id']?.toString();
      if (id == null || id.isEmpty) continue;

      devices.add(_deviceFromSession(id, session));
    }
    return devices;
  }

  CastDevice _deviceFromSession(String sessionId, Map<String, dynamic> session) {
    final capability = CastCapability.fromJellyfinSession(
      List<dynamic>.from(session['SupportedCommands'] ?? const []),
      // Play/pause/seek/stop/next/previous are gated on this session-level
      // flag, not on SupportedCommands — see the factory's own doc comment
      // for why (`SupportedCommands` never actually lists these).
      supportsMediaControl: session['SupportsMediaControl'] == true,
    );

    final deviceName = (session['DeviceName'] as String?)?.trim();
    final client = (session['Client'] as String?)?.trim();
    final userName = (session['UserName'] as String?)?.trim();

    return CastDevice(
      id: '$_idPrefix$sessionId',
      displayName: (deviceName != null && deviceName.isNotEmpty)
          ? deviceName
          : (client != null && client.isNotEmpty ? client : 'Jellyfin client'),
      // Shown as secondary text in the device picker (Phase 7) — the
      // client app name (e.g. "Jellyfin for Android TV"), when it's not
      // already the primary label.
      roomOrGroup: (deviceName != null && deviceName.isNotEmpty) ? client : null,
      transports: {CastTransportKind.jellyfinRemote: capability},
      // Casting Phase 12: a Jellyfin Remote target is another live
      // Jellyfin session, which can genuinely be signed in as someone
      // other than whoever's casting from this phone — worth showing so
      // the person doesn't accidentally hand playback to a session
      // that's, say, still logged in as a kid's profile.
      userName: (userName != null && userName.isNotEmpty) ? userName : null,
    );
  }

  String _sessionIdOf(CastDevice device) {
    if (!device.id.startsWith(_idPrefix)) {
      throw StateError(
        'JellyfinRemoteTransport was handed a non-Jellyfin-Remote device: '
        '${device.id}',
      );
    }
    return device.id.substring(_idPrefix.length);
  }

  Future<Map<String, dynamic>?> _fetchSessionById(String sessionId) async {
    final response = await JellyfinClient.dio.get('/Sessions');
    if (response.statusCode != 200) return null;

    final sessions = List<dynamic>.from(response.data ?? const []);
    for (final raw in sessions) {
      if (raw is! Map) continue;
      final session = Map<String, dynamic>.from(raw);
      if (session['Id']?.toString() == sessionId) return session;
    }
    return null;
  }

  @override
  Future<CastSession> connect(CastDevice device) async {
    final sessionId = _sessionIdOf(device);

    // A device from a discovery tick a few seconds ago may already have
    // disconnected — verify it's still live and pull its current
    // SupportedCommands before committing to it, rather than trusting
    // the possibly-stale snapshot the picker was built from.
    final match = await _fetchSessionById(sessionId);
    if (match == null) {
      throw Exception('${device.displayName} is no longer available.');
    }

    final freshDevice = _deviceFromSession(sessionId, match);

    final session = CastSession(
      device: device.copyWith(
        transports: freshDevice.transports,
        userName: freshDevice.userName,
      ),
      transportKind: CastTransportKind.jellyfinRemote,
      initialConnectionState: CastConnectionState.connected,
    );

    _applySessionState(session, match);
    _startStateSync(session, sessionId);

    return session;
  }

  @override
  Future<void> disconnect(CastSession session) async {
    _syncTimer?.cancel();
    _syncTimer = null;
    _remoteQueueFull = null;
    _remoteQueueSent = 0;
    _topUpInFlight = false;
    _lastLoadIssuedAt = null;
    // Nothing to tear down server-side: a Jellyfin Remote "connection" is
    // just choosing which already-existing session to send commands to,
    // not a session this transport opened itself.
  }

  void _startStateSync(CastSession session, String sessionId) {
    _syncTimer?.cancel();

    _syncTimer = Timer.periodic(_sessionSyncInterval, (timer) async {
      try {
        final match = await _fetchSessionById(sessionId);
        if (match == null) {
          // The target went away — app closed on the TV, network drop,
          // user logged out that session, etc. Surface it rather than
          // silently going stale.
          timer.cancel();
          session.playbackState.value = CastPlaybackState.error;
          session.connectionState.value = CastConnectionState.error;
          session.lastError.value = '${session.device.displayName} disconnected.';
          return;
        }
        _applySessionState(session, match);
      } catch (_) {
        // Transient network error on this tick — keep the last known
        // state and try again on the next one rather than flipping to
        // .error over a single missed poll.
      }
    });
  }

  /// DEFAULT SUBTITLE: remembers which items already got their default
  /// subtitle on the receiver — see [AutoSubtitleTracker].
  final AutoSubtitleTracker _autoSubtitle = AutoSubtitleTracker();

  int? _startSubtitleIndexFor(MediaItem item) => castStartSubtitleIndex(item);

  void _applySessionState(CastSession session, Map<String, dynamic> raw) {
    final playState = Map<String, dynamic>.from(raw['PlayState'] ?? const {});
    final nowPlaying = raw['NowPlayingItem'];

    if (nowPlaying is! Map) {
      // CASTING FIX: see [_lastLoadIssuedAt]'s doc comment above — a
      // "nothing playing" snapshot within a few seconds of a load we
      // just sent is almost certainly the receiver still catching up
      // (old item torn down, new one not yet reported), not a real
      // stop/disconnect. Skip this tick entirely rather than clobbering
      // the optimistic `.loading` state [load]/[loadQueue] already set
      // — the next poll (or the receiver's own report once it catches
      // up) will apply the real state correctly either way.
      final since = _lastLoadIssuedAt;
      if (since != null && DateTime.now().difference(since) < _loadSettleGrace) {
        return;
      }
      session.playbackState.value = CastPlaybackState.idle;
      session.currentItem.value = null;
      session.reportPosition(Duration.zero);
      session.duration.value = Duration.zero;
    } else {
      // A real report has landed — whatever it says, it's authoritative
      // and no longer needs the just-issued-load grace period above.
      _lastLoadIssuedAt = null;
      final isPaused = playState['IsPaused'] == true;
      session.playbackState.value =
          isPaused ? CastPlaybackState.paused : CastPlaybackState.playing;

      final positionTicks = (playState['PositionTicks'] as num?)?.toInt() ?? 0;
      // SMOOTH-SEEK-BAR FIX: this poll only lands every
      // _sessionSyncInterval (3s) — reportPosition() feeds it to the
      // session's local interpolator instead of writing position.value
      // straight through, so the seek bar keeps advancing smoothly in
      // between polls instead of hopping forward every 3 seconds.
      session.reportPosition(Duration(microseconds: positionTicks ~/ 10));

      final runtimeTicks = (nowPlaying['RunTimeTicks'] as num?)?.toInt() ?? 0;
      session.duration.value = Duration(microseconds: runtimeTicks ~/ 10);

      // QUEUE TOP-UP: this used to be the one place `session.currentItem`
      // was never actually kept in sync with what the receiver is really
      // playing — it only ever got set by load()/loadQueue() themselves,
      // so the moment the receiver advanced to the next song under its
      // own steam (natural end-of-track, or a NextTrack/PreviousTrack
      // command), every "now playing" indicator in the app silently
      // froze on whatever was first sent. Matching the reported item's
      // Id against our own already-rotated full queue fixes that — and
      // is also exactly what's needed to know how far the receiver has
      // actually gotten, so the queue can be topped up before it runs
      // dry instead of guessing off local playback progress that isn't
      // even happening on this device.
      final nowPlayingId = nowPlaying['Id']?.toString();
      final fullQueue = _remoteQueueFull;

      if (nowPlayingId != null && fullQueue != null) {
        final index = fullQueue.indexWhere((i) => i.id == nowPlayingId);

        if (index != -1) {
          session.currentItem.value = fullQueue[index];

          final remaining = fullQueue.length - _remoteQueueSent;
          final sentSoFar = _remoteQueueSent;
          final distanceFromEndOfSent = sentSoFar - 1 - index;

          // Repeat-one loops the same single song forever — the
          // receiver never actually advances further into the queue,
          // so there's nothing to top up regardless of how close that
          // one song's index sits to the end of what's been sent.
          final repeatingOne =
              session.repeatModeNotifier.value == CastRepeatMode.one;

          if (!repeatingOne &&
              remaining > 0 &&
              distanceFromEndOfSent <= _topUpThreshold &&
              !_topUpInFlight) {
            unawaited(_appendMoreToQueue(session));
          }
        }
      }
    }

    final volumeLevel = playState['VolumeLevel'];
    if (volumeLevel is num) {
      session.volume.value = volumeLevel.clamp(0, 100) / 100.0;
    }

    final audioIndex = playState['AudioStreamIndex'];
    if (audioIndex is int) session.activeAudioTrackId.value = audioIndex;

    final subtitleIndex = playState['SubtitleStreamIndex'];
    if (subtitleIndex is int) session.activeSubtitleTrackId.value = subtitleIndex;

    // DEFAULT SUBTITLE: the start index sent with the load is only a
    // request — a receiver may ignore it, and items the receiver advances
    // to by itself never got one. The first time an item is seen playing
    // without any subtitle, switch its default one on (once; a later Off
    // or pick is never overridden).
    if (nowPlaying is Map &&
        session.capability.subtitleTrackSelection &&
        (session.playbackState.value == CastPlaybackState.playing ||
            session.playbackState.value == CastPlaybackState.paused)) {
      final applyIndex = _autoSubtitle.indexToApply(
        playingId: nowPlaying['Id']?.toString(),
        item: session.currentItem.value,
        reportedSubtitleIndex: subtitleIndex is int ? subtitleIndex : null,
      );
      if (applyIndex != null) {
        session.activeSubtitleTrackId.value = applyIndex;
        unawaited(
          selectSubtitleTrack(session, applyIndex).catchError((_) {}),
        );
      }
    }

    // Casting Phase 12: Jellyfin's PlayState carries the target
    // session's actual repeat mode, so — unlike shuffle below — this one
    // doesn't have to stay purely optimistic; every poll tick true's it
    // up against what the target itself reports, the same way
    // position/duration already do above.
    final repeatMode = playState['RepeatMode'] as String?;
    if (repeatMode != null) {
      session.repeatModeNotifier.value = switch (repeatMode) {
        'RepeatAll' => CastRepeatMode.all,
        'RepeatOne' => CastRepeatMode.one,
        _ => CastRepeatMode.off,
      };
    }
    // No equivalent `PlayState` field exists for shuffle — Jellyfin's
    // remote-control API only exposes it as a fire-and-forget command
    // (`SetShuffleQueue`, see [setShuffle] below), not a queryable
    // session property — so `shuffleNotifier` stays whatever
    // `CastManager.toggleShuffle()` last set it to rather than being
    // corrected here.
  }

  @override
  Future<void> load(
    CastSession session,
    MediaItem item, {
    Duration startAt = Duration.zero,
  }) async {
    // CASTING FIX: Jellyfin Remote tells the target session to play a
    // server-side Item Id — it never touches item.streamUrl at all. A
    // purely local, on-device file (LocalMusicService — see
    // MediaItem.isLocal) has no real Jellyfin id, so this call would
    // silently 404/no-op against an id the server has never heard of,
    // matching the "rarely/never responds" symptom for local music.
    // Fail fast with a clear reason instead of sending a doomed request.
    if (item.isLocal) {
      final err = '"${item.title}" is a local file on this device and '
          'can\'t be cast to ${session.device.displayName}.';
      session.playbackState.value = CastPlaybackState.error;
      session.lastError.value = err;
      throw StateError(err);
    }

    final sessionId = _sessionIdOf(session.device);
    session.playbackState.value = CastPlaybackState.loading;
    session.currentItem.value = item;
    // CASTING FIX: see [_lastLoadIssuedAt]'s doc comment above.
    _lastLoadIssuedAt = DateTime.now();

    // QUEUE TOP-UP: a single-item load() replaces whatever queue the
    // receiver had with just this one song — clear the tracking state so
    // a stale _remoteQueueFull from a previous loadQueue() call can't
    // trigger a top-up append against a queue that no longer exists on
    // the receiver.
    _remoteQueueFull = null;
    _remoteQueueSent = 0;

    // DEFAULT SUBTITLE: a fresh load — apply the default again for it.
    _autoSubtitle.reset();
    final startSubtitle = _startSubtitleIndexFor(item);

    final response = await JellyfinClient.dio.post(
      '/Sessions/$sessionId/Playing',
      queryParameters: {
        'ItemIds': item.id,
        'PlayCommand': 'PlayNow',
        // .NET ticks (100ns units) — same `inMicroseconds * 10`
        // convention PlayerManager already uses for StartTimeTicks.
        if (startAt > Duration.zero)
          'StartPositionTicks': startAt.inMicroseconds * 10,
        // DEFAULT SUBTITLE (see above).
        if (startSubtitle != null) 'SubtitleStreamIndex': startSubtitle,
      },
    );

    if (response.statusCode != 200 && response.statusCode != 204) {
      session.playbackState.value = CastPlaybackState.error;
      session.lastError.value =
          'Failed to start playback on ${session.device.displayName} '
          '(${response.statusCode}).';
      throw Exception(session.lastError.value);
    }

    // DEFAULT SUBTITLE: show the tick on the requested subtitle right
    // away instead of waiting for the receiver's next status report.
    if (startSubtitle != null) {
      session.activeSubtitleTrackId.value = startSubtitle;
    }
  }

  /// FOLLOW-UP FIX (flagged in Phase 11, addressed here):
  /// `CastManager.playQueue()`'s Jellyfin Remote implementation. Same
  /// `/Sessions/{Id}/Playing` endpoint [load] already uses, but with a
  /// comma-separated `ItemIds` list and a `StartIndex` — both
  /// documented parts of Jellyfin's own remote-control API for exactly
  /// this "hand the target session a whole playlist" case, not a new
  /// endpoint. The target session resolves/streams each item itself as
  /// it advances through the list, same "no media URL built by us"
  /// principle [load] already follows for a single item.
  ///
  /// CASTING FIX (always plays the first song, not the tapped one):
  /// `StartIndex` is a documented, real part of this endpoint, but
  /// several real-world Jellyfin session receivers — the official
  /// Android TV app among them (jellyfin/jellyfin-androidtv#2394) —
  /// only ever add `ItemIds[0]` to their queue and ignore `StartIndex`
  /// entirely, regardless of what's sent. Since we don't control the
  /// receiver (it can be any Jellyfin client, not just Nemesis), the
  /// robust fix is on our side: rotate the list so the track the person
  /// actually tapped is always `ItemIds[0]`, and always claim
  /// `StartIndex: 0`. A rotation keeps the queue cyclic rather than
  /// truncating it, so `next`/`previous` — which just ask the receiver
  /// to move within whatever list it loaded — still land on the same
  /// tracks a non-rotated queue would have given, just re-numbered.
  @override
  Future<void> loadQueue(
    CastSession session,
    List<MediaItem> items, {
    int startIndex = 0,
    Duration startAt = Duration.zero,
  }) async {
    if (items.isEmpty) {
      throw ArgumentError('loadQueue() called with an empty item list.');
    }
    if (!session.capability.queue) {
      throw UnsupportedCastCommand('loadQueue', kind);
    }

    // CASTING FIX: same reasoning as load() above.
    final local = items.where((i) => i.isLocal).toList();
    if (local.isNotEmpty) {
      final err = '"${local.first.title}" is a local file and can\'t be '
          'cast to ${session.device.displayName}.';
      session.playbackState.value = CastPlaybackState.error;
      session.lastError.value = err;
      throw StateError(err);
    }

    final clampedStart = startIndex.clamp(0, items.length - 1);
    final rotated = [
      ...items.sublist(clampedStart),
      ...items.sublist(0, clampedStart),
    ];

    // CASTING FIX (Broken pipe / HTTP 414 on large queues): `ItemIds` is
    // a comma-separated list baked straight into this request's query
    // string — that's the real, documented shape of Jellyfin's remote-
    // control API, not something this app chose, so it can't be moved
    // into a request body without risking receivers (the official
    // Android TV app, another Nemesis install, etc.) that only ever
    // read it from the query string. A normal album/playlist tracklist
    // (tens of songs) stays well under any server or reverse proxy's
    // request-line limit, but Songs/Most Played hand this the *entire*
    // tab — for a large library that's hundreds of GUIDs, tens of
    // thousands of characters, and the request either gets reset mid-
    // send (a broken-pipe DioException) or rejected outright with a
    // plain 414 "URI Too Long" before it ever reaches the receiver.
    // Capping what's actually sent is the only fix that stays inside
    // this documented contract: the tapped song is already rotated to
    // the front above, so a fixed-size window starting there still
    // gives the receiver a real queue to play forward through — next/
    // previous just won't reach past this many tracks from the tap
    // point in a single request, though QUEUE TOP-UP below now tops the
    // receiver's queue back up in further-capped batches as it plays
    // through this first one, so a long Songs/Most Played session still
    // keeps going past the first 200 tracks instead of just running dry.
    final capped = rotated.length > _maxQueueItems
        ? rotated.sublist(0, _maxQueueItems)
        : rotated;

    final sessionId = _sessionIdOf(session.device);
    session.playbackState.value = CastPlaybackState.loading;
    session.currentItem.value = capped.first;
    // CASTING FIX: see [_lastLoadIssuedAt]'s doc comment above.
    _lastLoadIssuedAt = DateTime.now();

    // DEFAULT SUBTITLE: a fresh queue — the first item starts on its
    // default subtitle; the ones after it get theirs from the receiver
    // report hook in _applySessionState as the receiver reaches them.
    _autoSubtitle.reset();
    final startSubtitle = _startSubtitleIndexFor(capped.first);

    final response = await JellyfinClient.dio.post(
      '/Sessions/$sessionId/Playing',
      queryParameters: {
        'ItemIds': capped.map((i) => i.id).join(','),
        'PlayCommand': 'PlayNow',
        'StartIndex': 0,
        if (startAt > Duration.zero)
          'StartPositionTicks': startAt.inMicroseconds * 10,
        if (startSubtitle != null) 'SubtitleStreamIndex': startSubtitle,
      },
    );

    if (response.statusCode != 200 && response.statusCode != 204) {
      session.playbackState.value = CastPlaybackState.error;
      session.lastError.value =
          'Failed to start queue playback on ${session.device.displayName} '
          '(${response.statusCode}).';
      throw Exception(session.lastError.value);
    }

    // QUEUE TOP-UP: only recorded on a confirmed-successful send — a
    // failed request above already threw, so nothing here should claim
    // the receiver has `capped.length` items loaded when it may have
    // gotten none of them.
    _remoteQueueFull = rotated;
    _remoteQueueSent = capped.length;

    // DEFAULT SUBTITLE: see load().
    if (startSubtitle != null) {
      session.activeSubtitleTrackId.value = startSubtitle;
    }
  }

  /// QUEUE TOP-UP (follow-up to the broken-pipe/414 fix above): the
  /// receiver's queue only ever gets the first [_maxQueueItems] tracks
  /// from [loadQueue] — for a long Songs/Most Played session that's not
  /// the whole thing. This is what keeps it going: called from
  /// [_applySessionState] once the reported now-playing item gets within
  /// [_topUpThreshold] tracks of the end of whatever's already been
  /// sent, it hands the receiver the next batch via Jellyfin's own
  /// `PlayLast` command — appending to the *existing* queue already
  /// playing on the receiver, rather than `PlayNow`'s "replace and start
  /// over" — so this never interrupts whatever's currently playing.
  Future<void> _appendMoreToQueue(CastSession session) async {
    final fullQueue = _remoteQueueFull;
    if (fullQueue == null) return;

    final remaining = fullQueue.sublist(_remoteQueueSent);
    if (remaining.isEmpty) return;

    final batch = remaining.length > _maxQueueItems
        ? remaining.sublist(0, _maxQueueItems)
        : remaining;

    _topUpInFlight = true;
    try {
      final sessionId = _sessionIdOf(session.device);

      final response = await JellyfinClient.dio.post(
        '/Sessions/$sessionId/Playing',
        queryParameters: {
          'ItemIds': batch.map((i) => i.id).join(','),
          'PlayCommand': 'PlayLast',
        },
      );

      if (response.statusCode == 200 || response.statusCode == 204) {
        _remoteQueueSent += batch.length;
      }
      // A non-2xx response here is left silent rather than surfaced as
      // a session error — this runs unattended off the background sync
      // poll, mid-playback, with nothing currently wrong on screen; the
      // next poll tick just tries again once the receiver drifts back
      // within [_topUpThreshold] of the still-unsent tail, same as any
      // other transient network blip elsewhere in this file.
    } catch (_) {
      // See above.
    } finally {
      _topUpInFlight = false;
    }
  }

  @override
  Future<void> play(CastSession session) =>
      _playstateCommand(session, 'Unpause', session.capability.play, 'play');

  @override
  Future<void> pause(CastSession session) =>
      _playstateCommand(session, 'Pause', session.capability.pause, 'pause');

  @override
  Future<void> stop(CastSession session) =>
      _playstateCommand(session, 'Stop', session.capability.stop, 'stop');

  @override
  Future<void> next(CastSession session) =>
      _playstateCommand(session, 'NextTrack', session.capability.next, 'next');

  @override
  Future<void> previous(CastSession session) => _playstateCommand(
      session, 'PreviousTrack', session.capability.previous, 'previous');

  @override
  Future<void> seek(CastSession session, Duration position) async {
    if (!session.capability.seek) {
      throw UnsupportedCastCommand('seek', kind);
    }
    final sessionId = _sessionIdOf(session.device);
    final response = await JellyfinClient.dio.post(
      '/Sessions/$sessionId/Playing/Seek',
      queryParameters: {
        'SeekPositionTicks': position.inMicroseconds * 10,
      },
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw Exception('Seek failed (${response.statusCode}).');
    }
  }

  Future<void> _playstateCommand(
    CastSession session,
    String command,
    bool supported,
    String commandLabel,
  ) async {
    if (!supported) {
      throw UnsupportedCastCommand(commandLabel, kind);
    }
    final sessionId = _sessionIdOf(session.device);
    final response =
        await JellyfinClient.dio.post('/Sessions/$sessionId/Playing/$command');
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw Exception('$commandLabel failed (${response.statusCode}).');
    }
  }

  @override
  Future<void> setVolume(CastSession session, double volume) async {
    if (!session.capability.volume) {
      throw UnsupportedCastCommand('setVolume', kind);
    }
    await _generalCommand(session, 'SetVolume', {
      'Volume': (volume.clamp(0.0, 1.0) * 100).round().toString(),
    });
  }

  @override
  Future<void> selectAudioTrack(CastSession session, int trackId) async {
    if (!session.capability.audioTrackSelection) {
      throw UnsupportedCastCommand('selectAudioTrack', kind);
    }
    await _generalCommand(session, 'SetAudioStreamIndex', {
      'Index': trackId.toString(),
    });
  }

  /// The Jellyfin stream index of the in-stream caption track (eia_608 /
  /// cea_708...) the server reported for [item], or null when it listed none.
  int? _captionStreamIndex(MediaItem? item) {
    final streams = item?.mediaStreams;
    if (streams == null) return null;
    for (final st in streams) {
      if (st is! Map) continue;
      if (st['Type']?.toString() != 'Subtitle') continue;
      final codec = st['Codec']?.toString().toLowerCase() ?? '';
      if (codec.contains('608') ||
          codec.contains('708') ||
          codec.contains('eia') ||
          codec.contains('cea')) {
        final index = st['Index'];
        if (index is int) return index;
      }
    }
    return null;
  }

  @override
  bool supportsClosedCaptions(CastSession session) {
    final item = session.currentItem.value;
    return item != null &&
        item.live &&
        session.capability.subtitleTrackSelection &&
        _captionStreamIndex(item) != null;
  }

  @override
  Future<void> setClosedCaptions(CastSession session, bool on) async {
    final index = _captionStreamIndex(session.currentItem.value);
    if (index == null || !session.capability.subtitleTrackSelection) {
      throw UnsupportedCastCommand('setClosedCaptions', kind);
    }
    await selectSubtitleTrack(session, on ? index : -1);
  }

  @override
  Future<void> selectSubtitleTrack(CastSession session, int trackId) async {
    if (!session.capability.subtitleTrackSelection) {
      throw UnsupportedCastCommand('selectSubtitleTrack', kind);
    }
    // DEFAULT SUBTITLE: a person's pick (or Off) for this item is final —
    // see AutoSubtitleTracker / CastManager._applyInitialSubtitleHint.
    final current = session.currentItem.value;
    if (current != null) {
      _autoSubtitle.markHandled(current.id);
      if (trackId < 0) {
        current.raw?[kCastSubtitlesOffHint] = true;
      } else {
        current.raw?.remove(kCastSubtitlesOffHint);
      }
    }
    await _generalCommand(session, 'SetSubtitleStreamIndex', {
      'Index': trackId.toString(),
    });
  }

  @override
  Future<void> setShuffle(CastSession session, bool enabled) async {
    if (!session.capability.shuffle) {
      throw UnsupportedCastCommand('shuffle', kind);
    }
    await _generalCommand(session, 'SetShuffleQueue', {
      'ShuffleMode': enabled ? 'Shuffle' : 'Sorted',
    });
  }

  @override
  Future<void> setRepeatMode(CastSession session, CastRepeatMode mode) async {
    if (!session.capability.repeat) {
      throw UnsupportedCastCommand('repeat', kind);
    }
    final value = switch (mode) {
      CastRepeatMode.off => 'RepeatNone',
      CastRepeatMode.all => 'RepeatAll',
      CastRepeatMode.one => 'RepeatOne',
    };
    await _generalCommand(session, 'SetRepeatMode', {'RepeatMode': value});
  }

  // Casting playback-rate fix: `session.capability.playbackRate` is
  // permanently false for this transport (see
  // `CastCapability.fromJellyfinSession`) — Jellyfin's remote-session
  // `GeneralCommandType` enum has no playback-rate member at all, so
  // there is no request this could ever send. Kept as an explicit throw
  // (rather than omitted) so the contract matches every other
  // capability-gated method on this transport.
  @override
  Future<void> setPlaybackRate(CastSession session, double rate) async {
    throw UnsupportedCastCommand('setPlaybackRate', kind);
  }

  /// The generic `/Sessions/{Id}/Command` endpoint Jellyfin uses for
  /// commands that aren't one of the fixed `/Playing/{Command}` verbs —
  /// volume and track selection both go through this, per Jellyfin's
  /// remote-control API.
  Future<void> _generalCommand(
    CastSession session,
    String name,
    Map<String, String> arguments,
  ) async {
    final sessionId = _sessionIdOf(session.device);
    final response = await JellyfinClient.dio.post(
      '/Sessions/$sessionId/Command',
      data: {'Name': name, 'Arguments': arguments},
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw Exception('$name failed (${response.statusCode}).');
    }
  }
}
