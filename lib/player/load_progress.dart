import 'dart:async';

import 'package:flutter/foundation.dart';

import 'player_manager.dart';

/// How far the loading screen's logo is filled, built only from things the
/// player really reports.
///
/// One "load" runs from the moment Play / Continue Watching is tapped until
/// the first picture is on screen (PlayerManager.loading goes false):
///
///   1. Source not chosen yet (the stream list is open)   -> [linkChosen]
///      is false and the fill stays at 0: the logo is dim and uncoloured.
///   2. Source chosen                                     -> fill starts.
///   3. The player starts opening the stream.
///   4. The player has opened it (the server / engine answered).
///   5. The player knows the video's real length.
///   6. mpv is filling its start-up buffer: its real buffering percentage
///      moves the fill between 55% and 85%.
///   7. The first video frame has been decoded.
///
/// Every step only ever raises [value]; nothing creeps on a timer, so a long
/// wait shows as a fill that waits, while the logo keeps pulsing to show the
/// app is alive.
class PlaybackLoadProgress {
  PlaybackLoadProgress._();
  static final PlaybackLoadProgress instance = PlaybackLoadProgress._();

  // Where each real milestone puts the fill (0..1).
  static const double _kChosen = 0.08; // a source was picked
  static const double _kOpening = 0.30; // player is opening the stream
  static const double _kOpened = 0.45; // stream answered / container opened
  static const double _kDuration = 0.55; // real video length known
  static const double _kBufferingEnd = 0.85; // start-up buffer is full
  static const double _kFrame = 0.92; // first picture decoded
  static const double _kCeiling = 0.97; // never "done" before it really is

  /// False while the person still has to pick a source: the logo is then
  /// shown dim and uncoloured. True from the moment a source is chosen (and
  /// from the start for anything that has no choice to make).
  final ValueNotifier<bool> linkChosen = ValueNotifier<bool>(false);

  /// 0..1 fill of the logo. Only goes up during one load.
  final ValueNotifier<double> value = ValueNotifier<double>(0);

  bool _attached = false;
  bool _active = false;
  bool _opening = false;
  bool _opened = false;
  bool _sawBuffering = false;
  int _gen = 0;
  Timer? _timer;

  /// Starts a new load, resetting the fill to 0.
  void begin({required bool awaitingLink}) {
    _attach();
    _gen++;
    _active = true;
    _opening = false;
    _opened = false;
    _sawBuffering = false;
    value.value = 0;
    linkChosen.value = !awaitingLink;
    if (!awaitingLink) _raise(_kChosen);
    _startTimer();
  }

  /// PlayerManager is about to open the stream. Also starts a load by
  /// itself when nothing announced one first (next episode, quality change).
  void opening() {
    if (!_active) begin(awaitingLink: false);
    _opening = true;
    _opened = false;
    _sawBuffering = false;
    linkChosen.value = true;
    _raise(_kOpening);
  }

  /// `player.open()` returned: the stream answered and was opened.
  void opened() {
    if (!_active) return;
    _opening = true;
    _opened = true;
    _raise(_kOpened);
  }

  /// mpv reported a real, positive duration for the opened stream.
  void durationKnown() {
    if (!_active || !_opening) return;
    _raise(_kDuration);
  }

  /// mpv reported a real video size, i.e. the first picture is decoded.
  void firstFrame() {
    if (!_active || !_opening) return;
    _raise(_kFrame);
  }

  // ---------- internals ----------

  void _attach() {
    if (_attached) return;
    _attached = true;
    PlayerManager.instance.loading.addListener(_onLoadingChanged);
  }

  void _onLoadingChanged() {
    if (!PlayerManager.instance.loading.value) _finish();
  }

  void _finish() {
    _active = false;
    _opening = false;
    _opened = false;
    _gen++;
    _timer?.cancel();
    _timer = null;
  }

  void _raise(double v) {
    final c = v < 0.0 ? 0.0 : (v > _kCeiling ? _kCeiling : v);
    if (c > value.value) value.value = c;
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) => _onTick());
  }

  void _onTick() {
    final manager = PlayerManager.instance;
    if (!_active || !manager.loading.value) {
      _finish();
      return;
    }
    // mpv's own start-up buffering, once the stream is open.
    if (_opened) {
      final s = manager.player.state;
      if (s.buffering) {
        _sawBuffering = true;
        final pct = s.bufferingPercentage.clamp(0.0, 100.0).toDouble();
        _raise(_kDuration + (_kBufferingEnd - _kDuration) * (pct / 100.0));
      } else if (_sawBuffering) {
        _raise(_kBufferingEnd);
      }
    }
  }
}
