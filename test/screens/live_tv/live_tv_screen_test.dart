import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/live_tv/live_tv_screen.dart';
import 'package:nemesis/utils/responsive.dart';

/// LiveTvScreen itself fetches channels/guide data over the network in
/// initState (MediaService/StorageService), and there's no mocking
/// pattern for that in this test suite yet — so rather than mounting
/// the whole screen, this exercises the extracted, pure
/// `LiveTvScreen.heroHeightFor` static method directly against a bare
/// BuildContext, the same technique test/utils/responsive_test.dart
/// uses for Responsive's own static methods.
Future<void> _pumpContext(
  WidgetTester tester,
  Size size,
  void Function(BuildContext context) body,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          body(context);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
}

void main() {
  tearDown(() {
    Responsive.debugOverrideIsTV(null);
  });

  group('LiveTvScreen.heroHeightFor — portrait unchanged', () {
    for (final size in [
      const Size(360, 640),
      const Size(412, 915), // Pixel 6
      const Size(800, 1280),
    ]) {
      testWidgets('portrait $size scales off screen height, clamped 360-460',
          (tester) async {
        await _pumpContext(tester, size, (context) {
          final height = LiveTvScreen.heroHeightFor(context);
          final expected = (size.height * 0.5).clamp(360.0, 460.0);
          expect(height, expected);
        });
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('LiveTvScreen.heroHeightFor — phone/tablet landscape unchanged', () {
    testWidgets(
        'phone landscape 915x411 uses the existing 292-396 tuned range',
        (tester) async {
      await _pumpContext(tester, const Size(915, 411), (context) {
        final height = LiveTvScreen.heroHeightFor(context);
        expect(height, greaterThanOrEqualTo(292));
        expect(height, lessThanOrEqualTo(396));
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('large tablet landscape 1280x800 also stays in that range',
        (tester) async {
      await _pumpContext(tester, const Size(1280, 800), (context) {
        final height = LiveTvScreen.heroHeightFor(context);
        expect(height, greaterThanOrEqualTo(292));
        expect(height, lessThanOrEqualTo(396));
      });
      expect(tester.takeException(), isNull);
    });
  });

  group(
      'LiveTvScreen.heroHeightFor — TV gets its own taller range instead of '
      'inheriting phone-landscape numbers', () {
    // Regression coverage for the exact bug this migration phase found:
    // a 1920x1080/3840x2160 TV is landscape too, so before this fix it
    // fell through to the phone-tuned 292-396 clamp and left a huge,
    // unused gap below the hero instead of using the space a TV
    // actually has. Mirrors home_screen.dart's already-established
    // isTV branch for the exact same reason.
    setUp(() => Responsive.debugOverrideIsTV(true));

    testWidgets('1920x1080 TV uses the taller 450-900 range, not 292-396',
        (tester) async {
      await _pumpContext(tester, const Size(1920, 1080), (context) {
        final height = LiveTvScreen.heroHeightFor(context);
        expect(height, greaterThanOrEqualTo(450));
        expect(height, lessThanOrEqualTo(900));
        expect(height, greaterThan(396)); // would fail before the fix
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('3840x2160 4K TV also uses the taller range',
        (tester) async {
      await _pumpContext(tester, const Size(3840, 2160), (context) {
        final height = LiveTvScreen.heroHeightFor(context);
        expect(height, greaterThanOrEqualTo(450));
        expect(height, lessThanOrEqualTo(900));
        expect(height, greaterThan(396));
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'a phone-sized landscape screen with the TV flag forced true still '
        'gets the TV range, proving the flag (not raw size) drives it',
        (tester) async {
      await _pumpContext(tester, const Size(915, 411), (context) {
        final height = LiveTvScreen.heroHeightFor(context);
        expect(height, greaterThanOrEqualTo(450));
      });
      expect(tester.takeException(), isNull);
    });
  });
}
