import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nemesis/screens/profile/profile_settings_screen.dart';

/// ProfileSettingsScreen's only I/O in initState is StorageService's
/// SharedPreferences-backed getUsername()/getServerUrl() reads — no
/// real network call — so, like AllChannelsScreen in Phase 7, the
/// shared_preferences package's own `setMockInitialValues` hook is
/// enough to make this fully testable, without inventing a new mocking
/// approach. JellyfinClient.userId defaults to "" pre-login, which the
/// screen already guards (only builds an avatar URL when non-empty),
/// so no MediaService network call happens here either.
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
  SharedPreferences.setMockInitialValues({});

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    const MaterialApp(home: ProfileSettingsScreen()),
  );
  // Lets the async username/server-url load (and its setState) settle.
  await tester.pump();
}

void main() {
  group('ProfileSettingsScreen — renders without exceptions at every size',
      () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        await _pumpScreen(tester, entry.value);
        expect(find.byType(ListView), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ProfileSettingsScreen — settings form is capped on wide viewports',
      () {
    testWidgets('a phone keeps its previous full-bleed width',
        (tester) async {
      await _pumpScreen(tester, const Size(412, 915));
      expect(tester.getSize(find.byType(ListView)).width, 412);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a large tablet landscape is capped to 700',
        (tester) async {
      await _pumpScreen(tester, const Size(1280, 800));
      expect(tester.getSize(find.byType(ListView)).width, 700);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a 4K TV is capped to 700, not stretched full-bleed',
        (tester) async {
      await _pumpScreen(tester, const Size(3840, 2160));
      expect(tester.getSize(find.byType(ListView)).width, 700);
      expect(tester.takeException(), isNull);
    });
  });
}
