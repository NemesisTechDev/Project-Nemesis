import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:multicast_dns/multicast_dns.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../player/models/media_item.dart';
import '../../player/models/subtitle_appearance.dart';
import '../../services/jellyfin_services/jellyfin_client.dart';
import '../../services/jellyfin_services/storage_service.dart';
import '../default_subtitle.dart';
import '../models/cast_capability.dart';
import '../models/cast_device.dart';
import '../models/cast_session.dart';
import '../models/cast_states.dart';
import '../native/nemesis_native_protocol.dart';
import 'cast_transport.dart';
import 'subtitle_style_capable.dart';

/// Casts to a paired Nemesis TV receiver over a Nemesis-owned local
/// WebSocket protocol — no third-party SDK, no Jellyfin server
/// involvement for the control channel itself. Per the Phase 2
/// architecture doc and Decision B (approved in Phase 2): the actual
/// Nemesis TV receiver app is a separately-scheduled project, so this
/// file is the **phone-side sender only** — discovery, pairing, media
/// handoff, and command/state sync, all written against the wire
/// contract in `nemesis_native_protocol.dart`. Nothing here can be
/// exercised against a real television because one doesn't exist yet;
/// see `test/casting/nemesis_native_transport_test.dart` for the
/// mock/loopback receiver this was actually verified against (per Phase
/// 2's "mock/loopback receiver for testing the protocol, not a
/// shippable TV app" scoping).
///
/// **Verification note (same caveat as every prior phase):** this
/// sandbox has no Flutter/Dart toolchain and no pub.dev access, so
/// nothing here has been through `flutter analyze`/a real build. Unlike
/// Phases 4/5, though, this phase's two new dependencies
/// (`multicast_dns`, `web_socket_channel`) were checked against
/// pub.dev's published metadata via web search rather than reasoned from
/// memory — see PHASE6 handoff for what was actually confirmed. Please
/// still run `flutter pub get` / `flutter analyze` / a debug build,
/// and `dart test test/casting/nemesis_native_transport_test.dart` (the
/// one thing in this phase that COULD be verified end-to-end here, if
/// this sandbox had the toolchain) before relying on this.
///
/// **Security note — why `load()` looks different from
/// GoogleCastTransport's:** GoogleCastTransport (Phase 5) reuses
/// `MediaItem.streamUrl` untouched because the Cast receiver has no
/// Jellyfin identity of its own to authenticate a fresh request with —
/// the api_key-baked URL is the only thing that works there, and Google
/// Cast's receiver is a black box we don't control anyway. A Nemesis TV
/// is different: once paired, it gets its OWN Jellyfin `AccessToken` via
/// Quick Connect (see [submitPairingCode]) precisely so it never needs
/// the phone's token. `load()` below sends only identifiers/metadata —
/// sending the phone's baked `streamUrl` here would silently defeat the
/// entire point of the Quick Connect handshake and leak the phone's
/// credential onto the local network regardless of how carefully pairing
/// itself was secured.
class NemesisNativeTransport
    implements CastTransport, SubtitleStyleCapableTransport {
  /// The three genuinely hard-to-fake dependencies — secure-storage-backed
  /// pairing persistence and the Jellyfin Quick Connect network call —
  /// are injected with real defaults here rather than called as static
  /// methods directly, so `test/casting/nemesis_native_transport_test.dart`
  /// can substitute in-memory/fake versions of exactly these two things
  /// without needing to fake `flutter_secure_storage`'s platform channel
  /// or `Dio`'s HTTP layer (both of which change internals often enough
  /// across versions — flutter_secure_storage in particular has gone
  /// through a Pigeon-based rewrite — that hard-coding a guessed channel
  /// name for a test mock would be a worse kind of unverified than just
  /// being explicit about this seam). Discovery (mDNS) and the pairing
  /// protocol itself (WebSocket) are NOT injected — those are exercised
  /// for real against the mock receiver, since `dart:io` sockets work
  /// fine in a plain `dart test` run and mDNS is bypassed entirely via
  /// [debugRegisterDiscoveredDevice] instead.
  NemesisNativeTransport({
    Future<void> Function(String tvDeviceId, String sessionToken)?
        savePairing,
    Future<String?> Function(String tvDeviceId)? loadPairing,
    Future<void> Function(String tvDeviceId)? forgetPairing,
    Future<void> Function(String quickConnectCode)? authorizeQuickConnect,
  })  : _savePairing = savePairing ?? StorageService.saveNativePairing,
        _loadPairing = loadPairing ?? StorageService.getNativePairingToken,
        _forgetPairing = forgetPairing ?? StorageService.forgetNativePairing,
        _authorizeQuickConnect =
            authorizeQuickConnect ?? _defaultAuthorizeQuickConnect;

  final Future<void> Function(String tvDeviceId, String sessionToken)
      _savePairing;
  final Future<String?> Function(String tvDeviceId) _loadPairing;
  final Future<void> Function(String tvDeviceId) _forgetPairing;
  final Future<void> Function(String quickConnectCode) _authorizeQuickConnect;

  static Future<void> _defaultAuthorizeQuickConnect(String code) async {
    final response = await JellyfinClient.dio.post(
      '/QuickConnect/Authorize',
      queryParameters: {'Code': code},
    );
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw Exception(
        'Failed to approve Quick Connect (${response.statusCode}).',
      );
    }
  }

  @override
  CastTransportKind get kind => CastTransportKind.nemesisNative;

  /// [CastDevice.id] namespace — e.g. `nemesisNative:3f9a1c...`. Unlike
  /// JellyfinRemoteTransport's session-scoped id (Phase 4), the suffix
  /// here is the TV's own persistent identity (its mDNS TXT `id` field,
  /// stable across reconnects and app restarts) — this is the "stable
  /// per-physical-device identifier" the Phase 2 §4 cross-transport merge
  /// was written to expect from a future Nemesis Native device, now that
  /// one actually exists.
  static const _idPrefix = 'nemesisNative:';

  static const _discoveryQueryInterval = Duration(seconds: 5);

  /// How long one mDNS query round waits for responses before the
  /// discovery stream emits whatever it collected. mDNS responses are
  /// typically near-instant on a local network; this just bounds worst
  /// case so a round can never hang indefinitely on a network with no
  /// Nemesis TVs at all.
  static const _discoverySweepWindow = Duration(seconds: 3);

  static const _connectTimeout = Duration(seconds: 8);
  static const _handshakeTimeout = Duration(seconds: 8);

  /// Quick Connect involves the TV making its own round-trip to Jellyfin
  /// (and, in the real world, a person glancing at a code) — given more
  /// slack than the other handshake steps.
  static const _quickConnectTimeout = Duration(seconds: 45);

  MDnsClient? _mdnsClient;
  StreamController<List<CastDevice>>? _discoveryController;
  Timer? _discoveryTimer;
  bool _discoverySweepInFlight = false;

  /// Everything discovery learned about a TV, keyed by its own stable
  /// `tvDeviceId` (the same suffix used in [CastDevice.id]) — connect()
  /// needs the host/port a `CastDevice` alone doesn't carry.
  final Map<String, _NemesisNativeDeviceInfo> _lastSeen = {};

  /// An open-but-not-yet-paired socket, kept alive between a `connect()`
  /// that threw [NemesisPairingRequiredException] and the
  /// [submitPairingCode] call Phase 7's UI makes once the person types
  /// in the code — avoids reconnecting (and re-running `hello`) just to
  /// send one more message immediately after. Keyed by tvDeviceId; only
  /// ever holds one entry in practice (device-picker flow is one
  /// pairing attempt at a time), but keyed defensively in case the
  /// person backs out and tries a different device mid-flow.
  final Map<String, _OpenHandshake> _pendingHandshakes = {};

  _ActiveNativeSession? _active;

  @override
  Stream<List<CastDevice>> discover() {
    _discoveryTimer?.cancel();
    unawaited(_discoveryController?.close());

    final controller = StreamController<List<CastDevice>>.broadcast();
    _discoveryController = controller;

    Future<void> sweep() async {
      if (controller.isClosed || _discoverySweepInFlight) return;
      _discoverySweepInFlight = true;
      try {
        final devices = await _runDiscoverySweep();
        if (!controller.isClosed) controller.add(devices);
      } catch (_) {
        // A single failed sweep (mDNS socket hiccup, transient network
        // blip) shouldn't tear down discovery — same "keep the last
        // known list, try again next tick" contract
        // JellyfinRemoteTransport's poll() already follows.
      } finally {
        _discoverySweepInFlight = false;
      }
    }

    unawaited(sweep());
    _discoveryTimer = Timer.periodic(_discoveryQueryInterval, (_) => sweep());

    return controller.stream;
  }

  @override
  Future<void> stopDiscovery() async {
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
    await _discoveryController?.close();
    _discoveryController = null;
    _mdnsClient?.stop();
    _mdnsClient = null;
    _lastSeen.clear();
  }

  Future<List<CastDevice>> _runDiscoverySweep() async {
    final client = _mdnsClient ??= MDnsClient();
    // MDnsClient.start() is documented as safe to call when already
    // started (it's a no-op if sockets are already bound) — this keeps
    // sweep() simple rather than tracking a separate "have we started
    // yet" flag alongside the null-checked field above.
    await client.start();

    final found = <String, _NemesisNativeDeviceInfo>{};

    final ptrStream = client
        .lookup<PtrResourceRecord>(
          ResourceRecordQuery.serverPointer(
            '${NemesisNativeProtocol.serviceType}.local',
          ),
        )
        .timeout(_discoverySweepWindow, onTimeout: (sink) => sink.close());

    await for (final ptr in ptrStream) {
      unawaited(_resolveInstance(client, ptr.domainName, found));
    }

    // The SRV/TXT/A lookups kicked off above are fire-and-forget
    // (unawaited) so one slow-to-resolve instance can't stall the others
    // — give them the rest of the sweep window to land before this
    // round's results are finalized.
    await Future<void>.delayed(_discoverySweepWindow);

    _lastSeen
      ..clear()
      ..addAll(found);

    return found.values.map((info) => info.toCastDevice()).toList(growable: false);
  }

  Future<void> _resolveInstance(
    MDnsClient client,
    String instanceName,
    Map<String, _NemesisNativeDeviceInfo> found,
  ) async {
    try {
      String? host;
      int? port;
      String? tvDeviceId;
      String? displayName;

      final srvStream = client
          .lookup<SrvResourceRecord>(ResourceRecordQuery.service(instanceName))
          .timeout(_discoverySweepWindow, onTimeout: (sink) => sink.close());
      await for (final srv in srvStream) {
        port = srv.port;

        final addressStream = client
            .lookup<IPAddressResourceRecord>(
              ResourceRecordQuery.addressIPv4(srv.target),
            )
            .timeout(_discoverySweepWindow, onTimeout: (sink) => sink.close());
        await for (final ipRecord in addressStream) {
          host = ipRecord.address.address;
          break;
        }
        break;
      }

      final txtStream = client
          .lookup<TxtResourceRecord>(ResourceRecordQuery.text(instanceName))
          .timeout(_discoverySweepWindow, onTimeout: (sink) => sink.close());
      await for (final txt in txtStream) {
        // TXT record parsing is the one piece of this discovery path
        // that couldn't be verified against a real device or a
        // documented Nemesis TV wire format (because neither exists
        // yet) — `multicast_dns`'s TxtResourceRecord.text exposes the
        // decoded record as one string; the "key=value" pairs
        // separated by null bytes below is the conventional DNS-SD TXT
        // encoding (RFC 6763 §6), which is what a real Nemesis TV
        // receiver is expected to emit, but this parsing is defensive
        // on purpose — falling back to the mDNS instance/hostname below
        // if it doesn't match, rather than dropping the device from the
        // picker entirely over an unparseable TXT record.
        final entries = txt.text.split('\x00');
        for (final entry in entries) {
          final eqIndex = entry.indexOf('=');
          if (eqIndex <= 0) continue;
          final key = entry.substring(0, eqIndex);
          final value = entry.substring(eqIndex + 1);
          if (key == 'id' && value.isNotEmpty) tvDeviceId = value;
          if (key == 'name' && value.isNotEmpty) displayName = value;
        }
        break;
      }

      if (host == null || port == null) return;

      // No usable TXT `id` — fall back to the mDNS instance name itself.
      // Less ideal (an instance name CAN change across a TV's restarts
      // depending on how its receiver software names itself), but still
      // lets the device show up in the picker rather than being silently
      // dropped, matching the "no reliable shared identity -> show as a
      // separate entry rather than guessing" conservatism the Phase 2
      // doc already applies to cross-transport merging.
      final resolvedId = tvDeviceId ?? instanceName;

      found[resolvedId] = _NemesisNativeDeviceInfo(
        tvDeviceId: resolvedId,
        displayName: (displayName != null && displayName.isNotEmpty)
            ? displayName
            : instanceName.split('.').first,
        host: host,
        port: port,
      );
    } catch (_) {
      // One malformed/unreachable instance shouldn't take the whole
      // sweep down — it's just absent from this round's results.
    }
  }

  String _tvDeviceIdOf(CastDevice device) {
    if (!device.id.startsWith(_idPrefix)) {
      throw StateError(
        'NemesisNativeTransport was handed a non-Native device: ${device.id}',
      );
    }
    return device.id.substring(_idPrefix.length);
  }

  /// Erases the saved pairing for [device], so the next [connect] throws
  /// [NemesisPairingRequiredException] again instead of silently resuming.
  /// Added for Phase 7's device-picker "forget this TV" action — the one
  /// gap Phase 6's handoff explicitly flagged as UI work rather than
  /// protocol work. Safe to call for a device with no saved pairing at
  /// all (the injected [_forgetPairing]/`StorageService.forgetNativePairing`
  /// is itself a no-op in that case).
  Future<void> forgetPairing(CastDevice device) =>
      _forgetPairing(_tvDeviceIdOf(device));

  /// Test-only seam: injects a discovery result directly, bypassing the
  /// real mDNS sweep. `connect()`/`submitPairingCode()` only ever need an
  /// entry in [_lastSeen] to find a device's host/port — normally
  /// [discover] is what populates that, but a real mDNS multicast round
  /// trip isn't something a `flutter test`/`dart test` sandbox can
  /// reliably do (multicast sockets are frequently unavailable or
  /// blocked in CI/test environments regardless of platform). See
  /// `test/casting/nemesis_native_transport_test.dart`'s mock receiver,
  /// which is what this seam exists for — it drives the transport
  /// against a real local WebSocket server without depending on mDNS
  /// actually working in the test environment.
  @visibleForTesting
  void debugRegisterDiscoveredDevice(
    CastDevice device, {
    required String host,
    required int port,
  }) {
    final tvDeviceId = _tvDeviceIdOf(device);
    _lastSeen[tvDeviceId] = _NemesisNativeDeviceInfo(
      tvDeviceId: tvDeviceId,
      displayName: device.displayName,
      host: host,
      port: port,
    );
  }

  // ---------------------------------------------------------------------
  // Connect / pairing
  // ---------------------------------------------------------------------

  @override
  Future<CastSession> connect(CastDevice device) async {
    final tvDeviceId = _tvDeviceIdOf(device);
    final info = _lastSeen[tvDeviceId];
    if (info == null) {
      throw Exception(
        '${device.displayName} is no longer visible on the network.',
      );
    }

    final handshake = await _openHandshake(info);

    try {
      final savedToken = await _loadPairing(tvDeviceId);
      if (savedToken != null) {
        handshake.send(NemesisNativeMessage(NemesisNativeProtocol.resume, {
          'sessionToken': savedToken,
        }));
        final result = await handshake
            .waitFor(NemesisNativeProtocol.resumeResult)
            .timeout(_handshakeTimeout);

        if (result.payload['success'] == true) {
          return _finishConnecting(device, tvDeviceId, handshake);
        }

        // Token no longer valid (TV factory-reset, pairing forgotten on
        // its side, etc.) — don't keep offering it on every future
        // connect attempt.
        await _forgetPairing(tvDeviceId);
      }
    } catch (_) {
      // Resume attempt itself failed (timeout, malformed response) —
      // fall through to requiring pairing rather than surfacing a
      // low-level handshake error for what the person should just see
      // as "enter the code".
    }

    // No valid saved session — keep this handshake's socket open (rather
    // than closing it) so submitPairingCode() can reuse it the moment
    // the person types the code shown on the TV, instead of reconnecting
    // from scratch.
    _pendingHandshakes[tvDeviceId] = handshake;
    throw NemesisPairingRequiredException(device);
  }

  Future<_OpenHandshake> _openHandshake(_NemesisNativeDeviceInfo info) async {
    final uri = Uri(
      scheme: 'ws',
      host: info.host,
      port: info.port,
      path: NemesisNativeProtocol.path,
    );

    final channel = WebSocketChannel.connect(uri);
    await channel.ready.timeout(_connectTimeout);

    final handshake = _OpenHandshake(channel);

    handshake.send(NemesisNativeMessage(NemesisNativeProtocol.hello, {
      'protocolVersion': NemesisNativeProtocol.protocolVersion,
      'phoneDeviceId': JellyfinClient.deviceId,
      'phoneDeviceName': 'Nemesis (${Platform.operatingSystem})',
    }));

    await handshake
        .waitFor(NemesisNativeProtocol.helloAck)
        .timeout(_handshakeTimeout);

    return handshake;
  }

  /// Called by Phase 7's device-picker UI after [connect] throws
  /// [NemesisPairingRequiredException] and the person types in the code
  /// shown on the TV's screen. Not part of the [CastTransport] interface
  /// — deliberately not added to `cast_transport.dart` (which every
  /// prior phase's handoff has flagged as not-to-be-changed without
  /// concrete reason): pairing-by-typed-code has no equivalent in
  /// JellyfinRemoteTransport or GoogleCastTransport, and forcing every
  /// transport to grow a no-op `submitPairingCode` just so this one can
  /// have it would leak a Native-specific concept into the shared
  /// contract. See CastManager.submitNativePairingCode for the (small,
  /// additive) seam that lets Phase 7's UI reach this without importing
  /// this class directly.
  Future<CastSession> submitPairingCode(CastDevice device, String code) async {
    final tvDeviceId = _tvDeviceIdOf(device);

    var handshake = _pendingHandshakes.remove(tvDeviceId);
    if (handshake == null || handshake.isClosed) {
      // The open-socket-from-connect() path is the common case, but
      // don't assume it's still there — the app could have been
      // backgrounded/killed between the failed connect() and the person
      // finishing typing the code, or this could be a second pairing
      // attempt after an earlier one failed.
      final info = _lastSeen[tvDeviceId];
      if (info == null) {
        throw Exception(
          '${device.displayName} is no longer visible on the network.',
        );
      }
      handshake = await _openHandshake(info);
    }

    handshake.send(NemesisNativeMessage(NemesisNativeProtocol.pairCode, {
      'code': code,
    }));

    final pairResult = await handshake
        .waitFor(NemesisNativeProtocol.pairResult)
        .timeout(_handshakeTimeout);

    if (pairResult.payload['success'] != true) {
      final reason = pairResult.payload['reason'] as String?;
      await handshake.close();
      throw Exception(reason ?? 'Pairing was rejected by ${device.displayName}.');
    }

    final sessionToken = pairResult.payload['sessionToken'] as String?;
    if (sessionToken != null && sessionToken.isNotEmpty) {
      await _savePairing(tvDeviceId, sessionToken);
    }

    await _runQuickConnectHandshake(handshake, device);

    return _finishConnecting(device, tvDeviceId, handshake);
  }

  /// Hands the TV off to authenticate itself against Jellyfin with its
  /// OWN identity, using Jellyfin's existing Quick Connect feature —
  /// deliberately reusing a mechanism Jellyfin already ships for exactly
  /// this "let a second, less-trusted device get its own token via an
  /// already-authenticated device's approval" scenario, rather than
  /// inventing a bespoke token-minting scheme. This is explicitly one of
  /// the two options the Phase 2 architecture doc left open ("...or
  /// reuses Jellyfin's own per-device token model") — not a deviation
  /// from it.
  ///
  /// Every Jellyfin call here goes through the phone's own, already
  /// authenticated [JellyfinClient.dio] — no new auth path, per the
  /// master prompt's "do not duplicate authentication logic" rule; the
  /// phone is simply approving a code on the user's behalf, the same way
  /// it would if the person opened Jellyfin's own web UI and approved a
  /// Quick Connect prompt for, say, a smart TV app.
  Future<void> _runQuickConnectHandshake(
    _OpenHandshake handshake,
    CastDevice device,
  ) async {
    handshake.send(const NemesisNativeMessage(NemesisNativeProtocol.requestQuickConnect));

    final codeMessage = await handshake
        .waitFor(NemesisNativeProtocol.quickConnectCode)
        .timeout(_quickConnectTimeout);
    final quickConnectCode = codeMessage.payload['quickConnectCode'] as String?;
    if (quickConnectCode == null || quickConnectCode.isEmpty) {
      throw Exception(
        '${device.displayName} did not provide a Quick Connect code.',
      );
    }

    // Throws on failure (non-2xx status) — see
    // _defaultAuthorizeQuickConnect / the injected override in tests —
    // rather than returning a value to check here.
    await _authorizeQuickConnect(quickConnectCode);

    handshake.send(const NemesisNativeMessage(NemesisNativeProtocol.quickConnectApproved));

    final result = await handshake
        .waitFor(NemesisNativeProtocol.quickConnectResult)
        .timeout(_quickConnectTimeout);
    if (result.payload['success'] != true) {
      final reason = result.payload['reason'] as String?;
      throw Exception(
        reason ??
            '${device.displayName} could not finish signing in to Jellyfin.',
      );
    }
  }

  Future<CastSession> _finishConnecting(
    CastDevice device,
    String tvDeviceId,
    _OpenHandshake handshake,
  ) async {
    // Nemesis Native is both ends controlled by us, so — per the Phase 2/3
    // decision behind CastCapability.full — a successfully paired session
    // is assumed to support everything, the same way JellyfinRemoteTransport
    // never assumes and GoogleCastTransport computes capability per-item.
    // No two of the three transports arrive at capability the same way,
    // and that asymmetry is intentional, not an inconsistency to paper over.
    //
    // Casting Phase 12: the TV doesn't have its own Jellyfin identity
    // until this exact moment — it just obtained one via the Quick
    // Connect handshake above, approved by whichever Jellyfin account is
    // signed into THIS phone (see this class's doc comment on why
    // `load()` never sends the phone's own token). That means the
    // account now signed in on the TV is, by construction, this phone's
    // own account — so `StorageService.getUsername()` is the right
    // (and only) source for it, not something the TV reports back over
    // the wire.
    final userName = await StorageService.getUsername();

    final connectedDevice = device.copyWith(
      transports: {CastTransportKind.nemesisNative: CastCapability.full},
      userName: userName,
    );

    final session = CastSession(
      device: connectedDevice,
      transportKind: CastTransportKind.nemesisNative,
      initialConnectionState: CastConnectionState.connected,
    );

    _active = _ActiveNativeSession(tvDeviceId, handshake, session, _forgetPairing);
    handshake.becomeSessionChannel(_active!._handleMessage, _active!._handleDone);

    return session;
  }

  // ---------------------------------------------------------------------
  // Session commands
  // ---------------------------------------------------------------------

  _ActiveNativeSession _requireActive(CastSession session) {
    final active = _active;
    if (active == null || active.session != session) {
      throw StateError('No active Nemesis Native session for this command.');
    }
    return active;
  }

  @override
  Future<void> disconnect(CastSession session) async {
    final active = _active;
    if (active == null || active.session != session) return;

    try {
      active.handshake.send(const NemesisNativeMessage(NemesisNativeProtocol.bye));
    } catch (_) {
      // Best-effort — the socket may already be half-closed if the TV
      // initiated the disconnect.
    }
    await active.handshake.close();
    _active = null;

    // Deliberately does NOT call StorageService.forgetNativePairing —
    // ending a cast session is not the same as un-pairing the TV.
    // Forgetting a pairing is reserved for an explicit "forget this TV"
    // action (Phase 7, not built yet) or the TV itself rejecting a
    // future `resume` attempt.
  }

  @override
  Future<void> load(
    CastSession session,
    MediaItem item, {
    Duration startAt = Duration.zero,
  }) async {
    // CASTING FIX: this transport sends only `item.id` — the paired TV
    // resolves/streams the item itself using its own Jellyfin
    // AccessToken (see this file's "Security note" doc comment above).
    // That only works for items that actually exist on the Jellyfin
    // server; a purely local, on-device file (LocalMusicService — see
    // MediaItem.isLocal) has no such id, so sending one here would just
    // have the TV ask the server for an item it's never heard of and
    // silently do nothing — matching the "never responds" symptom this
    // is meant to fix. Fail fast with a clear reason instead.
    if (item.isLocal) {
      final err = '"${item.title}" is a local file on this device and '
          'can\'t be cast to ${session.device.displayName}.';
      session.playbackState.value = CastPlaybackState.error;
      session.lastError.value = err;
      throw StateError(err);
    }

    final active = _requireActive(session);
    session.playbackState.value = CastPlaybackState.loading;
    session.currentItem.value = item;
    // RECEIVER-ADVANCE FIX: see _ActiveNativeSession.loadedItems' doc
    // comment. A single-item load() replaces whatever the receiver had.
    active.loadedItems = [item];
    // DEFAULT SUBTITLE: a fresh load — apply the default again for it.
    active.autoSubtitle.reset();
    // CASTING FIX: see _ActiveNativeSession's doc comment on markLoadIssued.
    active.markLoadIssued();

    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.load, {
      'itemId': item.id,
      'title': item.title,
      'subtitle': item.subtitle,
      'seriesId': item.seriesId,
      'seasonId': item.seasonId,
      'seasonNumber': item.seasonNumber,
      'episodeNumber': item.episodeNumber,
      'live': item.live,
      'audioOnly': item.audioOnly,
      'runtimeTicks': item.runtime.inMicroseconds * 10,
      // .NET ticks (100ns units) — same inMicroseconds * 10 convention
      // PlayerManager and JellyfinRemoteTransport already use.
      'startPositionTicks': startAt.inMicroseconds * 10,
      // DEFAULT SUBTITLE: the subtitle stream to start on (-1 = none).
      // Omitted when there is nothing to ask for; a receiver that doesn't
      // know the field ignores it.
      if (castStartSubtitleIndex(item) != null)
        'subtitleStreamIndex': castStartSubtitleIndex(item),
    }));

    // DEFAULT SUBTITLE: show the tick on the requested subtitle right
    // away instead of waiting for the receiver's next state push.
    final startSubtitle = castStartSubtitleIndex(item);
    if (startSubtitle != null) {
      session.activeSubtitleTrackId.value = startSubtitle;
    }
  }

  /// FOLLOW-UP FIX (flagged in Phase 11, addressed here):
  /// `CastManager.playQueue()`'s Nemesis Native implementation — see
  /// `NemesisNativeProtocol.loadQueue`'s doc comment for why this stays
  /// unverified-against-a-real-receiver in the same way every other
  /// message in this transport already is.
  ///
  /// CASTING FIX (always plays the first song, not the tapped one):
  /// same symptom as the identical fix in `JellyfinRemoteTransport`'s
  /// `loadQueue` — see that one's doc comment for the confirmed,
  /// upstream-documented instance of a receiver honoring only the first
  /// item of a multi-item "play this list" command and ignoring the
  /// start index. Since the native TV-side handler for this message
  /// isn't part of this Dart codebase (delivered separately), applying
  /// the same rotate-to-index-0 workaround here too rather than trusting
  /// `startIndex` is the safe default until/unless the native receiver's
  /// own `loadQueue` handling is confirmed to honor it correctly — worth
  /// checking there directly since it's expected to be much cheaper to
  /// fix on the receiver, but this keeps phone-side behavior correct
  /// either way.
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

    // CASTING FIX: same reasoning as load() above — a local-only item in
    // the queue has no Jellyfin id for the TV to resolve.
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

    final active = _requireActive(session);
    session.playbackState.value = CastPlaybackState.loading;
    session.currentItem.value = rotated.first;
    // RECEIVER-ADVANCE FIX: see _ActiveNativeSession.loadedItems' doc
    // comment — `rotated` is exactly the set the receiver was just
    // told about.
    active.loadedItems = rotated;
    // DEFAULT SUBTITLE: a fresh queue — see load().
    active.autoSubtitle.reset();
    // CASTING FIX: see _ActiveNativeSession's doc comment on markLoadIssued.
    active.markLoadIssued();

    active.handshake.send(
      NemesisNativeMessage(NemesisNativeProtocol.loadQueue, {
        'startIndex': 0,
        'startPositionTicks': startAt.inMicroseconds * 10,
        'items': [
          for (final item in rotated)
            {
              'itemId': item.id,
              'title': item.title,
              'subtitle': item.subtitle,
              'seriesId': item.seriesId,
              'seasonId': item.seasonId,
              'seasonNumber': item.seasonNumber,
              'episodeNumber': item.episodeNumber,
              'live': item.live,
              'audioOnly': item.audioOnly,
              'runtimeTicks': item.runtime.inMicroseconds * 10,
              if (castStartSubtitleIndex(item) != null)
                'subtitleStreamIndex': castStartSubtitleIndex(item),
            },
        ],
      }),
    );

    // DEFAULT SUBTITLE: see load().
    final startSubtitle = castStartSubtitleIndex(rotated.first);
    if (startSubtitle != null) {
      session.activeSubtitleTrackId.value = startSubtitle;
    }
  }

  @override
  Future<void> play(CastSession session) =>
      _command(session, 'Play', session.capability.play, 'play');

  @override
  Future<void> pause(CastSession session) =>
      _command(session, 'Pause', session.capability.pause, 'pause');

  @override
  Future<void> stop(CastSession session) =>
      _command(session, 'Stop', session.capability.stop, 'stop');

  @override
  Future<void> next(CastSession session) =>
      _command(session, 'NextTrack', session.capability.next, 'next');

  @override
  Future<void> previous(CastSession session) =>
      _command(session, 'PreviousTrack', session.capability.previous, 'previous');

  @override
  Future<void> seek(CastSession session, Duration position) async {
    if (!session.capability.seek) {
      throw UnsupportedCastCommand('seek', kind);
    }
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'Seek',
      'arguments': {'SeekPositionTicks': position.inMicroseconds * 10},
    }));
  }

  @override
  Future<void> setVolume(CastSession session, double volume) async {
    if (!session.capability.volume) {
      throw UnsupportedCastCommand('setVolume', kind);
    }
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'SetVolume',
      'arguments': {'Volume': volume.clamp(0.0, 1.0)},
    }));
  }

  @override
  Future<void> selectAudioTrack(CastSession session, int trackId) async {
    if (!session.capability.audioTrackSelection) {
      throw UnsupportedCastCommand('selectAudioTrack', kind);
    }
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'SetAudioStreamIndex',
      'arguments': {'Index': trackId},
    }));
  }

  @override
  Future<void> selectSubtitleTrack(CastSession session, int trackId) async {
    if (!session.capability.subtitleTrackSelection) {
      throw UnsupportedCastCommand('selectSubtitleTrack', kind);
    }
    final active = _requireActive(session);
    // DEFAULT SUBTITLE: a person's pick (or Off) for this item is final —
    // see AutoSubtitleTracker / CastManager._applyInitialSubtitleHint.
    final current = session.currentItem.value;
    if (current != null) {
      active.autoSubtitle.markHandled(current.id);
      if (trackId < 0) {
        current.raw?[kCastSubtitlesOffHint] = true;
      } else {
        current.raw?.remove(kCastSubtitlesOffHint);
      }
    }
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'SetSubtitleStreamIndex',
      'arguments': {'Index': trackId},
    }));
  }

  /// Live subtitle styling — see [NemesisNativeProtocol.subtitleStyle].
  /// Not gated on a capability flag: a receiver that doesn't know the
  /// message just ignores it.
  @override
  Future<void> applySubtitleStyle(
    CastSession session,
    SubtitleAppearance appearance,
  ) async {
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(
      NemesisNativeProtocol.subtitleStyle,
      appearance.toCastStyleJson(),
    ));
  }

  @override
  Future<void> setShuffle(CastSession session, bool enabled) async {
    if (!session.capability.shuffle) {
      throw UnsupportedCastCommand('shuffle', kind);
    }
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'SetShuffleQueue',
      'arguments': {'ShuffleMode': enabled ? 'Shuffle' : 'Sorted'},
    }));
  }

  @override
  Future<void> setRepeatMode(CastSession session, CastRepeatMode mode) async {
    if (!session.capability.repeat) {
      throw UnsupportedCastCommand('repeat', kind);
    }
    final active = _requireActive(session);
    final value = switch (mode) {
      CastRepeatMode.off => 'RepeatNone',
      CastRepeatMode.all => 'RepeatAll',
      CastRepeatMode.one => 'RepeatOne',
    };
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'SetRepeatMode',
      'arguments': {'RepeatMode': value},
    }));
  }

  // Casting playback-rate fix: gets `capability.playbackRate` "for
  // free" via `CastCapability.full` (same as every other flag this
  // transport reports) since this is our own protocol on both ends —
  // the TV app just needs to actually apply `Rate` from this command
  // once it exists. `_applyState` below also reads a `playbackRate`
  // field back from the receiver's own state pushes, the same
  // authoritative-correction pattern already used for
  // `activeSubtitleTrackId`/`activeAudioTrackId`.
  @override
  Future<void> setPlaybackRate(CastSession session, double rate) async {
    if (!session.capability.playbackRate) {
      throw UnsupportedCastCommand('setPlaybackRate', kind);
    }
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': 'SetPlaybackRate',
      'arguments': {'Rate': rate},
    }));
    session.playbackRateNotifier.value = rate;
  }

  Future<void> _command(
    CastSession session,
    String name,
    bool supported,
    String commandLabel,
  ) async {
    if (!supported) {
      throw UnsupportedCastCommand(commandLabel, kind);
    }
    final active = _requireActive(session);
    active.handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
      'name': name,
      'arguments': const {},
    }));
  }
}

