import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/profile/parental_controls_screen.dart';

/// Unlike ProfileSettingsScreen/AppSettingsScreen, ParentalControlsScreen
/// calls MediaService.getCurrentUserPolicy()/getParentalRatings() — real
/// Jellyfin server requests — directly from initState, with no existing
/// mocking pattern in this suite for MediaService (see the same caveat
/// Phase 7 noted for LiveTvScreen/TvGuideScreen/LiveTvDetailScreen). So
/// this only exercises the screen's loading state (a single
/// CircularProgressIndicator, size-independent) rather than the
/// Phase-8 max-width fix applied to _content() — that fix is covered by
/// Responsive.constrainedContentWidth's own unit tests plus the
/// equivalent full-render assertions on AppSettingsScreen/
/// ProfileSettingsScreen, which don't have this network dependency.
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

void main() {
  group('ParentalControlsScreen — loading state renders without exceptions '
      'at every size', () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        tester.view.physicalSize = entry.value;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          const MaterialApp(home: ParentalControlsScreen()),
        );
        // Deliberately not settled — _load()'s network call has no
        // mock seam here, so this only pumps the first (loading) frame,
        // which is exactly what a real cold-open of this screen shows
        // for at least one frame regardless of network speed.
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
