// Mock/loopback receiver test for NemesisNativeTransport (Phase 6).
//
// Per the Phase 2 architecture doc's Decision B: the real Nemesis TV
// receiver app is a separately-scheduled project, not built here. What
// THIS file provides instead is a minimal, in-process fake receiver
// (`_MockNemesisReceiver` below) that speaks just enough of
// `nemesis_native_protocol.dart`'s wire format over a real local
// WebSocket to drive `NemesisNativeTransport` through discovery-bypass
// -> pairing -> Quick Connect handoff -> load -> commands -> push state
// -> disconnect, end to end. It is deliberately NOT a template for the
// real TV app (no actual media playback, no real Jellyfin calls on the
// "TV" side) — it exists purely to give this transport's message-framing
// and state-machine logic a real socket to talk to instead of being
// verified by manual code review alone, the way Phases 3-5 had to be.
//
// mDNS discovery itself is intentionally NOT exercised here — real
// multicast UDP is frequently unavailable or sandboxed away in CI/test
// environments regardless of platform, and that's `package:multicast_dns`
// talking to the OS, not application logic this project owns. Tests
// below use `NemesisNativeTransport.debugRegisterDiscoveredDevice` (an
// `@visibleForTesting` seam added specifically for this) to hand the
// transport a `CastDevice` pointing at the mock receiver's real
// 127.0.0.1 loopback port, skipping discovery entirely.
//
// Run with: `flutter test test/casting/nemesis_native_transport_test.dart`
// This sandbox has no Flutter/Dart toolchain, so this has NOT actually
// been run — see PHASE6 handoff for what that means for how much trust
// to place in it versus the rest of Phase 6.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/casting/models/cast_capability.dart';
import 'package:nemesis/casting/models/cast_device.dart';
import 'package:nemesis/casting/models/cast_states.dart';
import 'package:nemesis/casting/native/nemesis_native_protocol.dart';
import 'package:nemesis/casting/transports/nemesis_native_transport.dart';
import 'package:nemesis/player/models/media_item.dart';

/// The correct on-screen pairing code for every test below — a real TV
/// would generate this randomly per pairing attempt; the mock always
/// expects this fixed value so tests don't need a side channel to learn
/// what the "TV" is displaying.
const _validPairingCode = '123456';