/// Thrown by [NemesisNativeTransport.connect] when the TV doesn't
/// recognize (or never had) a saved session for this phone. Its
/// [toString] doubles as a reasonable generic error message for
/// `CastManager`'s existing "surface a failed connect as a short-lived
/// `.error` session" handling (see cast_manager.dart), but Phase 7's UI
/// is expected to special-case `is NemesisPairingRequiredException`
/// instead, to prompt for the on-screen code and call
/// `CastManager.instance.submitNativePairingCode` rather than just
/// showing this message and giving up.
class NemesisPairingRequiredException implements Exception {
  final CastDevice device;

  const NemesisPairingRequiredException(this.device);

  @override
  String toString() =>
      'Pairing required — enter the code shown on ${device.displayName}.';
}

/// Everything discovery learned about one TV from one mDNS sweep.
class _NemesisNativeDeviceInfo {
  final String tvDeviceId;
  final String displayName;
  final String host;
  final int port;

  const _NemesisNativeDeviceInfo({
    required this.tvDeviceId,
    required this.displayName,
    required this.host,
    required this.port,
  });

  CastDevice toCastDevice() => CastDevice(
        id: '${NemesisNativeTransport._idPrefix}$tvDeviceId',
        displayName: displayName,
        transports: const {
          CastTransportKind.nemesisNative: CastCapability.full,
        },
      );
}

