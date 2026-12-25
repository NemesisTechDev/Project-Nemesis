import 'package:flutter/material.dart';

class SeasonSelector extends StatelessWidget {
  final String seriesId;
  final List<dynamic> seasons;
  final String? selectedSeasonId;
  final ValueChanged<String> onSeasonSelected;

  const SeasonSelector({
    super.key,
    required this.seriesId,
    required this.seasons,
    required this.selectedSeasonId,
    required this.onSeasonSelected,
  });

  @override
  Widget build(BuildContext context) {
    if (seasons.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 42,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: seasons.length,
            itemBuilder: (context, index) {
              final season = seasons[index];

              final selected =
                  season["Id"] == selectedSeasonId;

              return Padding(
                padding: const EdgeInsets.only(right: 10),
                child: ChoiceChip(
                  label: Text(
                    season["Name"] ?? "",
                  ),
                  selected: selected,
                  onSelected: (_) {
                    onSeasonSelected(
                      season["Id"],
                    );
                  },
                  // Chip's default Material tap-target padding adds
                  // invisible slack around the shape to hit the 48dp
                  // minimum touch size — that pushed the first chip's
                  // visible pill in from the left edge, off from the
                  // rest of the page's content. Shrink-wrapping removes
                  // that invisible margin so the chip row sits flush
                  // with the left edge.
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}