import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nemesis/screens/live_tv/all_channels_screen.dart';
import 'package:nemesis/utils/responsive.dart';

/// AllChannelsScreen is the one Phase 7 screen that's fully testable
/// end-to-end: unlike LiveTvScreen/TvGuideScreen/LiveTvDetailScreen (all
/// of which fetch their own data from MediaService/StorageService over
/// the network in initState, with no existing mocking pattern for that
/// in this suite), it receives its channel/program data as constructor
/// params. Its only own I/O is FavoriteService's SharedPreferences read,
/// which the shared_preferences package's own `setMockInitialValues`
/// test hook covers — not a new mocking approach.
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

final _channels = List.generate(
  6,
  (i) => {'Id': 'chan-$i', 'Name': 'Channel $i'},
);

Future<void> _pumpScreen(WidgetTester tester, Size size) async {
  SharedPreferences.setMockInitialValues({});

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: AllChannelsScreen(channels: _channels, programs: const {}),
    ),
  );
  // Lets the async favorites load (and any resulting setState) settle
  // before assertions run.
  await tester.pump();
}

int _renderedCrossAxisCount(WidgetTester tester) {
  final grid = tester.widget<GridView>(find.byType(GridView));
  final delegate =
      grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return delegate.crossAxisCount;
}

void main() {
  tearDown(() {
    Responsive.debugOverrideIsTV(null);
  });

  group('AllChannelsScreen — renders without exceptions at every size', () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        await _pumpScreen(tester, entry.value);
        expect(find.byType(GridView), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('AllChannelsScreen — grid column count matches the shared channel '
      'density rule', () {
    // Same 480/700/1000 -> 3/4/5 ladder Responsive.gridColumnsForType's
    // channel type already uses (see responsive_test.dart) — this just
    // confirms the screen's grid actually reads it instead of a
    // reintroduced local calculation.
    testWidgets('portrait phone width uses the base column count',
        (tester) async {
      await _pumpScreen(tester, const Size(360, 640));
      expect(_renderedCrossAxisCount(tester), 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('large tablet portrait width uses a denser column count',
        (tester) async {
      await _pumpScreen(tester, const Size(800, 1280));
      expect(_renderedCrossAxisCount(tester), 4);
      expect(tester.takeException(), isNull);
    });
  });

  group('AllChannelsScreen — TV device class (not size alone) drives '
      'overscan-safe edge padding', () {
    testWidgets('non-TV 1920x1080 keeps the existing 20dp grid padding',
        (tester) async {
      await _pumpScreen(tester, const Size(1920, 1080));
      final grid = tester.widget<GridView>(find.byType(GridView));
      expect((grid.padding as EdgeInsets).left, 20);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TV-flagged 1920x1080 gets the larger overscan-safe padding',
        (tester) async {
      Responsive.debugOverrideIsTV(true);
      await _pumpScreen(tester, const Size(1920, 1080));
      final grid = tester.widget<GridView>(find.byType(GridView));
      expect((grid.padding as EdgeInsets).left, 44); // 20 base + 24 overscan
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('an empty channel list shows the empty state, not a crash',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        home: AllChannelsScreen(channels: [], programs: {}),
      ),
    );
    await tester.pump();
    expect(find.text('No channels found'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