/// A WebSocket connection plus the minimal request/response plumbing the
/// pairing handshake needs (`hello`/`helloAck`, `resume`/`resumeResult`,
/// etc.) before a `CastSession` exists to hang state on. Every incoming
/// frame is decoded once and broadcast to any number of concurrent
/// [waitFor] calls via a broadcast StreamController — deliberately not
/// using `package:async`'s `StreamQueue` for this (which would pull in a
/// dependency this project doesn't otherwise declare directly) since a
/// plain `firstWhere` on a broadcast stream does the same job for the
/// small, non-overlapping set of request/response pairs this protocol
/// actually needs.
class _OpenHandshake {
  final WebSocketChannel _channel;
  final StreamController<NemesisNativeMessage> _messages =
      StreamController<NemesisNativeMessage>.broadcast();
  StreamSubscription<dynamic>? _rawSubscription;
  bool _closed = false;

  _OpenHandshake(this._channel) {
    _rawSubscription = _channel.stream.listen(
      (raw) {
        if (raw is! String) return;
        try {
          _messages.add(NemesisNativeMessage.decode(raw));
        } catch (_) {
          // Malformed frame — ignore rather than crash the whole
          // session over one bad message.
        }
      },
      onDone: () {
        _closed = true;
        unawaited(_messages.close());
      },
      onError: (_) {
        _closed = true;
        unawaited(_messages.close());
      },
    );
  }

