import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/jellyfin_services/media_service.dart';
import '../../screens/live_tv/live_tv_detail_screen.dart';
import '../../utils/epg_utils.dart';
import '../common/pressable.dart';
import '../../services/cache/nemesis_image_cache.dart';

class ChannelCard extends StatelessWidget {
  final Map channel;
  final Map<String, dynamic>? program;

  final bool showProgress;
  final bool showFavorite;

  const ChannelCard({
    super.key,
    required this.channel,
    this.program,
    this.showProgress = true,
    this.showFavorite = false,
  });

  bool get _isLive {
    if (program == null) return false;

    final now = DateTime.now();
    final start = EpgUtils.parseProgramTime(program!["StartDate"]);
    final end = EpgUtils.parseProgramTime(program!["EndDate"]);
    if (start == null || end == null) return false;

    return now.isAfter(start) &&
        now.isBefore(end);
  }

  double get _progress {
    if (!_isLive) return 0;

    final now = DateTime.now();
    final start = EpgUtils.parseProgramTime(program!["StartDate"])!;
    final end = EpgUtils.parseProgramTime(program!["EndDate"])!;

    return now
        .difference(start)
        .inSeconds /
        end.difference(start).inSeconds;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 185,
      child: Pressable(
        borderRadius: BorderRadius.circular(18),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => LiveTvDetailScreen(
                channelId: channel["Id"],
                initialItem: Map<String, dynamic>.from(channel),
              ),
            ),
          );
        },
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xff232323),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [

                Expanded(
                  child: CachedNetworkImage(
                    cacheManager: NemesisImageCache.instance,
                    imageUrl: MediaService.getPrimaryImage(
                      channel["Id"],
                    ),
                    fit: BoxFit.contain,
                    memCacheWidth: 300,
                    fadeInDuration: const Duration(milliseconds: 250),
                    placeholder: (_, __) => Container(
                      decoration: BoxDecoration(
                        color: const Color(0xff2a2a2a),
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    errorWidget: (_, __, ___) => const Icon(
                      Icons.live_tv,
                      color: Colors.white30,
                      size: 60,
                    ),
                  ),
                ),

                const SizedBox(height: 10),

                Text(
                  channel["Name"] ?? "",
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),

                const SizedBox(height: 8),

                if (_isLive)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.red,
                      borderRadius:
                      BorderRadius.circular(30),
                    ),
                    child: const Text(
                      "LIVE",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),

                if (program != null) ...[
                  const SizedBox(height: 8),

                  Text(
                    program!["Name"] ?? "",
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                    ),
                  ),
                ],

                if (showProgress && _isLive) ...[
                  const SizedBox(height: 10),

                  LinearProgressIndicator(
                    value: _progress,
                    backgroundColor: Colors.white12,
                    valueColor:
                    const AlwaysStoppedAnimation(
                      Color(0xffD4AF37),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}