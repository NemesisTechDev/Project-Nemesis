import 'package:dio/dio.dart';

import 'parental_controls.dart';

/// Applies the parental content rules to every list the Jellyfin server sends
/// back, so no screen needs a check of its own: home rows, libraries, search,
/// favorites, continue watching, next up, similar titles...
///
/// While the rules are not enforcing anything ([ParentalControls
/// .contentFilterActive] is false) this does nothing at all - no extra query
/// fields, no copying.
///
/// Two steps:
///  * on the way out, makes sure the item lists ask the server for the fields
///    the rules read (`OfficialRating`, `Genres`, `Tags`, `Overview`);
///  * on the way in, drops the items the rules block and corrects
///    `TotalRecordCount`.
///
/// Single-item requests (a details page) are not touched here: those screens
/// and the player ask [ParentalControls.checkItemJson] themselves, which also
/// lets a parent unlock the title with the PIN.
class ParentalResponseFilter extends Interceptor {
  static const List<String> _needed = [
    'OfficialRating',
    'Genres',
    'Tags',
    'Overview',
  ];

  static const List<String> _skip = [
    '/Images',
    '/PlaybackInfo',
    '/Download',
    '/Subtitles',
    '/Stream',
    '/Sessions',
    '/Playing',
    '/PlayedItems',
    '/FavoriteItems',
    '/Trickplay',
  ];

  static bool _isItemList(String path) {
    for (final s in _skip) {
      if (path.contains(s)) return false;
    }
    return path.contains('/Items') ||
        path.contains('/Shows/') ||
        path.contains('/Movies/') ||
        path.contains('/Trailers');
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    try {
      if (options.method.toUpperCase() == 'GET' &&
          ParentalControls.instance.contentFilterActive &&
          _isItemList(options.path)) {
        final raw = options.queryParameters['Fields'];
        final have = <String>{
          if (raw is String)
            for (final f in raw.split(','))
              if (f.trim().isNotEmpty) f.trim(),
        };
        final before = have.length;
        have.addAll(_needed);
        if (raw == null || have.length != before) {
          options.queryParameters = {
            ...options.queryParameters,
            'Fields': have.join(','),
          };
        }
      }
    } catch (_) {}
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    try {
      final pc = ParentalControls.instance;
      if (pc.contentFilterActive &&
          response.requestOptions.method.toUpperCase() == 'GET' &&
          _isItemList(response.requestOptions.path)) {
        final data = response.data;
        if (data is Map && data['Items'] is List) {
          final items = data['Items'] as List;
          final kept = pc.filterItems(items);
          if (kept.length != items.length) {
            final removed = items.length - kept.length;
            data['Items'] = kept;
            final total = data['TotalRecordCount'];
            if (total is num) {
              data['TotalRecordCount'] = (total - removed).clamp(0, 1 << 30);
            }
          }
        } else if (data is List && data.isNotEmpty && data.first is Map) {
          response.data = pc.filterItems(data);
        }
      }
    } catch (_) {
      // Never let the filter break a request.
    }
    handler.next(response);
  }
}
