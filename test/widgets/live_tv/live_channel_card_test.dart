import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/widgets/live_tv/live_channel_card.dart';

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

Future<void> _pumpCard(
  WidgetTester tester,
  Size size, {
  double? width,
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
        // LiveChannelCard uses an internal Expanded, which needs bounded
        // height — matching how LiveSection actually embeds it inside a
        // fixed-height SizedBox, rather than the unbounded height a bare
        // Center would give it.
        body: SizedBox(
          height: 230,
          child: Center(
            child: LiveChannelCard(
              channel: const {'Id': 'chan-1', 'Name': 'A Sample Channel'},
              program: const {
                'Name': 'The Current Show',
                'StartDate': '2024-01-01T00:00:00Z',
                'EndDate': '2024-01-01T01:00:00Z',
              },
              nextProgram: const {'Name': 'The Next Show'},
              onTap: () {},
              width: width ?? 170,
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('LiveChannelCard — renders without overflow at every target size', () {
    for (final entry in _sizes.entries) {
      testWidgets(entry.key, (tester) async {
        await _pumpCard(tester, entry.value);
        expect(find.byType(LiveChannelCard), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('defaults to the existing 170dp width when unset',
      (tester) async {
    await _pumpCard(tester, const Size(412, 915));
    final container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    expect(container.constraints?.maxWidth, 170);
    expect(tester.takeException(), isNull);
  });

  testWidgets('accepts a larger width for TV callers without overflowing',
      (tester) async {
    await _pumpCard(tester, const Size(1920, 1080), width: 230);
    final container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    expect(container.constraints?.maxWidth, 230);
    expect(tester.takeException(), isNull);
  });
}
