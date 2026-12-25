import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Adjust this import path to match your project name if it isn't
// "nemesis" in pubspec.yaml.
import 'package:nemesis/utils/responsive.dart';

/// Every device size named in the migration prompt's size-matrix
/// testing requirement, so a single loop below exercises Responsive
/// against all of them.
const _sizes = <String, Size>{
  'small_phone_360x640': Size(360, 640),
  'standard_phone_393x852': Size(393, 852),
  'pixel6_412x915': Size(412, 915), // Pixel 6 reference (dp)
  'large_phone_430x932': Size(430, 932),
  'phone_landscape_915x411': Size(915, 411),
  'small_tablet_800x1280': Size(800, 1280),
  'large_tablet_1280x800': Size(1280, 800),
  'tv_1080p_1920x1080': Size(1920, 1080),
  'tv_4k_3840x2160': Size(3840, 2160),
};

/// Pumps a bare BuildContext at [size] and hands it to [body], the way
/// every test below needs to call static Responsive.* methods that
/// require a BuildContext but don't need a full screen mounted.
Future<void> _pumpContext(
  WidgetTester tester,
  Size size,
  void Function(BuildContext context) body,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          body(context);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
}

void main() {
  tearDown(() {
    Responsive.debugOverrideIsTV(null);
  });

  group('Responsive.isLandscape / sizeOf — unchanged behavior', () {
    for (final entry in _sizes.entries) {
      testWidgets('reports correct orientation and size for ${entry.key}',
          (tester) async {
        await _pumpContext(tester, entry.value, (context) {
          final expectedLandscape = entry.value.width > entry.value.height;
          expect(Responsive.isLandscape(context), expectedLandscape);
          expect(Responsive.sizeOf(context), entry.value);
        });
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Responsive.gridColumns — preserves existing breakpoints', () {
    // These numbers must exactly match the pre-Phase-1 implementation
    // (560/700/900/1100/1400 -> 4/5/6/7/8, else portraitBase) since
    // DownloadsScreen already depends on this exact behavior.
    final cases = <double, int>{
      320: 3, // below every breakpoint -> portraitBase
      560: 4,
      700: 5,
      900: 6,
      1100: 7,
      1400: 8,
      3840: 8, // 4K TV width still resolves to the top bucket
    };

    for (final entry in cases.entries) {
      testWidgets('width ${entry.key} -> ${entry.value} columns',
          (tester) async {
        // Portrait size with the target width and an arbitrarily tall
        // height so orientation never flips the calculation.
        await _pumpContext(tester, Size(entry.key, entry.key + 200), (context) {
          expect(Responsive.gridColumns(context), entry.value);
        });
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('custom portraitBase is respected below every breakpoint',
        (tester) async {
      await _pumpContext(tester, const Size(320, 640), (context) {
        expect(Responsive.gridColumns(context, portraitBase: 2), 2);
      });
      expect(tester.takeException(), isNull);
    });
  });

  group('Responsive.gridColumnsForType — per-content-type density', () {
    testWidgets('poster and generic match Responsive.gridColumns',
        (tester) async {
      await _pumpContext(tester, const Size(900, 1200), (context) {
        final poster =
            Responsive.gridColumnsForType(context, GridContentType.poster);
        final generic =
            Responsive.gridColumnsForType(context, GridContentType.generic);
        expect(poster, Responsive.gridColumns(context));
        expect(generic, Responsive.gridColumns(context));
      });
      expect(tester.takeException(), isNull);
    });

    // Matches the pre-existing, independently-hand-rolled breakpoints
    // in album_grid.dart / music_screen.dart / all_channels_screen.dart
    // (480/700/1000 -> +1/+1/+1 from a base of 2).
    final denseCases = <double, int>{
      320: 2,
      480: 3,
      700: 4,
      1000: 5,
      3840: 5,
    };

    for (final entry in denseCases.entries) {
      testWidgets(
          'album/channel density at width ${entry.key} -> ${entry.value} columns',
          (tester) async {
        await _pumpContext(tester, Size(entry.key, entry.key + 200),
            (context) {
          final album = Responsive.gridColumnsForType(
              context, GridContentType.album);
          final channel = Responsive.gridColumnsForType(
              context, GridContentType.channel);
          expect(album, entry.value);
          expect(channel, entry.value);
        });
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Responsive.widthClassOf', () {
    final cases = <double, WidthClass>{
      360: WidthClass.compact,
      599: WidthClass.compact,
      600: WidthClass.medium,
      899: WidthClass.medium,
      900: WidthClass.expanded,
      3840: WidthClass.expanded,
    };

    for (final entry in cases.entries) {
      testWidgets('width ${entry.key} -> ${entry.value}', (tester) async {
        await _pumpContext(tester, Size(entry.key, entry.key + 200),
            (context) {
          expect(Responsive.widthClassOf(context), entry.value);
        });
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Responsive.isTV — device class, not a size guess', () {
    testWidgets('defaults to false without a debug override',
        (tester) async {
      await _pumpContext(tester, const Size(1920, 1080), (context) {
        // Even at exact TV pixel dimensions, isTV must NOT flip true
        // from size alone — that's the whole point of Phase 1.
        expect(Responsive.isTV, isFalse);
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('debugOverrideIsTV forces isTV true regardless of size',
        (tester) async {
      Responsive.debugOverrideIsTV(true);
      await _pumpContext(tester, const Size(393, 852), (context) {
        // A phone-sized screen with the TV flag forced true still
        // reports isTV true — proves the flag, not the size, drives it.
        expect(Responsive.isTV, isTrue);
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('contentPadding adds an overscan margin only when isTV',
        (tester) async {
      await _pumpContext(tester, const Size(1920, 1080), (context) {
        expect(Responsive.contentPadding(context), 20);
      });

      Responsive.debugOverrideIsTV(true);
      await _pumpContext(tester, const Size(1920, 1080), (context) {
        expect(Responsive.contentPadding(context), 44);
      });
      expect(tester.takeException(), isNull);
    });
  });

  group('Responsive.contentAreaWidth', () {
    testWidgets('LandscapeContentWidth takes precedence over MediaQuery',
        (tester) async {
      tester.view.physicalSize = const Size(915, 411);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: LandscapeContentWidth(
            width: 831, // 915 - Responsive.railWidth
            child: Builder(
              builder: (context) {
                expect(Responsive.contentAreaWidth(context), 831);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('falls back to a MediaQuery estimate when unpublished',
        (tester) async {
      await _pumpContext(tester, const Size(800, 1280), (context) {
        // No LandscapeContentWidth ancestor -> falls back to
        // size.width - viewPadding (0 in this harness).
        expect(Responsive.contentAreaWidth(context), 800);
      });
      expect(tester.takeException(), isNull);
    });
  });

  group('Responsive.availableContentWidth — rail correctly subtracted', () {
    // Regression coverage for a bug in the first cut of this file:
    // gridColumns/_denseGridColumns/gridContentWidth switched to reading
    // contentAreaWidth directly, which silently dropped the railWidth
    // subtraction contentAreaWidth was never meant to include on its
    // own (it publishes rail+content combined, by design, for
    // HomeScreen's rail-bleed rows). availableContentWidth is the
    // "actually left over for content" number everything else should
    // use instead.
    testWidgets('subtracts railWidth in landscape when a Stack width is published',
        (tester) async {
      tester.view.physicalSize = const Size(915, 411);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: LandscapeContentWidth(
            width: 915, // full Stack width MainNavScreen would publish
            child: Builder(
              builder: (context) {
                expect(Responsive.contentAreaWidth(context), 915);
                expect(
                  Responsive.availableContentWidth(context),
                  915 - Responsive.railWidth,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not subtract railWidth in portrait', (tester) async {
      await _pumpContext(tester, const Size(393, 852), (context) {
        expect(
          Responsive.availableContentWidth(context),
          Responsive.contentAreaWidth(context),
        );
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('never goes negative on an implausibly narrow landscape width',
        (tester) async {
      tester.view.physicalSize = const Size(60, 40);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: LandscapeContentWidth(
            width: 60,
            child: Builder(
              builder: (context) {
                expect(Responsive.availableContentWidth(context), 0);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Responsive.gridContentWidth / constrainedContentWidth', () {
    testWidgets('gridContentWidth subtracts horizontal padding and never goes negative',
        (tester) async {
      await _pumpContext(tester, const Size(360, 640), (context) {
        expect(Responsive.gridContentWidth(context), 320); // 360 - 40
        expect(Responsive.gridContentWidth(context, horizontalPadding: 1000), 0);
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('constrainedContentWidth clamps 4K width to the ceiling',
        (tester) async {
      await _pumpContext(tester, const Size(3840, 2160), (context) {
        expect(Responsive.constrainedContentWidth(context), 1600);
        expect(
          Responsive.constrainedContentWidth(context, maxWidth: 2400),
          2400,
        );
      });
      expect(tester.takeException(), isNull);
    });
  });

  group('Responsive.emptyStateHeight — clamped fraction, not raw percentage',
      () {
    // Phase 8 regression coverage: Favorites'/Search's empty/error/
    // no-results placeholders used to hand-roll
    // `MediaQuery...height * .55/.6/.65` directly, which could overflow
    // the placeholder's own icon+title+subtitle content on a short
    // landscape phone, or leave an absurd amount of empty space on a
    // tablet/TV. This locks in the clamp behavior those call sites now
    // rely on.
    testWidgets('a short landscape phone is clamped up to the minimum',
        (tester) async {
      await _pumpContext(tester, const Size(915, 411), (context) {
        // .55 * 411 = 226, below the 240 floor.
        expect(Responsive.emptyStateHeight(context), 240);
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('a 4K TV is clamped down to the ceiling', (tester) async {
      await _pumpContext(tester, const Size(3840, 2160), (context) {
        // .55 * 2160 = 1188, far above the 480 ceiling.
        expect(Responsive.emptyStateHeight(context), 480);
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('a mid-sized phone falls inside the band unclamped',
        (tester) async {
      await _pumpContext(tester, const Size(412, 915), (context) {
        // .55 * 915 = 503.25 -> clamped down to 480 here too; use a
        // fraction/size combination that actually lands inside the
        // band to prove the raw (unclamped) value is what's returned
        // in the middle of the range.
        expect(
          Responsive.emptyStateHeight(context, fraction: 0.4),
          closeTo(366, 0.01), // 915 * 0.4, inside [240, 480]
        );
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('fraction is applied before the clamp (Favorites .6/.65)',
        (tester) async {
      await _pumpContext(tester, const Size(412, 915), (context) {
        // Both of Favorites' fractions land above the 480 ceiling at
        // this height, so both clamp to the same value — this confirms
        // that's a clamp, not a coincidence of the fraction itself.
        expect(Responsive.emptyStateHeight(context, fraction: 0.6), 480);
        expect(Responsive.emptyStateHeight(context, fraction: 0.65), 480);
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('custom min/max are honored', (tester) async {
      await _pumpContext(tester, const Size(412, 915), (context) {
        expect(
          Responsive.emptyStateHeight(
            context,
            fraction: 0.6,
            max: 600,
          ),
          closeTo(549, 0.01),
        );
      });
      expect(tester.takeException(), isNull);
    });
  });

  group('Responsive.rowItemWidth — portrait unchanged, landscape widened', () {    // music_detail_screen.dart's "More Like This"/"Other Albums by
    // Artist"/"Recommended Playlists" rows (Phase 5) call this with a
    // base width of 150 instead of hardcoding the number directly, the
    // same helper HomeScreen's ContentRow already used — this locks in
    // that portrait stays pixel-identical to the old hardcoded 150.
    testWidgets('portrait returns the exact base width unchanged',
        (tester) async {
      for (final size in [
        const Size(360, 640),
        const Size(412, 915), // Pixel 6
        const Size(800, 1280),
      ]) {
        await _pumpContext(tester, size, (context) {
          expect(Responsive.rowItemWidth(context, 150), 150);
        });
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('landscape widens by the same 1.08 factor at every size',
        (tester) async {
      for (final size in [
        const Size(915, 411),
        const Size(1280, 800),
        const Size(1920, 1080),
        const Size(3840, 2160),
      ]) {
        await _pumpContext(tester, size, (context) {
          expect(Responsive.rowItemWidth(context, 150), closeTo(162, 0.01));
        });
      }
      expect(tester.takeException(), isNull);
    });
  });
}
