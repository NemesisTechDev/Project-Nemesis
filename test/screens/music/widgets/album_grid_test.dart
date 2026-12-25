import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/music/widgets/album_grid.dart';
import 'package:nemesis/utils/responsive.dart';

Future<void> _pumpAt(
  WidgetTester tester,
  Size size, {
  LandscapeContentWidth Function(Widget child)? wrap,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final grid = const CustomScrollView(
    slivers: [
      AlbumGrid(loading: true, items: []),
    ],
  );

  await tester.pumpWidget(
    MaterialApp(
      home: wrap != null ? wrap(grid) : grid,
    ),
  );
}

int _renderedCrossAxisCount(WidgetTester tester) {
  final sliverGrid = tester.widget<SliverGrid>(find.byType(SliverGrid));
  final delegate =
      sliverGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return delegate.crossAxisCount;
}

double _renderedMainAxisExtent(WidgetTester tester) {
  final sliverGrid = tester.widget<SliverGrid>(find.byType(SliverGrid));
  final delegate =
      sliverGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return delegate.mainAxisExtent!;
}

void main() {
  group('AlbumGrid — matches the shared album/channel density rule', () {
    // Same 480/700/1000 -> 2/3/4/5 ladder that used to be hand-rolled
    // separately here, in music_screen.dart, and in
    // all_channels_screen.dart — now all three read the same
    // Responsive.gridColumnsForType(..., GridContentType.album) call.
    final cases = <double, int>{
      320: 2,
      480: 3,
      700: 4,
      1000: 5,
      3840: 5,
    };

    for (final entry in cases.entries) {
      testWidgets('portrait width ${entry.key} -> ${entry.value} columns',
          (tester) async {
        await _pumpAt(tester, Size(entry.key, entry.key + 400));
        expect(_renderedCrossAxisCount(tester), entry.value);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('AlbumGrid — landscape column count accounts for the rail', () {
    testWidgets(
        'a landscape width just above a breakpoint, once the rail is '
        'subtracted, falls back to the lower column count',
        (tester) async {
      // 764 total Stack width - 84 railWidth = 680 available content
      // width: still >= 480 (so 3 cols) but below 700 (so NOT 4 cols).
      // Before this migration, both the column count AND the cell-
      // extent math here read raw MediaQuery width (764) directly.
      await _pumpAt(
        tester,
        const Size(764, 420),
        wrap: (child) => LandscapeContentWidth(width: 764, child: child),
      );
      expect(_renderedCrossAxisCount(tester), 3);
      expect(tester.takeException(), isNull);
    });
  });

  group('AlbumGrid — cell extent is derived from the same rail-aware width '
      'as the column count', () {
    testWidgets('mainAxisExtent stays positive and finite at every size',
        (tester) async {
      for (final size in [
        const Size(320, 640),
        const Size(915, 411),
        const Size(3840, 2160),
      ]) {
        await _pumpAt(tester, size);
        final extent = _renderedMainAxisExtent(tester);
        expect(extent.isFinite, isTrue);
        expect(extent, greaterThan(0));
      }
      expect(tester.takeException(), isNull);
    });
  });
}
