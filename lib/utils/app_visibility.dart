import 'dart:async';

import 'package:flutter/widgets.dart';

/// Helpers for the "the OS just brought the app back to the screen" moments
/// (notification / lock-screen media widget tap, Open With / Play With).
///
/// BLACK SCREEN ROOT CAUSE these exist for: Android hands the app its intent
/// (and audio_service reports `notificationClicked`) BEFORE the Activity has
/// resumed - Flutter's lifecycle is still paused/inactive/detached and the
/// FlutterView's surface is not attached to a visible window. Pushing a
/// route in that window (and running its transition) leaves the screen
/// black even though playback itself is fine. Two defences:
///
///  1. [whenVisible] - wait until the app is genuinely resumed (plus one
///     rendered frame and a short beat) before touching the navigator.
///  2. [install] - every time the app returns to `resumed`, force the engine
///     to produce a few frames. A re-created Activity attaches a brand-new
///     surface to the already-running engine; if nothing in the widget tree
///     happens to be dirty, no frame is ever produced for that surface and
///     it stays black (and MainActivity's native splash hand-off, which
///     waits for Flutter's first frame, is left waiting too).
class AppVisibility with WidgetsBindingObserver {
  AppVisibility._();
  static final AppVisibility instance = AppVisibility._();

  bool _installed = false;
  AppLifecycleState? _last;

  /// Call once at startup (after the binding exists).
  void install() {
    if (_installed) return;
    _installed = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final previous = _last;
    _last = state;
    if (state != AppLifecycleState.resumed ||
        previous == AppLifecycleState.resumed) {
      return;
    }
    _nudgeFrames();
  }

  void _nudgeFrames() {
    final binding = WidgetsBinding.instance;
    binding.scheduleForcedFrame();
    // A few follow-ups: the new surface is not always ready on the very
    // first one. Cheap - each is a single re-composite of the same tree.
    for (final ms in const [80, 300, 900]) {
      Timer(Duration(milliseconds: ms), () {
        if (binding.lifecycleState == AppLifecycleState.resumed) {
          binding.scheduleForcedFrame();
        }
      });
    }
  }

  /// Completes once it is safe to push routes / start visible work: the app
  /// is resumed, a frame has been drawn, and a short beat has passed.
  /// Never waits more than [timeout] for the resume.
  static Future<void> whenVisible({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) {
      final completer = Completer<void>();
      final waiter = _ResumeWaiter(completer);
      try {
        await completer.future.timeout(timeout);
      } on TimeoutException {
        // Proceed anyway rather than swallowing the request.
      } finally {
        waiter.dispose();
      }
    }
    await binding.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
}

class _ResumeWaiter with WidgetsBindingObserver {
  _ResumeWaiter(this._completer) {
    WidgetsBinding.instance.addObserver(this);
  }
  final Completer<void> _completer;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_completer.isCompleted) {
      _completer.complete();
    }
  }

  void dispose() => WidgetsBinding.instance.removeObserver(this);
}
