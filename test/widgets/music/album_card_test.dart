import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nemesis/widgets/music/album_card.dart';

CachedNetworkImage _pumpedImage(WidgetTester tester) {
  return tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
}

int? _maxWidthFromUrl(String url) {
  final match = RegExp(r'maxWidth=(\d+)').firstMatch(url);
  return match == null ? null : int.parse(match.group(1)!);
}

void main() {
  const album = {
    'Id': 'album-1',
    'Name': 'A Very Long Album Title That Should Ellipsize Instead Of Wrapping',
    'AlbumArtist': 'An Artist With An Equally Long Name',
  };

  Future<void> pumpAlbumCard(
    WidgetTester tester, {
    double? decodeWidth,
    double devicePixelRatio = 1.0,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(devicePixelRatio: devicePixelRatio),
          child: Material(
            child: SizedBox(
              width: 400,
              child: AlbumCard(album: album, decodeWidth: decodeWidth),
            ),
          ),
        ),
      ),
    );
  }

  group('AlbumCard — network fetch and decode size follow decodeWidth', () {
    testWidgets('without decodeWidth, keeps the original flat 300px fetch',
        (tester) async {
      await pumpAlbumCard(tester);
      final image = _pumpedImage(tester);

      expect(_maxWidthFromUrl(image.imageUrl), 300);
      expect(image.memCacheWidth, 300);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'with decodeWidth, scales the network request by devicePixelRatio '
        '(not just the client-side decode cache)', (tester) async {
      // This is the actual bug fixed here: MediaService.getMusicImage's
      // size param becomes the server's maxWidth, so only touching
      // memCacheWidth would have kept fetching a 300px source image no
      // matter how large the card renders.
      await pumpAlbumCard(tester, decodeWidth: 400, devicePixelRatio: 2.0);
      final image = _pumpedImage(tester);

      expect(_maxWidthFromUrl(image.imageUrl), 800);
      expect(image.memCacheWidth, 800);
      expect(tester.takeException(), isNull);
    });

    testWidgets('clamps an implausibly large decodeWidth to 800',
        (tester) async {
      await pumpAlbumCard(tester, decodeWidth: 3000, devicePixelRatio: 2.0);
      final image = _pumpedImage(tester);

      expect(_maxWidthFromUrl(image.imageUrl), 800);
      expect(image.memCacheWidth, 800);
      expect(tester.takeException(), isNull);
    });

    testWidgets('clamps an implausibly small decodeWidth to 150',
        (tester) async {
      await pumpAlbumCard(tester, decodeWidth: 10, devicePixelRatio: 1.0);
      final image = _pumpedImage(tester);

      expect(_maxWidthFromUrl(image.imageUrl), 150);
      expect(image.memCacheWidth, 150);
      expect(tester.takeException(), isNull);
    });
  });

  group('AlbumCard — long title/artist text stays ellipsized, not wrapped',
      () {
    testWidgets('title and artist Text widgets are single-line with ellipsis',
        (tester) async {
      await pumpAlbumCard(tester, decodeWidth: 150);

      final texts = tester.widgetList<Text>(find.byType(Text));
      expect(texts.length, 2);
      for (final text in texts) {
        expect(text.maxLines, 1);
        expect(text.overflow, TextOverflow.ellipsis);
      }
      expect(tester.takeException(), isNull);
    });
  });
}
