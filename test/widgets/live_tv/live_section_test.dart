import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/widgets/live_tv/live_channel_card.dart';
import 'package:nemesis/widgets/live_tv/live_section.dart';
import 'package:nemesis/utils/responsive.dart';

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
  4,
  (i) => {'Id': 'chan-$i', 'Name': 'Channel $i'},
);

Future<void> _pumpSection(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LiveSection(
          title: 'Favorites',
          channels: _channels,
          programs: const {},
          onTap: (_) {},
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    Responsive.debugOverrideIsTV(null);
  });

  group('LiveSection — renders without overflow at every target size', () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        await _pumpSection(tester, entry.value);
        expect(find.byType(LiveSection), findsOneWidget);
        expect(find.text('Favorites'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('LiveSection — TV gets a larger row/card instead of the phone size', () {
    testWidgets('phone/tablet: row is 230dp tall and cards are 170dp wide',
        (tester) async {
      await _pumpSection(tester, const Size(412, 915));

      final sizedBoxes = tester.widgetList<SizedBox>(find.byType(SizedBox));
      expect(sizedBoxes.any((box) => box.height == 230), isTrue);

      final card = tester.widget<LiveChannelCard>(
        find.byType(LiveChannelCard).first,
      );
      expect(card.width, 170);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TV: row is 300dp tall and cards are 230dp wide',
        (tester) async {
      Responsive.debugOverrideIsTV(true);
      await _pumpSection(tester, const Size(1920, 1080));

      final sizedBoxes = tester.widgetList<SizedBox>(find.byType(SizedBox));
      expect(sizedBoxes.any((box) => box.height == 300), isTrue);

      final card = tester.widget<LiveChannelCard>(
        find.byType(LiveChannelCard).first,
      );
      expect(card.width, 230);
      expect(tester.takeException(), isNull);
    });
  });
}
