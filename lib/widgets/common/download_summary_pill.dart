import 'dart:ui';

import 'package:flutter/material.dart';

import '../../screens/main_nav/navigation_controller.dart';
import '../../services/download_manager.dart';

const _gold = Color(0xffD4AF37);

/// Compact floating "N items downloading" pill — Liquid Glass surface,
/// matching Nemesis's existing blur/border/rounding language. Hidden
/// entirely (via a size+fade animation, not a hard swap) whenever
/// there's nothing active or queued, and never intercepts touches while
/// hidden. Sits above the bottom nav/mini player wherever it's placed
/// by the caller — it doesn't position itself on screen at all, so it
/// can be dropped directly into the existing bottom-bar Column in
/// MainNavScreen and simply take up (or give back) its own height.
class DownloadSummaryPill extends StatelessWidget {
  const DownloadSummaryPill({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: DownloadManager.instance,
      builder: (context, _) {
        final manager = DownloadManager.instance;
        final count = manager.activeOrQueuedCount;
        final visible = count > 0;

        final downloaded = manager.activeDownloadedBytes;
        final total = manager.activeTotalBytes;

        return AnimatedSize(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.3),
                  end: Offset.zero,
                ).animate(anim),
                child: child,
              ),
            ),
            child: !visible
                ? const SizedBox(width: double.infinity, key: ValueKey('hidden'))
                : Padding(
                    key: const ValueKey('pill'),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: _PillSurface(
                      count: count,
                      downloadedBytes: downloaded,
                      totalBytes: total,
                      onTap: () =>
                          NavigationController.instance.goToTab(NavTabs.downloads),
                    ),
                  ),
          ),
        );
      },
    );
  }
}

class _PillSurface extends StatelessWidget {
  final int count;
  final int downloadedBytes;
  final int totalBytes;
  final VoidCallback onTap;

  const _PillSurface({
    required this.count,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.onTap,
  });

  String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
    return '${(bytes / mb).toStringAsFixed(0)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final fraction = totalBytes > 0 ? downloadedBytes / totalBytes : null;

    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Colors.white.withValues(alpha: 0.10),
                    Colors.black.withValues(alpha: 0.35),
                  ],
                ),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                children: [
                  const Icon(Icons.download_rounded, color: _gold, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          count == 1
                              ? 'Downloading 1 item'
                              : 'Downloading $count items',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (totalBytes > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            '${_fmtBytes(downloadedBytes)} / ${_fmtBytes(totalBytes)}',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: SizedBox(
                              height: 3,
                              child: LinearProgressIndicator(
                                value: fraction,
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.12),
                                valueColor: const AlwaysStoppedAnimation(_gold),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: Colors.white.withValues(alpha: 0.5),
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