  bool get isClosed => _closed;

  void send(NemesisNativeMessage message) {
    _channel.sink.add(message.encode());
  }

  Future<NemesisNativeMessage> waitFor(String type) {
    return _messages.stream.firstWhere((m) => m.type == type);
  }

  /// Switches this handshake from "one-off request/response" mode into
  /// "long-lived session state feed" mode once pairing succeeds — the
  /// same underlying broadcast stream keeps being fed (so a late-arriving
  /// `waitFor` from the tail end of the handshake still resolves), but
  /// [onMessage] additionally gets every message for the rest of the
  /// session's lifetime, and [onDone] fires if the socket closes.
  void becomeSessionChannel(
    void Function(NemesisNativeMessage message) onMessage,
    void Function() onDone,
  ) {
    _messages.stream.listen(onMessage);
    if (_closed) {
      onDone();
    } else {
      // StreamSubscription.onDone() REPLACES whatever handler was set in
      // the constructor rather than adding to it, so this has to redo
      // that original "socket closed -> stop feeding _messages" work
      // itself before calling the session's own onDone — otherwise a
      // socket drop after becomeSessionChannel() would leave _messages
      // open forever (harmless in practice since nothing reads it after
      // this point, but sloppy) and, worse, [isClosed] would never flip
      // to true for any later reconnect logic that checks it.
      void handleTermination() {
        _closed = true;
        unawaited(_messages.close());
        onDone();
      }

      _rawSubscription?.onDone(handleTermination);
      // Same replacement caveat as onDone above — a raw socket error
      // (not a clean close) needs to reach the session as "connection
      // lost" too, not just disappear because the constructor's
      // original onError handler got swapped out.
      _rawSubscription?.onError((_) => handleTermination());
    }
  }

