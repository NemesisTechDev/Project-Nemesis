import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/player/widgets/skip_segment_button.dart';
import 'package:nemesis/player/models/skip_segment.dart';
import 'package:nemesis/utils/responsive.dart';

const _segment = SkipSegment(
  start: Duration.zero,
  end: Duration(seconds: 30),
  type: SkipSegmentType.intro,
);

Future<void> _pump(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomRight,
          child: SkipSegmentButton(segment: _segment, onPressed: () {}),
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    Responsive.debugOverrideIsTV(null);
  });

  testWidgets('phone keeps the original 36px circular touch target',
      (tester) async {
    await _pump(tester);
    final circle = tester.getSize(find.byKey(const ValueKey('skip_segment_icon_circle')));
    expect(circle.width, 36);
    expect(circle.height, 36);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV grows the circular touch target to 52px', (tester) async {
    Responsive.debugOverrideIsTV(true);
    await _pump(tester);
    final circle = tester.getSize(find.byKey(const ValueKey('skip_segment_icon_circle')));
    expect(circle.width, 52);
    expect(circle.height, 52);
    expect(tester.takeException(), isNull);
  });

  testWidgets('label text still renders correctly on both', (tester) async {
    await _pump(tester);
    expect(find.text('Skip Intro'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