void main() {
  group('NemesisNativeTransport against a mock/loopback receiver', () {
    late _MockNemesisReceiver receiver;
    late NemesisNativeTransport transport;
    late CastDevice device;

    // In-memory stand-ins for the two dependencies NemesisNativeTransport
    // takes as constructor injections specifically so this test doesn't
    // need to fake flutter_secure_storage's platform channel or a real
    // Jellyfin server — see the transport's own constructor doc comment
    // for why those two specifically are injected rather than exercised
    // for real.
    final pairingStore = <String, String>{};
    var quickConnectAuthorizeCalls = <String>[];

    setUp(() async {
      receiver = await _MockNemesisReceiver.start();
      quickConnectAuthorizeCalls = [];

      transport = NemesisNativeTransport(
        savePairing: (tvId, token) async => pairingStore[tvId] = token,
        loadPairing: (tvId) async => pairingStore[tvId],
        forgetPairing: (tvId) async => pairingStore.remove(tvId),
        authorizeQuickConnect: (code) async {
          quickConnectAuthorizeCalls.add(code);
          // A real JellyfinClient.dio.post(...) either returns
          // normally (2xx) or throws — mirrored here by just returning,
          // since this test's "TV" doesn't actually check that this was
          // called with a server-issued code, only that the transport
          // called it with whatever code the mock sent as
          // quickConnectCode.
        },
      );

      device = CastDevice(
        id: 'nemesisNative:${receiver.tvDeviceId}',
        displayName: 'Mock Nemesis TV',
        transports: const {CastTransportKind.nemesisNative: CastCapability.full},
      );
      transport.debugRegisterDiscoveredDevice(
        device,
        host: InternetAddress.loopbackIPv4.address,
        port: receiver.port,
      );
    });

    tearDown(() async {
      pairingStore.clear();
      await receiver.close();
    });

    test('connect() throws NemesisPairingRequiredException when unpaired', () async {
      expect(
        () => transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );
    });

    test(
      'submitPairingCode() completes pairing, runs Quick Connect, and '
      'returns a connected session',
      () async {
        // Mirrors the real flow: the UI calls connect() first (which
        // opens the socket and fails requiring pairing), then
        // submitPairingCode() once the person types the code.
        await expectLater(
          transport.connect(device),
          throwsA(isA<NemesisPairingRequiredException>()),
        );

        final session = await transport.submitPairingCode(device, _validPairingCode);

        expect(session.connectionState.value, CastConnectionState.connected);
        expect(session.capability, CastCapability.full);
        expect(pairingStore[receiver.tvDeviceId], receiver.issuedSessionToken);
        // The phone approved exactly the code the "TV" said it got from
        // its own (mocked) /QuickConnect/Initiate call — never the
        // phone's own token, which is the entire point of Phase 6's
        // security design.
        expect(quickConnectAuthorizeCalls, [receiver.quickConnectCode]);

        await transport.disconnect(session);
      },
    );

    test('a wrong pairing code is rejected without touching Quick Connect', () async {
      await expectLater(
        transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );

      await expectLater(
        transport.submitPairingCode(device, 'wrong-code'),
        throwsA(isA<Exception>()),
      );
      expect(quickConnectAuthorizeCalls, isEmpty);
    });

    test('connect() resumes an existing pairing without asking for a code again', () async {
      await expectLater(
        transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );
      final firstSession = await transport.submitPairingCode(device, _validPairingCode);
      // Ends the first connection before simulating "app restarted, TV
      // still remembers this phone" below — closer to the real scenario
      // than leaving the first socket dangling alongside a second one.
      await transport.disconnect(firstSession);

      // Fresh transport instance, same in-memory pairing store — models
      // "app restarted, TV still remembers this phone" rather than
      // reusing the same live socket.
      final secondTransport = NemesisNativeTransport(
        savePairing: (tvId, token) async => pairingStore[tvId] = token,
        loadPairing: (tvId) async => pairingStore[tvId],
        forgetPairing: (tvId) async => pairingStore.remove(tvId),
        authorizeQuickConnect: (code) async {},
      );
      secondTransport.debugRegisterDiscoveredDevice(
        device,
        host: InternetAddress.loopbackIPv4.address,
        port: receiver.port,
      );

      final session = await secondTransport.connect(device);
      expect(session.connectionState.value, CastConnectionState.connected);
      await secondTransport.disconnect(session);
    });

    test('load() and play() reach the receiver with plain identifiers, '
        'never a baked stream URL', () async {
      await expectLater(
        transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );
      final session = await transport.submitPairingCode(device, _validPairingCode);

      const item = MediaItem(
        id: 'item-42',
        title: 'Test Movie',
        subtitle: '',
        streamUrl: 'https://phone-jellyfin.example.com/secret-api-key-stuff',
      );
      await transport.load(session, item);
      await transport.play(session);

      final loadMessage = await receiver.waitForMessage(NemesisNativeProtocol.load);
      expect(loadMessage.payload['itemId'], 'item-42');
      // The whole point of this transport's load() differing from
      // GoogleCastTransport's — see the class doc comment — is that the
      // phone's own baked, credential-bearing streamUrl is never sent.
      expect(loadMessage.payload.containsKey('streamUrl'), isFalse);
      expect(jsonEncode(loadMessage.payload).contains('secret-api-key-stuff'), isFalse);

      final playMessage = await receiver.waitForMessage(NemesisNativeProtocol.command);
      expect(playMessage.payload['name'], 'Play');

      await transport.disconnect(session);
    });

    test('push "state" messages from the receiver update the CastSession',
        () async {
      await expectLater(
        transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );
      final session = await transport.submitPairingCode(device, _validPairingCode);

      receiver.pushState(
        receiverState: 'playing',
        positionTicks: 50 * 10000000, // 50s in .NET ticks
        durationTicks: 120 * 10000000,
        volume: 0.75,
      );

      // Push-based — no polling on the phone side — so this should land
      // very quickly; a short pump is enough rather than a real delay.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(session.playbackState.value, CastPlaybackState.playing);
      expect(session.position.value, const Duration(seconds: 50));
      expect(session.duration.value, const Duration(seconds: 120));
      expect(session.volume.value, 0.75);

      await transport.disconnect(session);
    });

    test('an unexpected socket drop flips the session to .error, not '
        '.disconnected', () async {
      await expectLater(
        transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );
      final session = await transport.submitPairingCode(device, _validPairingCode);

      await receiver.simulateCrash();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(session.connectionState.value, CastConnectionState.error);
      expect(session.lastError.value, isNotNull);
    });

    test('a graceful "bye" from the receiver flips the session to '
        '.disconnected, not .error', () async {
      await expectLater(
        transport.connect(device),
        throwsA(isA<NemesisPairingRequiredException>()),
      );
      final session = await transport.submitPairingCode(device, _validPairingCode);

      receiver.sendBye();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(session.connectionState.value, CastConnectionState.disconnected);
    });
  });
}

