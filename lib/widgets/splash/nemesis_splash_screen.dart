import 'package:flutter/material.dart';

import 'splash_mark.dart';

/// Custom animated splash screen shown at app launch, while
/// [StartupScreen.getStartScreen] resolves which real screen to show
/// (Setup / Login / Home) in the background.
///
/// This is the second half of ONE continuous splash. The first half is the
/// native one (Android 12+ system splash / Android <= 11 launch window): pure
/// black with the Nemesis mark at the exact centre of the screen, drawn at
/// the very same size ([SplashMark.logicalWidth] x [SplashMark.logicalHeight]
/// dp) and from the very same artwork as this widget draws. This widget's
/// background is the same pure black, so when the native splash is removed
/// (MainActivity keeps it on screen until this widget's first frame has been
/// drawn, then removes it with no animation) nothing changes on screen: same
/// background, same logo, same size, same position. The user never sees two
/// splash screens.
///
/// Sequence: the mark is on screen from the very first frame, fully visible
/// and exactly where the native splash drew it - no fade, no scale, no
/// movement. After a short beat a soft VERTICAL shimmer band glides slowly
/// from left to right across the gold strokes only.
///
/// The shimmer ALWAYS FINISHES before the splash exits: the hand-off to the
/// real screen happens only when (a) the next screen is ready AND (b) a full
/// sweep has completed and none is in progress. If the next screen is slower
/// than one sweep, further sweeps play, and the splash exits at the end of
/// whichever sweep is running when the screen becomes ready - never in the
/// middle of one. When the hand-off happens the band is parked off the mark,
/// so the logo is plain gold at that moment.
///
/// Deliberately pure black (`Colors.black`, not a dark grey) to match the
/// native splash and the rest of the app's auth-flow screens (see
/// login_screen.dart / setup_screen.dart, which already use `Colors.black`
/// directly).
///
/// [future] is whatever async work decides the next screen - passed in
/// rather than started here, so this widget owns only the animation and
/// timing, not app-startup logic.
class NemesisSplashScreen extends StatefulWidget {
  const NemesisSplashScreen({
    super.key,
    required this.future,
    this.skipIntro = false,
  });

  final Future<Widget> Function() future;

  /// Open With / Play With launch: no logo, no shimmer, no minimum wait and
  /// no crossfade - just plain black until the next screen is ready, so the
  /// player screen the file opens into is the first thing the person sees.
  final bool skipIntro;

  @override
  State<NemesisSplashScreen> createState() => _NemesisSplashScreenState();
}

