import 'package:flutter/material.dart';

import '../models/subtitle_track.dart';
import '../player_manager.dart';

class SubtitleSelector extends StatelessWidget {
  final List<SubtitleTrack> subtitles;

  const SubtitleSelector({
    super.key,
    required this.subtitles,
  });

  @override
  Widget build(BuildContext context) {
    final manager = PlayerManager.instance;

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 20),

          const Text(
            "Subtitles",
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),

          const Divider(),

          ListTile(
            leading: const Icon(Icons.block),
            title: const Text("Off"),
            onTap: () async {
              await manager.selectSubtitleTrack(null);

              if (context.mounted) Navigator.pop(context);
            },
          ),

          ...subtitles.map(
                (track) => ValueListenableBuilder<SubtitleTrack?>(
              valueListenable: manager.selectedSubtitle,
                  builder: (context, current, child) {
                final selected =
                    current?.index == track.index;

                return ListTile(
                  leading: Icon(
                    selected
                        ? Icons.check_circle
                        : Icons.closed_caption,
                  ),
                  title: Text(track.displayTitle),
                  subtitle: Text(track.language),

                  onTap: () async {
                    await manager.selectSubtitleTrack(track);

                    if (context.mounted) Navigator.pop(context);
                  },
                );
              },
            ),
          ),

          const SizedBox(height: 20),
             ],
      ),
    );
  }
}
