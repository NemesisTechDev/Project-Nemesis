import 'dart:convert';

/// The wire format `NemesisNativeTransport` speaks to a paired Nemesis TV
/// receiver over a plain WebSocket. This file is the one place that
/// format is defined — both this phone-side transport and (once Decision
/// B's separate project builds it) the TV receiver app implement against
/// this exact contract, so it's written as if it already has a second
/// reader, not just inlined into the transport.
///
/// Every message is a single JSON object per WebSocket text frame:
/// `{"type": "...", "payload": {...}}`. No binary frames, no
/// message-framing beyond "one JSON object per frame" — a local
/// phone<->TV control channel carrying small, infrequent messages doesn't
/// need anything heavier.
class NemesisNativeProtocol {
  NemesisNativeProtocol._();

  /// mDNS service type the TV receiver advertises itself under, and the
  /// phone browses for. Namespaced under `_nemesis-cast` rather than a
  /// generic name so it can never collide with another app's own mDNS
  /// service on the same network.
  static const String serviceType = '_nemesis-cast._tcp';

  /// Bumped only on a wire-incompatible change. `helloAck` echoes this so
  /// a future protocol v2 phone talking to a v1-only TV (or vice versa)
  /// can fail with a clear "update the other side" error instead of a
  /// confusing parse failure several messages later.
  static const int protocolVersion = 1;

  /// Path the phone connects the WebSocket to — `ws://{host}:{port}/nemesis-cast`.
  static const String path = '/nemesis-cast';

  // ---------------------------------------------------------------------
  // Message types
  // ---------------------------------------------------------------------

  /// Phone -> TV. First message on every fresh connection, pairing or
  /// not. `{protocolVersion, phoneDeviceId, phoneDeviceName}`.
  static const String hello = 'hello';

  /// TV -> phone. Response to [hello]. `{protocolVersion, tvDeviceId,
  /// tvDeviceName}`. Deliberately does NOT say whether this phone is
  /// already paired — that's resolved by whether [resume] succeeds, not
  /// asserted up front, so the TV never has to maintain "is this
  /// connecting socket the same phone as that stored token" logic before
  /// the phone proves it via the token itself.
  static const String helloAck = 'helloAck';

  /// Phone -> TV. Sent right after [helloAck] when the phone already has
  /// a locally-stored session token for this TV (see
  /// `StorageService.getNativePairingToken`) — skips re-entering the
  /// on-screen pairing code on every reconnect. `{sessionToken}`.
  static const String resume = 'resume';

  /// TV -> phone. `{success, reason?}`. `success: false` (token unknown,
  /// revoked, or the TV was factory-reset since) means the phone must
  /// fall back to [pairCode] — the caller is expected to have the person
  /// re-enter the code shown on the TV's screen at that point.
  static const String resumeResult = 'resumeResult';

  /// Phone -> TV. The code the person read off the TV's screen and typed
  /// into the phone. `{code}`.
  static const String pairCode = 'pairCode';

  /// TV -> phone. `{success, sessionToken?, reason?}`. On success, the
  /// phone persists `sessionToken` (see `StorageService
  /// .saveNativePairing`) so the next connection can use [resume]
  /// instead of asking for the code again.
  static const String pairResult = 'pairResult';

  /// Phone -> TV. Sent once pairing is established, before any media is
  /// loaded — kicks off the TV obtaining its OWN Jellyfin identity via
  /// Quick Connect, per the master prompt's "do not send Jellyfin tokens
  /// over the local connection" security rule. Empty payload.
  static const String requestQuickConnect = 'requestQuickConnect';

  /// TV -> phone. The TV has called Jellyfin's own `/QuickConnect
  /// /Initiate` (using its own DeviceId, not the phone's) and is handing
  /// the resulting short code back to the phone to approve.
  /// `{quickConnectCode}`.
  static const String quickConnectCode = 'quickConnectCode';

  /// Phone -> TV. Sent after the phone has successfully called Jellyfin's
  /// `/QuickConnect/Authorize?Code=...` (via the phone's own, *already
  /// authenticated* `JellyfinClient.dio` — no new auth path) to approve
  /// the code on the user's behalf. This does not itself confirm the TV
  /// finished authenticating — see [quickConnectResult]. Empty payload.
  static const String quickConnectApproved = 'quickConnectApproved';

  /// TV -> phone. The TV has polled `/QuickConnect/Connect` until
  /// authorized and exchanged it for its own `AccessToken`/`UserId` via
  /// `/Users/AuthenticateWithQuickConnect`. `{success, reason?}`. Once
  /// `success: true` arrives, the TV has never seen the phone's Jellyfin
  /// token — only its own, freshly minted one.
  static const String quickConnectResult = 'quickConnectResult';

  /// Phone -> TV. Tells the TV which Jellyfin item to load and start
  /// playing — deliberately just identifiers/metadata, never a
  /// pre-built, api_key-baked stream URL the way GoogleCastTransport's
  /// `load()` sends (Phase 5) — the TV resolves its own PlaybackInfo/
  /// stream URL using the Jellyfin identity it obtained via Quick
  /// Connect above, exactly per the master prompt's "the Nemesis TV
  /// application should retrieve and play the media directly from
  /// Jellyfin whenever technically possible" / "the phone should NOT
  /// continuously proxy the actual video stream" rules. See
  /// `NemesisNativeTransport.load()` for the full payload shape.
  static const String load = 'load';