class _NemesisSplashScreenState extends State<NemesisSplashScreen>
    with SingleTickerProviderStateMixin {
  /// Beat between the splash appearing and the first sweep starting.
  static const Duration _startDelay = Duration(milliseconds: 500);

  /// One sweep: the band travels from fully off the left edge of the mark to
  /// fully off the right edge. SLOW on purpose (same speed as before: it used
  /// to be the first 72 % of a 6 s cycle).
  static const Duration _sweepDuration = Duration(milliseconds: 4320);

  /// Rest beat (band parked off the mark) between two sweeps, only used when
  /// the next screen is still not ready after a sweep has finished.
  static const Duration _restBeat = Duration(milliseconds: 600);

  // 0 -> 1 over exactly one sweep. At value 0 the band is fully off the left
  // of the mark and at value 1 fully off the right, so both the resting state
  // and the restart of a further sweep are invisible (no jump).
  late final AnimationController _shimmerController;
  late final Animation<double> _sweep;

  Widget? _resolvedScreen;
  bool _handoff = false;
  bool _sweepRunning = false;
  bool _firstSweepDone = false;

  @override
  void initState() {
    super.initState();

    _shimmerController = AnimationController(
      vsync: this,
      duration: _sweepDuration,
    );
    _sweep = Tween<double>(begin: -1.15, end: 1.15).animate(
      CurvedAnimation(
        parent: _shimmerController,
        curve: Curves.easeInOutSine,
      ),
    );

    _resolveNextScreen();
    if (widget.skipIntro) {
      _firstSweepDone = true;
    } else {
      _runShimmer();
    }
  }

  Future<void> _resolveNextScreen() async {
    final screen = await widget.future();
    if (!mounted) return;
    _resolvedScreen = screen;
    _tryHandoff();
  }

  Future<void> _runShimmer() async {
    await Future<void>.delayed(_startDelay);
    while (mounted && !_handoff) {
      _sweepRunning = true;
      await _shimmerController.forward(from: 0.0);
      // (If the widget was disposed mid-sweep the future above never
      // completes, so nothing below runs for a disposed state.)
      if (!mounted) return;
      _sweepRunning = false;
      _firstSweepDone = true;
      _tryHandoff();
      if (_handoff) return;
      await Future<void>.delayed(_restBeat);
    }
  }

  /// Exits the splash only when the next screen is ready AND the shimmer is
  /// not mid-sweep AND at least one full sweep has been seen.
  void _tryHandoff() {
    if (!mounted || _handoff) return;
    if (_resolvedScreen == null) return;
    if (!_firstSweepDone || _sweepRunning) return;
    setState(() => _handoff = true);
  }

  @override
  void dispose() {
    _shimmerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.skipIntro) {
      return _handoff && _resolvedScreen != null
          ? _resolvedScreen!
          : const ColoredBox(color: Colors.black, child: SizedBox.expand());
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 450),
      switchInCurve: Curves.easeIn,
      switchOutCurve: Curves.easeOut,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [...previousChildren, if (currentChild != null) currentChild],
      ),
      child: _handoff && _resolvedScreen != null
          ? KeyedSubtree(
              key: const ValueKey('resolved'),
              child: _resolvedScreen!,
            )
          : ColoredBox(
              key: const ValueKey('splash'),
              color: Colors.black,
              child: _SplashArt(sweep: _sweep),
            ),
    );
  }
}

class _SplashArt extends StatelessWidget {
  const _SplashArt({required this.sweep});

  final Animation<double> sweep;

  // Warm, pale gold highlight (same RGB at 0% / ~85% alpha) - reads as
  // light catching polished gold rather than a white flash.
  static const _highlightClear = Color(0x00FFF1B8);
  static const _highlightPeak = Color(0xD9FFF1B8);

  Widget _mark() {
    final img = SplashMark.image;
    if (img != null) {
      // Exactly the canvas the native splash draws (106 x 122 dp, visible
      // mark 102 x 118 dp with a transparent margin): same size, same
      // centre, never cropped. BoxFit.fill is safe because the canvas and
      // the image have the same aspect ratio.
      return SizedBox(
        width: SplashMark.logicalWidth,
        height: SplashMark.logicalHeight,
        child: RawImage(
          image: img,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.high,
        ),
      );
    }
    // Fallback only if the embedded mark failed to decode.
    return SizedBox(
      width: 128,
      height: 128,
      child: Image.asset(
        'assets/images/nemesis_logo.png',
        fit: BoxFit.contain,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The mark is centred (Center + fixed logical size, the same canvas the
    // native splash draws); only the shimmer overlay animates.
    return Center(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: sweep,
          child: _mark(),
          builder: (context, child) {
            final slide = sweep.value;
            // srcATop paints the moving highlight band ONLY where the
            // mark has pixels, so the shimmer runs along the gold
            // strokes and never lights up the black around them.
            return ShaderMask(
              blendMode: BlendMode.srcATop,
              shaderCallback: (Rect bounds) {
                return LinearGradient(
                  // Left -> right with NO vertical component: the colour
                  // only changes along x, so the band is perfectly
                  // vertical.
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: const [
                    _highlightClear,
                    _highlightPeak,
                    _highlightClear,
                  ],
                  stops: const [0.36, 0.5, 0.64],
                  transform: _SlideGradientTransform(slide),
                ).createShader(bounds);
              },
              child: child,
            );
          },
        ),
      ),
    );
  }
}

/// Slides a gradient horizontally by [slide] x the painted bounds' width
/// (-1.15 .. 1.15 puts the band fully off the mark on either side).
class _SlideGradientTransform extends GradientTransform {
  const _SlideGradientTransform(this.slide);

  final double slide;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(bounds.width * slide, 0.0, 0.0);
  }
}