  Future<void> close() async {
    _closed = true;
    await _rawSubscription?.cancel();
    unawaited(_messages.close());
    await _channel.sink.close();
  }
}

/// The live, paired session's WebSocket plus the `CastSession` it feeds.
/// Kept separate from [_OpenHandshake] itself so the request/response
/// helper stays a small, reusable thing the pairing flow also uses,
/// rather than growing session-state-sync concerns of its own.
class _ActiveNativeSession {
  final String tvDeviceId;
  final _OpenHandshake handshake;
  final CastSession session;
  final Future<void> Function(String tvDeviceId) forgetPairing;

  // CASTING FIX (miniplayer icon reverts / needs a second Play tap when
  // switching items mid-session): [NemesisNativeTransport.load]/
  // [loadQueue] set playbackState to `.loading` immediately so the mini
  // player reflects the switch right away — but the receiver itself
  // typically drops back through an "idle"/"connected"/"ready"-ish state
  // push while it tears down the item that was already playing, just
  // before it actually starts loading the new one. Applying that push
  // as-is clobbered the just-set `.loading` state back to idle, which
  // is what read as "just sits there until I hit Play again" (the
  // explicit Play command masked the wrong state rather than actually
  // being needed). [markLoadIssued] lets [_applyState] recognize that
  // window and ignore an idle-ish push that's almost certainly stale
  // transition noise rather than a genuine stop.
  DateTime? _lastLoadIssuedAt;
  static const _loadSettleGrace = Duration(seconds: 8);

