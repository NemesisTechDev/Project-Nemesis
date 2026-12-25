import 'dart:async';

import 'package:audio_service/audio_service.dart' as svc;
import 'package:flutter/material.dart';

import '../player/player_manager.dart';
import '../player/screens/audio_player_screen.dart';
import '../player/screens/player_screen_registry.dart';
import '../utils/app_visibility.dart';
import 'external_media_handler.dart';

/// Routes a tap on the OS media notification ("now playing" widget /
/// lock-screen widget — see NemesisAudioHandler's own doc comment) to
/// [AudioPlayerScreen], matching how most music apps (Spotify, YouTube
/// Music, the stock Android Music app, ...) treat their notification:
/// tapping it reopens the full player, rather than just bringing
/// whatever screen was already on top back to the foreground.
///
/// NemesisAudioHandler publishes the same OS notification regardless of
/// what's actually playing — a song, a movie/episode, or a live channel
/// all go through the exact same `_pushMediaItem`/`_pushPlaybackState`
/// path — so this has to gate on content type itself. Movies/episodes
/// and live TV are deliberately left alone here: there's no
/// "VideoPlayerScreen" equivalent expectation for a video notification
/// the way there is for a song one, and forcing that screen open would
/// interrupt someone who's mid-browse elsewhere in the app while a
/// video keeps playing in the background — so a tap on the notification
/// for those just keeps doing what it already did (foreground the app,
/// nothing more).
class NotificationNavigationHandler {
  NotificationNavigationHandler._();
  static final NotificationNavigationHandler instance =
      NotificationNavigationHandler._();

  StreamSubscription<bool>? _subscription;

  // Guards the short wait below so a double-tap (or the stream
  // re-emitting `true`) can't queue two pushes. Stacking itself is
  // prevented by PlayerScreenRegistry.openExclusive.
  bool _pending = false;

  /// Call once, right after `AudioService.init()` resolves — that's what
  /// makes `AudioService.notificationClicked` exist to listen to at all.
  void init() {
    _subscription ??=
        svc.AudioService.notificationClicked.listen(_onNotificationClicked);
  }

  /// Nothing playing, or what's playing is video/live TV: leave the
  /// notification's default behavior (just foreground the app) alone.
  bool _shouldOpenAudioPlayer() {
    final manager = PlayerManager.instance;
    if (manager.currentItemNotifier.value == null) return false;
    if (manager.isVideo.value) return false;
    return true;
  }

  Future<void> _onNotificationClicked(bool clicked) async {
    if (!clicked || _pending) return;
    if (!_shouldOpenAudioPlayer()) return;

    _pending = true;
    try {
      // BLACK SCREEN FIX: audio_service reports the click while the
      // Activity is still being (re)created - Flutter's lifecycle is not
      // resumed yet and the surface is not attached to a visible window.
      // Pushing the player route right then left the screen black (audio
      // kept playing). Wait until the app is really on screen first - the
      // same guard Open With / Play With already uses.
      await AppVisibility.whenVisible();

      // The world may have moved on during the wait.
      if (!_shouldOpenAudioPlayer()) return;

      final navigator =
          ExternalMediaHandler.instance.navigatorKey.currentState;
      if (navigator == null) return;

      // Exclusive: reuses an already-open audio player (popping anything
      // stacked above it) instead of stacking a second copy on top.
      unawaited(PlayerScreenRegistry.openExclusive(
        navigator,
        PlayerScreenKind.audio,
        MaterialPageRoute<void>(builder: (_) => const AudioPlayerScreen()),
      ));
    } finally {
      _pending = false;
    }
  }

  void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }
}
