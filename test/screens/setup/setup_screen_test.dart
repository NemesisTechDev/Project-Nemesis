import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/setup/setup_screen.dart';
import 'package:nemesis/utils/responsive.dart';

/// SetupScreen does no I/O until the Continue button is actually
/// tapped (AuthService.checkServer / StorageService.saveServerUrl are
/// only reached from `save()`), so — unlike screens that fetch on
/// init — pumping it for a plain render check needs no mocking.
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
    const MaterialApp(home: SetupScreen()),
  );
  await tester.pump();
}

void main() {
  tearDown(() {
    Responsive.debugOverrideIsTV(null);
  });

  group('SetupScreen — renders without exceptions at every size', () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        await _pumpScreen(tester, entry.value);
        expect(find.byType(SetupScreen), findsOneWidget);
        expect(find.text('Connect to Server'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SetupScreen — form is constrained on large screens/TV', () {
    testWidgets('a phone keeps its previous full-bleed-minus-padding width',
        (tester) async {
      await _pumpScreen(tester, const Size(412, 915));
      // 412 - the SingleChildScrollView's own 24+24 horizontal padding.
      expect(tester.getSize(find.byKey(const ValueKey('setup_form_constraint'))).width, 364);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a large tablet landscape is capped to 440, not stretched',
        (tester) async {
      await _pumpScreen(tester, const Size(1280, 800));
      expect(tester.getSize(find.byKey(const ValueKey('setup_form_constraint'))).width, 440);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a 4K TV is capped to 440, not stretched edge-to-edge',
        (tester) async {
      await _pumpScreen(tester, const Size(3840, 2160));
      expect(tester.getSize(find.byKey(const ValueKey('setup_form_constraint'))).width, 440);
      expect(tester.takeException(), isNull);
    });
  });
}