/// A minimal fake Nemesis TV — just enough server-side protocol logic
/// (over a real `dart:io` WebSocket, since a real TV receiver would run
/// as the server, not the client `web_socket_channel` is used for on the
/// phone side) to drive the transport through a full pairing + Quick
/// Connect + load/command/state cycle.
class _MockNemesisReceiver {
  final HttpServer _server;
  final String tvDeviceId;
  final String quickConnectCode;
  final String issuedSessionToken;

  WebSocket? _socket;
  final StreamController<NemesisNativeMessage> _received =
      StreamController.broadcast();

  _MockNemesisReceiver._(
    this._server, {
    required this.tvDeviceId,
    required this.quickConnectCode,
    required this.issuedSessionToken,
  }) {
    _server.listen((request) async {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      _socket = socket;
      socket.listen(
        (raw) {
          if (raw is! String) return;
          final message = NemesisNativeMessage.decode(raw);
          _received.add(message);
          _handle(message);
        },
        onDone: () {},
      );
    });
  }

  static Future<_MockNemesisReceiver> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _MockNemesisReceiver._(
      server,
      tvDeviceId: 'mock-tv-1',
      quickConnectCode: 'QC-CODE-1',
      issuedSessionToken: 'session-token-abc',
    );
  }

  int get port => _server.port;

  void _send(NemesisNativeMessage message) {
    _socket?.add(message.encode());
  }

  void _handle(NemesisNativeMessage message) {
    switch (message.type) {
      case NemesisNativeProtocol.hello:
        _send(NemesisNativeMessage(NemesisNativeProtocol.helloAck, {
          'protocolVersion': NemesisNativeProtocol.protocolVersion,
          'tvDeviceId': tvDeviceId,
          'tvDeviceName': 'Mock Nemesis TV',
        }));
        break;

      case NemesisNativeProtocol.resume:
        final ok = message.payload['sessionToken'] == issuedSessionToken;
        _send(NemesisNativeMessage(NemesisNativeProtocol.resumeResult, {
          'success': ok,
          if (!ok) 'reason': 'Unknown session token.',
        }));
        break;

      case NemesisNativeProtocol.pairCode:
        final ok = message.payload['code'] == _validPairingCode;
        _send(NemesisNativeMessage(NemesisNativeProtocol.pairResult, {
          'success': ok,
          if (ok) 'sessionToken': issuedSessionToken,
          if (!ok) 'reason': 'Incorrect code.',
        }));
        break;

      case NemesisNativeProtocol.requestQuickConnect:
        _send(NemesisNativeMessage(NemesisNativeProtocol.quickConnectCode, {
          'quickConnectCode': quickConnectCode,
        }));
        break;

      case NemesisNativeProtocol.quickConnectApproved:
        // A real TV would poll /QuickConnect/Connect against its own
        // Jellyfin server here. The mock just declares success.
        _send(const NemesisNativeMessage(
          NemesisNativeProtocol.quickConnectResult,
          {'success': true},
        ));
        break;

      case NemesisNativeProtocol.load:
      case NemesisNativeProtocol.command:
        // No fake playback state machine needed beyond what the
        // individual tests explicitly assert via pushState() — the
        // "was this message received at all, with what payload" check
        // is what waitForMessage() is for.
        break;

      case NemesisNativeProtocol.bye:
        break;
    }
  }

  /// Waits for the next message of [type] the transport sends to this
  /// mock — lets a test assert on exactly what `load()`/commands put on
  /// the wire.
  Future<NemesisNativeMessage> waitForMessage(String type) {
    return _received.stream.firstWhere((m) => m.type == type);
  }

  void pushState({
    required String receiverState,
    int? positionTicks,
    int? durationTicks,
    double? volume,
  }) {
    _send(NemesisNativeMessage(NemesisNativeProtocol.state, {
      'receiverState': receiverState,
      if (positionTicks != null) 'positionTicks': positionTicks,
      if (durationTicks != null) 'durationTicks': durationTicks,
      if (volume != null) 'volume': volume,
    }));
  }

  void sendBye() {
    _send(const NemesisNativeMessage(NemesisNativeProtocol.bye));
  }

  /// Simulates the TV disappearing without a graceful goodbye (powered
  /// off, network drop) — just slams the socket shut.
  Future<void> simulateCrash() async {
    await _socket?.close();
  }

  Future<void> close() async {
    await _socket?.close();
    await _received.close();
    await _server.close(force: true);
  }
}
