import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/widgets/music/music_landscape_header.dart';

/// Every device size named in the migration prompt's size-matrix
/// testing requirement. MusicLandscapeHeader is only ever mounted in
/// landscape by its caller, but it doesn't assume that itself (it's a
/// plain centered column), so it's worth confirming it survives the
/// full matrix rather than just the landscape-shaped entries.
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

Future<void> _pumpAt(WidgetTester tester, Size size, {int genreCount = 3}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MusicLandscapeHeader(
          icon: Container(width: 120, height: 120, color: Colors.grey),
          title: 'A Reasonably Long Album Title That Could Wrap',
          metadataLine: '2024 • 12 Songs • 45 min',
          genres: List.generate(genreCount, (i) => 'Genre $i'),
          actions: ElevatedButton(onPressed: () {}, child: const Text('Play')),
        ),
      ),
    ),
  );
}

void main() {
  group('MusicLandscapeHeader — renders without overflow at every size', () {
    for (final entry in _sizes.entries) {
      testWidgets('size ${entry.key}', (tester) async {
        await _pumpAt(tester, entry.value);
        expect(find.byType(MusicLandscapeHeader), findsOneWidget);
        expect(find.text('Play'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets(
    'stays capped to its 460 maxWidth on a TV-wide screen instead of '
    'stretching edge to edge',
    (tester) async {
      await _pumpAt(tester, const Size(3840, 2160));

      final constrainedBox = tester.widget<ConstrainedBox>(
        find.byType(ConstrainedBox).first,
      );
      expect(constrainedBox.constraints.maxWidth, 460);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a long genre list does not overflow on the narrowest target width',
    (tester) async {
      await _pumpAt(tester, const Size(360, 640), genreCount: 30);
      expect(tester.takeException(), isNull);
    },
  );
}