  void markLoadIssued() {
    _lastLoadIssuedAt = DateTime.now();
  }

  // RECEIVER-ADVANCE FIX (song changes on the TV, phone keeps showing
  // the old one — same fix as GoogleCastTransport/JellyfinRemoteTransport,
  // see their own doc comments): `session.currentItem` here only ever
  // got written by this class's own load()/loadQueue() calls, never by
  // anything the receiver reports back on its own — so a queue that
  // advances under the TV's own steam (natural end-of-track, or a skip
  // driven from the TV side rather than this app) left every "now
  // playing" surface in the app frozen on whichever item was first sent.
  // `loadedItems` is exactly the set of MediaItems most recently handed
  // to the receiver (mirrors GoogleCastTransport's `_loadedItems`),
  // meant to be matched against whatever item identifier the receiver's
  // periodic `state` push reports is actually playing.
  //
  // IMPORTANT — needs a receiver-side change too: unlike Google Cast's
  // `MediaStatus.mediaInformation.contentId` (a field the SDK already
  // reports for free), this app's own `state` message payload
  // (NemesisNativeProtocol.state) has no field today that identifies
  // *which* item is currently playing — `_applyState` below only reads
  // playback state/position/duration/volume/track indices, none of
  // which say "and here's the item id". `_applyState` is written to
  // read `payload['itemId']` if it's present, but until the TV-side
  // receiver (delivered separately from this Dart codebase) is updated
  // to actually include the currently-playing item's id in every
  // `state` push, this stays a no-op — nothing here can invent an item
  // id the wire message never sends.
  List<MediaItem> loadedItems = const [];