  /// Phone -> TV. FOLLOW-UP FIX (flagged in Phase 11, addressed here):
  /// the multi-item counterpart to [load], added alongside
  /// `CastManager.playQueue()`. Same per-item identifiers/metadata
  /// shape as [load] (still never a pre-built stream URL — same
  /// Jellyfin-identity-resolves-its-own-PlaybackInfo principle), just
  /// an `items` array instead of one item's fields inline, plus
  /// `startIndex`. Speculative in the same sense every other message in
  /// this file is: there's no built Nemesis TV receiver yet (Decision B)
  /// to actually confirm this shape against, so this is written to be
  /// as close a multi-item mirror of [load] as possible rather than a
  /// materially different design, minimizing what the receiver side
  /// would need to reconcile once it exists.
  static const String loadQueue = 'loadQueue';

  /// Phone -> TV. `{name, arguments}` — `name` is one of `Play`, `Pause`,
  /// `Stop`, `Seek`, `SetVolume`, `SetAudioStreamIndex`,
  /// `SetSubtitleStreamIndex`, `NextTrack`, `PreviousTrack`,
  /// `SetShuffleQueue` (`{ShuffleMode: "Shuffle"|"Sorted"}`), or
  /// `SetRepeatMode` (`{RepeatMode: "RepeatNone"|"RepeatAll"|
  /// "RepeatOne"}`) — the latter two added in Casting Phase 12 for the
  /// audio transport row's shuffle/repeat buttons. Named the
  /// same as Jellyfin's own remote-control command strings (see
  /// `JellyfinRemoteTransport`) — not because the TV forwards them to
  /// Jellyfin verbatim, but so anyone who already knows Jellyfin's
  /// command vocabulary from Phase 4 doesn't have to learn a second,
  /// arbitrarily-different one for this transport.
  static const String command = 'command';

  /// Phone -> TV. Live subtitle appearance, sent whenever the user
  /// changes Settings > Subtitle Style (and on connect/each load).
  /// `{foregroundColor, backgroundColor, edgeColor}` as `#RRGGBBAA`,
  /// `edgeType` (`NONE|OUTLINE|DROP_SHADOW|RAISED|DEPRESSED`),
  /// `fontScale` (1.0 = default), `fontStyle` (`NORMAL|BOLD`),
  /// `fontGenericFamily` (Cast `TextTrackStyle` names) and
  /// `bottomOffset` (fraction of the picture height above its bottom
  /// edge, default 0.05). The TV should apply it to the subtitles it is
  /// drawing immediately, without reloading the media.
  static const String subtitleStyle = 'subtitleStyle';

  /// TV -> phone. Pushed on every state change — no polling from the
  /// phone side at all, matching the "no manual polling needed here"
  /// approach GoogleCastTransport already established for a fully
  /// push-capable transport (Phase 5). `{receiverState, positionTicks,
  /// durationTicks, volume, audioStreamIndex?, subtitleStreamIndex?}`.
  /// `receiverState` is one of `NemesisReceiverState`'s enum names (see
  /// `cast_states.dart`) — the merged connection+playback machine that
  /// enum was reserved for back in Phase 3.
  static const String state = 'state';

  /// TV -> phone, either direction really, but only ever sent by the TV
  /// in practice. Out-of-band error notice that doesn't necessarily
  /// change `receiverState` (e.g. "seek target out of range" is worth
  /// surfacing without tearing down the session). `{message, code?}`.
  static const String error = 'error';

  /// Either direction. Graceful "I'm ending this session on purpose"
  /// notice — lets the receiving side distinguish an expected
  /// disconnect (flip to `CastConnectionState.disconnected`) from the
  /// socket just dying (flip to `.error`, per how `JellyfinRemoteTransport`
  /// already treats an unexplained loss of its target). Empty payload.
  static const String bye = 'bye';

  // ---------------------------------------------------------------------
  // Known error codes carried in an [error] message's `code` field —
  // just the ones the phone side needs to react to specially rather than
  // just surfacing `message` as-is.
  // ---------------------------------------------------------------------

  /// The TV was reset/unpaired independently of this phone (factory
  /// reset, "forget all paired devices" on the TV, etc.) — the phone
  /// should forget its locally-stored session token for this TV (see
  /// `StorageService.forgetNativePairing`) rather than keep retrying
  /// [resume] with a token the TV will never accept again.
  static const String errorCodeSessionRevoked = 'sessionRevoked';
}

/// One decoded message. Plain data holder — encoding/decoding lives here
/// so the transport never hand-rolls JSON shapes inline at each call
/// site.
class NemesisNativeMessage {
  final String type;
  final Map<String, dynamic> payload;

  const NemesisNativeMessage(this.type, [this.payload = const {}]);

  String encode() => jsonEncode({'type': type, 'payload': payload});

  static NemesisNativeMessage decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Nemesis Native message was not a JSON object.');
    }
    final map = Map<String, dynamic>.from(decoded);
    final type = map['type'];
    if (type is! String) {
      throw const FormatException('Nemesis Native message is missing "type".');
    }
    final payload = map['payload'];
    return NemesisNativeMessage(
      type,
      payload is Map ? Map<String, dynamic>.from(payload) : const {},
    );
  }

  @override
  String toString() => 'NemesisNativeMessage($type, $payload)';
}
