// PHASE 5: DlnaTransport against a fake AirScreen-style renderer
// (fake_dlna_renderer.dart). Covers the Phase 1 to 4 behaviour that can be
// checked without a TV: slow Play/Pause confirmation, seek units and
// verification, natural end vs stop from the remote, two quick taps, a
// disconnect during a load.
//
// The imports are relative so the file works whatever the package is called.
// Real-time tests (they wait for the transport's 1 s poller): expect about
// two minutes for the whole file.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import '../../lib/casting/models/cast_session.dart';
import '../../lib/casting/models/cast_states.dart';
import '../../lib/casting/transports/cast_transport.dart';
import '../../lib/casting/transports/dlna_transport.dart';
import '../../lib/player/models/media_item.dart';
import 'fake_dlna_renderer.dart';

MediaItem song(String id, String title,
        {Duration runtime = const Duration(minutes: 2), bool local = false}) =>
    MediaItem(
      id: id,
      title: title,
      subtitle: '',
      streamUrl: '',
      audioOnly: true,
      runtime: runtime,
      raw: local ? {'IsLocal': true} : null,
    );

Future<void> waitFor(bool Function() ok,
    {Duration timeout = const Duration(seconds: 15), String? what}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) {
      fail('timed out waiting for ${what ?? 'condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  late FakeDlnaRenderer fake;
  late DlnaTransport transport;
  late CastSession session;
  var disconnected = false;

  Future<void> connect() async {
    transport = DlnaTransport()..debugStreamUrlOverride = fake.mediaUrl;
    final device = await transport.debugAddRenderer(fake.descriptionUri);
    session = await transport.connect(device);
    disconnected = false;
  }

  Future<void> startPlaying(MediaItem item) async {
    await transport.load(session, item);
    await waitFor(() => session.playbackState.value == CastPlaybackState.playing,
        what: 'PLAYING');
  }

  setUp(() async {
    fake = FakeDlnaRenderer();
    await fake.start();
  });

  tearDown(() async {
    if (!disconnected) {
      try {
        await transport.disconnect(session);
      } catch (_) {}
    }
    await fake.close();
  });

  const slow = Timeout(Duration(seconds: 90));

  test('Pause confirmed 3.5 s late: the button never flips back', () async {
    fake.confirmDelay = const Duration(milliseconds: 3500);
    await connect();
    await startPlaying(song('a', 'Song A'));

    // What CastManager.pause() does before calling the transport.
    session.reportOptimisticPlaybackState(CastPlaybackState.paused);
    await transport.pause(session);

    final seen = <CastPlaybackState>[];
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(end)) {
      seen.add(session.playbackState.value);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(seen.contains(CastPlaybackState.playing), isFalse,
        reason: 'the tapped state must stay until the TV confirms');
    expect(fake.state, 'PAUSED_PLAYBACK');
    expect(session.playbackState.value, CastPlaybackState.paused);
  }, timeout: slow);

  test('A TV that never pauses: asked once more, then shown as playing',
      () async {
    fake.obeyPause = false;
    await connect();
    await startPlaying(song('a', 'Song A'));

    session.reportOptimisticPlaybackState(CastPlaybackState.paused);
    await transport.pause(session);
    await waitFor(
        () => session.playbackState.value == CastPlaybackState.playing,
        timeout: const Duration(seconds: 10),
        what: 'the button to show the real state');
    expect(fake.pauseCalls, 2, reason: 'one command and one retry');
  }, timeout: slow);

  test('Seek: REL_TIME refused -> ABS_TIME used, and remembered', () async {
    fake.refuseSeekUnits = {'REL_TIME'};
    await connect();
    await startPlaying(song('a', 'Song A'));

    session.reportOptimisticSeek(const Duration(seconds: 60));
    await transport.seek(session, const Duration(seconds: 60));
    expect(fake.seekUnits, ['REL_TIME', 'ABS_TIME']);
    expect(fake.position.inSeconds, inInclusiveRange(60, 63));

    fake.seekUnits.clear();
    await transport.seek(session, const Duration(seconds: 30));
    expect(fake.seekUnits, ['ABS_TIME'], reason: 'the working unit is first');
  }, timeout: slow);

  test('Seek accepted but ignored, file from the phone: controls switched off',
      () async {
    fake.seekWorks = false;
    await connect();
    await startPlaying(song('a', 'Local A', local: true));

    session.reportOptimisticSeek(const Duration(seconds: 60));
    await transport.seek(session, const Duration(seconds: 60));
    await waitFor(() => !session.capability.seek,
        timeout: const Duration(seconds: 10), what: 'seek to be switched off');
    expect(() => transport.seek(session, const Duration(seconds: 10)),
        throwsA(isA<UnsupportedCastCommand>()));
  }, timeout: slow);

  test('Natural end is reported as finished', () async {
    fake.duration = const Duration(seconds: 12);
    await connect();
    await startPlaying(song('a', 'Short', runtime: const Duration(seconds: 12)));

    await waitFor(() => session.playbackState.value == CastPlaybackState.ended,
        timeout: const Duration(seconds: 25), what: 'ended');
    expect(session.idleReason.value, CastIdleReason.finished);
  }, timeout: slow);

  test('Natural end on a TV that reports no position is still finished',
      () async {
    fake.duration = const Duration(seconds: 14);
    fake.reportPosition = false;
    await connect();
    await startPlaying(song('a', 'Short', runtime: const Duration(seconds: 14)));

    await waitFor(() => session.playbackState.value == CastPlaybackState.ended,
        timeout: const Duration(seconds: 30), what: 'ended');
    expect(session.idleReason.value, CastIdleReason.finished);
  }, timeout: slow);

  test('Stop from the TV remote mid-track is not an end', () async {
    await connect();
    await startPlaying(song('a', 'Long'));
    await Future<void>.delayed(const Duration(seconds: 4));

    fake.remoteStop();
    await waitFor(() => session.playbackState.value == CastPlaybackState.stopped,
        timeout: const Duration(seconds: 8), what: 'stopped');
    expect(session.idleReason.value, CastIdleReason.cancelled);
  }, timeout: slow);

  test('Two quick taps: the TV ends up with the second song', () async {
    await connect();
    final first = transport.load(session, song('a', 'Song A'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final second = transport.load(session, song('b', 'Song B'));
    await Future.wait([first, second]);

    expect(session.currentItem.value?.id, 'b');
    await waitFor(() => fake.state == 'PLAYING', what: 'the TV playing');
    expect(fake.lastMetadata, contains('Song B'));
    await waitFor(() => session.playbackState.value == CastPlaybackState.playing,
        what: 'the phone showing playing');
  }, timeout: slow);

  test('Disconnect during a load: nothing is left playing on the TV',
      () async {
    fake.startDelay = const Duration(seconds: 3);
    await connect();
    unawaited(transport.load(session, song('a', 'Song A')).catchError((_) {}));
    await Future<void>.delayed(const Duration(milliseconds: 600));

    await transport.disconnect(session);
    disconnected = true;
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(fake.state, isNot('PLAYING'));
  }, timeout: slow);
}