  /// DEFAULT SUBTITLE: which items already got their default subtitle on
  /// the receiver — see [AutoSubtitleTracker].
  final AutoSubtitleTracker autoSubtitle = AutoSubtitleTracker();

  _ActiveNativeSession(
    this.tvDeviceId,
    this.handshake,
    this.session,
    this.forgetPairing,
  );

  void _handleMessage(NemesisNativeMessage message) {
    switch (message.type) {
      case NemesisNativeProtocol.state:
        _applyState(message.payload);
        break;
      case NemesisNativeProtocol.error:
        _applyError(message.payload);
        break;
      case NemesisNativeProtocol.bye:
        // Graceful, TV-initiated end of session — distinguished from an
        // unexplained socket drop (handled in _handleDone) by flipping
        // to `.disconnected` rather than `.error`, since nothing here
        // actually went wrong.
        session.connectionState.value = CastConnectionState.disconnected;
        break;
      default:
        // Anything else (a stray hello/pairing-phase message arriving
        // late) is safely ignored once the session is active.
        break;
    }
  }

  void _handleDone() {
    if (session.connectionState.value == CastConnectionState.disconnected) {
      // Already handled via an explicit `bye` above — don't overwrite a
      // graceful disconnect with a scarier-looking error state.
      return;
    }
    session.connectionState.value = CastConnectionState.error;
    session.playbackState.value = CastPlaybackState.error;
    session.lastError.value = '${session.device.displayName} lost connection.';
  }

