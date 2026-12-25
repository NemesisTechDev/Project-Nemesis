import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/screens/movies/widgets/movie_grid.dart';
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
      MovieGrid(loading: true, items: []),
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

void main() {
  group('MovieGrid — uses Responsive.gridColumns, not its own breakpoints', () {
    // This is the exact regression this migration targeted: MovieGrid
    // used to hand-roll 700/900/1100/1400 -> 4/5/6/7 locally. It should
    // now agree with Responsive.gridColumns' own 560/700/900/1100/1400
    // -> 4/5/6/7/8 everywhere, since that's the rule the project
    // standardized on.
    final widths = <double>[320, 560, 700, 900, 1100, 1400, 3840];

    for (final width in widths) {
      testWidgets('portrait width $width matches Responsive.gridColumns',
          (tester) async {
        await _pumpAt(tester, Size(width, width + 400));
        final actual = _renderedCrossAxisCount(tester);

        // Recompute the expected value the same way Responsive does,
        // independent of MovieGrid, so this test would fail if either
        // side drifted.
        final expected = width >= 1400
            ? 8
            : width >= 1100
                ? 7
                : width >= 900
                    ? 6
                    : width >= 700
                        ? 5
                        : width >= 560
                            ? 4
                            : 3;
        expect(actual, expected);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('MovieGrid — landscape column count accounts for the rail', () {
    testWidgets(
        'a landscape width just above a breakpoint, once the rail is '
        'subtracted, falls back to the lower column count',
        (tester) async {
      // 924 total Stack width - 84 railWidth = 840 available content
      // width, which is still >= 700 (so 5 cols) but below 900 (so NOT
      // 6 cols). Before this migration, MovieGrid read raw MediaQuery
      // width (924) directly and would have picked 6 columns here —
      // one too many for the space actually available beside the rail.
      await _pumpAt(
        tester,
        const Size(924, 500),
        wrap: (child) => LandscapeContentWidth(width: 924, child: child),
      );
      expect(_renderedCrossAxisCount(tester), 5);
      expect(tester.takeException(), isNull);
    });
  });
}
