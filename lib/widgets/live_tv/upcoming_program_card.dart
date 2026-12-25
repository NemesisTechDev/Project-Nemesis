import 'package:flutter/material.dart';
import '../../utils/epg_utils.dart';

class UpcomingProgramCard extends StatelessWidget {
  final Map program;

  const UpcomingProgramCard({
    super.key,
    required this.program,
  });

  @override
  Widget build(BuildContext context) {
    final start =
    EpgUtils.formatTime(program["StartDate"]);

    final end =
    EpgUtils.formatTime(program["EndDate"]);

    final day =
    EpgUtils.formatDay(program["StartDate"]);

    final date =
    EpgUtils.formatDate(program["StartDate"]);

    final duration =
    EpgUtils.formatDuration(program["StartDate"], program["EndDate"]);

    return Container(
      width: 260,
      height: 260,
      margin: const EdgeInsets.only(right: 16),

      decoration: BoxDecoration(
        color: const Color(0xff242424),
        borderRadius: BorderRadius.circular(20),
      ),

      padding: const EdgeInsets.all(18),

      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [

          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: const Color(0xffD4AF37),
              borderRadius: BorderRadius.circular(30),
            ),
            child: Text(
              "$day • $start",
              style: const TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(height: 14),

          Text(
            program["Name"] ?? "",
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 18,
            ),
          ),

          if (duration.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              duration,
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 12,
              ),
            ),
          ],

          const SizedBox(height: 8),

          // Fills the space between the title and the time row, so the
          // description sits vertically centered like the Now Playing
          // card, instead of a Spacer + fixed maxLines pushing it (and
          // sometimes overflowing) toward the bottom.
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                (program["Overview"] ?? "").toString().isEmpty
                    ? "No description available."
                    : program["Overview"],
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white54,
                  height: 1.5,
                ),
              ),
            ),
          ),

          const SizedBox(height: 12),

          Text(
            "$date • $start - $end",
            style: const TextStyle(
              color: Colors.white38,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}