  void _applyState(Map<String, dynamic> payload) {
    final receiverState = payload['receiverState'] as String?;
    final playback = _playbackStateFor(receiverState);

    if (playback != null) {
      // CASTING FIX: see [_lastLoadIssuedAt]'s doc comment above — an
      // idle-ish push (not a real stop/end/error) landing within the
      // grace window right after we issued a load is almost certainly
      // stale transition noise from the receiver tearing down whatever
      // was playing before, not a signal that the new item never
      // started. Skip applying it so it can't clobber the optimistic
      // `.loading` state [load]/[loadQueue] already set; a genuine
      // 'stopped'/'ended'/'error' still always applies immediately.
      final since = _lastLoadIssuedAt;
      final withinGrace =
          since != null && DateTime.now().difference(since) < _loadSettleGrace;
      final isIdleish = playback == CastPlaybackState.idle;
      if (!(withinGrace && isIdleish)) {
        session.playbackState.value = playback;
        if (playback != CastPlaybackState.idle) _lastLoadIssuedAt = null;
      }
    }

    // A subset of NemesisReceiverState values represent connection
    // trouble rather than playback trouble — e.g. the receiver reporting
    // its own `error` state most likely means the whole session is in
    // trouble, not just "nothing is playing right now".
    if (receiverState == NemesisReceiverState.error.name) {
      session.connectionState.value = CastConnectionState.error;
    }

    final positionTicks = payload['positionTicks'];
    if (positionTicks is num) {
      // SMOOTH-SEEK-BAR FIX: reportPosition() feeds this receiver-pushed
      // sample to the session's local interpolator instead of writing
      // position.value straight through, so the seek bar keeps advancing
      // smoothly between whatever cadence the receiver pushes state
      // messages on, rather than stepping on each message.
      session.reportPosition(Duration(microseconds: positionTicks ~/ 10));
    }
    final durationTicks = payload['durationTicks'];
    if (durationTicks is num) {
      session.duration.value = Duration(microseconds: durationTicks ~/ 10);
    }
    final volume = payload['volume'];
    if (volume is num) {
      session.volume.value = volume.clamp(0.0, 1.0).toDouble();
    }
    final audioIndex = payload['audioStreamIndex'];
    if (audioIndex is int) session.activeAudioTrackId.value = audioIndex;
    final subtitleIndex = payload['subtitleStreamIndex'];
    if (subtitleIndex is int) session.activeSubtitleTrackId.value = subtitleIndex;
    final playbackRate = payload['playbackRate'];
    if (playbackRate is num) {
      session.playbackRateNotifier.value = playbackRate.toDouble();
    }

    // RECEIVER-ADVANCE FIX: see loadedItems' doc comment above — only
    // takes effect once the receiver actually sends this field.
    final reportedItemId = payload['itemId'];
    if (reportedItemId is String &&
        reportedItemId != session.currentItem.value?.id) {
      for (final candidate in loadedItems) {
        if (candidate.id == reportedItemId) {
          session.currentItem.value = candidate;
          break;
        }
      }
    }

    // DEFAULT SUBTITLE: the start index sent with the load is only a
    // request — a receiver may ignore it, and items it advances to by
    // itself never got one. The first time an item is seen playing without
    // any subtitle, switch its default one on (once; a later Off or pick
    // is never overridden).
    if (session.capability.subtitleTrackSelection &&
        (session.playbackState.value == CastPlaybackState.playing ||
            session.playbackState.value == CastPlaybackState.paused)) {
      final playingItem = session.currentItem.value;
      final applyIndex = autoSubtitle.indexToApply(
        playingId: playingItem?.id,
        item: playingItem,
        reportedSubtitleIndex: subtitleIndex is int ? subtitleIndex : null,
      );
      if (applyIndex != null) {
        session.activeSubtitleTrackId.value = applyIndex;
        handshake.send(NemesisNativeMessage(NemesisNativeProtocol.command, {
          'name': 'SetSubtitleStreamIndex',
          'arguments': {'Index': applyIndex},
        }));
      }
    }
  }

  void _applyError(Map<String, dynamic> payload) {
    final message = payload['message'] as String?;
    session.lastError.value = message ?? 'Unknown error from ${session.device.displayName}.';

    if (payload['code'] == NemesisNativeProtocol.errorCodeSessionRevoked) {
      unawaited(forgetPairing(tvDeviceId));
      session.connectionState.value = CastConnectionState.error;
    }
  }

  CastPlaybackState? _playbackStateFor(String? receiverState) {
    if (receiverState == null) return null;
    switch (receiverState) {
      case 'idle':
      case 'ready':
      case 'connecting':
      case 'connected':
        return CastPlaybackState.idle;
      case 'loading':
        return CastPlaybackState.loading;
      case 'playing':
        return CastPlaybackState.playing;
      case 'paused':
        return CastPlaybackState.paused;
      case 'buffering':
        return CastPlaybackState.buffering;
      case 'stopped':
        return CastPlaybackState.stopped;
      case 'ended':
        return CastPlaybackState.ended;
      case 'error':
        return CastPlaybackState.error;
      default:
        return null;
    }
  }
}
