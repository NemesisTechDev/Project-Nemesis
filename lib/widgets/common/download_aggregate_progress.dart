import 'package:flutter/material.dart';

import '../../services/download_manager.dart';

const _gold = Color(0xffD4AF37);

/// "6 / 10 episodes downloaded" / "7 / 12 tracks downloaded" header —
/// the aggregate view for a season or an album. Individual rows keep
/// showing their own DownloadButton state exactly as before; this only
/// summarizes the group. Renders nothing at all when none of [ids] has
/// ever been downloaded or queued, so a season/album nobody's touched
/// looks exactly like it did before this existed.
class DownloadAggregateProgress extends StatelessWidget {
  final Iterable<String> ids;
  final String noun; // "episode" / "track"

  const DownloadAggregateProgress({
    super.key,
    required this.ids,
    required this.noun,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: DownloadManager.instance,
      builder: (context, _) {
        final aggregate = DownloadManager.instance.aggregateFor(ids);
        if (aggregate.completed == 0 && aggregate.activeOrQueued == 0) {
          return const SizedBox.shrink();
        }

        final pluralNoun = aggregate.total == 1 ? noun : '${noun}s';
        // While something in the group is actively transferring, blend
        // its own live progress into the aggregate bar so it isn't
        // completely static between whole-number completions.
        final liveFraction = aggregate.activeProgress != null
            ? (aggregate.completed + aggregate.activeProgress!) /
                aggregate.total
            : aggregate.fraction;

        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${aggregate.completed} / ${aggregate.total} $pluralNoun downloaded',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (aggregate.hasFailed) ...[
                    const SizedBox(width: 6),
                    const Icon(Icons.error_outline_rounded,
                        color: Colors.white38, size: 13),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: SizedBox(
                  height: 3,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: liveFraction.clamp(0, 1)),
                    duration: const Duration(milliseconds: 300),
                    builder: (context, value, _) => LinearProgressIndicator(
                      value: value,
                      backgroundColor: Colors.white.withValues(alpha: 0.10),
                      valueColor: const AlwaysStoppedAnimation(_gold),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
