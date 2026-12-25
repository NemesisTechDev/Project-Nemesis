import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/profile/app_settings_screen.dart';
import 'package:nemesis/utils/responsive.dart';

/// AppSettingsScreen has no initState/network I/O — every value it
/// shows comes from AppSettings'/LocalMusicService's statically
/// initialized ValueNotifiers — so unlike most Phase 8 screens
/// (Favorites, Search, Collection Details, Cast & Crew, Parental
/// Controls), it can be pumped end-to-end without any mocking seam.
/// That makes it the right screen to lock in the Phase 8 tablet/TV
/// max-width fix (see the comment in app_settings_screen.dart's
/// build()) with a real rendered-width assertion instead of just unit
/// testing Responsive.constrainedContentWidth in isolation.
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

Future<void> _pumpScreen(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    const MaterialApp(home: AppSettingsScreen()),
  );
  await tester.pump();
}

double _renderedListViewWidth(WidgetTester tester) {
  return tester.getSize(find.byType(ListView)).width;
}

void main() {
  group('AppSettingsScreen — renders without exceptions at every size', () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        await _pumpScreen(tester, entry.value);
        expect(find.byType(ListView), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('AppSettingsScreen — settings form is capped on wide viewports', () {
    testWidgets('phone widths render full-bleed (unchanged from before)',
        (tester) async {
      await _pumpScreen(tester, const Size(412, 915));
      // No LandscapeContentWidth ancestor here, so
      // constrainedContentWidth falls back to the plain MediaQuery
      // width, which is well under the 700 cap — the ListView keeps
      // its exact previous width instead of being artificially capped.
      expect(_renderedListViewWidth(tester), 412);
      expect(tester.takeException(), isNull);
    });

    testWidgets('large tablet landscape is capped to 700, not full-bleed',
        (tester) async {
      await _pumpScreen(tester, const Size(1280, 800));
      expect(_renderedListViewWidth(tester), 700);
      expect(tester.takeException(), isNull);
    });

    testWidgets('4K TV is capped to 700, not stretched across the screen',
        (tester) async {
      await _pumpScreen(tester, const Size(3840, 2160));
      expect(_renderedListViewWidth(tester), 700);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the capped form stays centered, not pinned to one edge',
        (tester) async {
      await _pumpScreen(tester, const Size(1920, 1080));
      final screenCenterX = 1920 / 2;
      final listViewCenterX =
          tester.getCenter(find.byType(ListView)).dx;
      expect(listViewCenterX, closeTo(screenCenterX, 1));
      expect(tester.takeException(), isNull);
    });
  });
}
