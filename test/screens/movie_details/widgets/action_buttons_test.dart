import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/movie_details/widgets/action_buttons.dart';

/// Every device size named in the migration prompt's size-matrix
/// testing requirement.
const _sizes = <String, Size>{
  'small_phone_360x640': Size(360, 640),
  'standard_phone_393x852': Size(393, 852),
  'pixel6_412x915': Size(412, 915),
  'large_phone_430x932': Size(430, 932),
  'phone_landscape_915x411': Size(915, 411),
  'small_tablet_800x1280': Size(800, 1280),
  'large_tablet_1280x800': Size(1280, 800),
  'tv_1080p_1920x1080': Size(1920, 1080),
  'tv_4k_3840x2160': Size(3840, 2160),
};

Future<void> _pumpAt(
  WidgetTester tester,
  Size size, {
  bool centered = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ActionButtons(
          favorite: false,
          resume: false,
          centered: centered,
          onFavorite: () {},
          onPlay: () {},
        ),
      ),
    ),
  );
}

void main() {
  group('ActionButtons — no overflow at any target size', () {
    // The regression this migration phase targeted: Play + Favorite
    // sat in a plain, unconstrained Row. On the narrowest phone in the
    // size matrix (360dp) that combination — plus this Padding's own
    // 40dp of horizontal inset — is tight enough to throw a RenderFlex
    // overflow. It should now fall back to horizontal scrolling
    // instead of throwing, and never change appearance once there's
    // room (every other size here).
    for (final entry in _sizes.entries) {
      for (final centered in [false, true]) {
        testWidgets(
            '${entry.key} renders without exception (centered: $centered)',
            (tester) async {
          await _pumpAt(tester, entry.value, centered: centered);

          expect(tester.takeException(), isNull);
          expect(find.text('Play'), findsOneWidget);
          expect(find.text('Favorite'), findsOneWidget);
        });
      }
    }
  });

  group('ActionButtons — resume label swap still works post-fix', () {
    testWidgets('shows Resume instead of Play when resume is true',
        (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActionButtons(
              favorite: true,
              resume: true,
              onFavorite: () {},
              onPlay: () {},
            ),
          ),
        ),
      );

      expect(find.text('Resume'), findsOneWidget);
      expect(find.text('Play'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
