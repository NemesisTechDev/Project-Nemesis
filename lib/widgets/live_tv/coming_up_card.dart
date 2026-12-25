import 'package:flutter/material.dart';
import '../common/pressable.dart';

class ComingUpCard extends StatelessWidget {
  final Map<String, dynamic> program;
  final VoidCallback? onTap;

  const ComingUpCard({
    super.key,
    required this.program,
    this.onTap,
  });

  String _formatTime(String? value) {
    if (value == null || value.isEmpty) return "";

    try {
      final date = DateTime.parse(value).toLocal();

      final hour =
      date.hour.toString().padLeft(2, "0");

      final minute =
      date.minute.toString().padLeft(2, "0");

      return "$hour:$minute";
    } catch (_) {
      return "";
    }
  }

  String _dayLabel(String? value) {
    if (value == null || value.isEmpty) {
      return "";
    }

    try {
      final date =
      DateTime.parse(value).toLocal();

      final today = DateTime.now();

      if (date.day == today.day &&
          date.month == today.month &&
          date.year == today.year) {
        return "TODAY";
      }

      final tomorrow =
      today.add(const Duration(days: 1));

      if (date.day == tomorrow.day &&
          date.month == tomorrow.month &&
          date.year == tomorrow.year) {
        return "TOMORROW";
      }

      const days = [
        "MON",
        "TUE",
        "WED",
        "THU",
        "FRI",
        "SAT",
        "SUN",
      ];

      return days[date.weekday - 1];
    } catch (_) {
      return "";
    }
  }

  String _duration() {
    final ticks = program["RunTimeTicks"];

    if (ticks == null) {
      return "";
    }

    final minutes =
        ((ticks as int) ~/ 10000000) ~/ 60;

    if (minutes >= 60) {
      return "${minutes ~/ 60}h ${minutes % 60}m";
    }

    return "$minutes min";
  }

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,

      borderRadius: BorderRadius.circular(20),

      child: Container(
        width: 210,

        padding: const EdgeInsets.all(18),

        decoration: BoxDecoration(
          color: const Color(0xff222222),
          borderRadius:
          BorderRadius.circular(20),
          border: Border.all(
            color: Colors.white10,
          ),
        ),

        child: Column(
          crossAxisAlignment:
          CrossAxisAlignment.start,

          children: [

            Text(
              _dayLabel(program["StartDate"]),
              style: const TextStyle(
                color: Color(0xffD4AF37),
                fontWeight: FontWeight.bold,
                letterSpacing: 1.1,
              ),
            ),

            const SizedBox(height: 5),

            Text(
              _formatTime(program["StartDate"]),
              style: const TextStyle(
                color: Colors.white70,
              ),
            ),

            const Spacer(),

            Text(
              program["Name"] ?? "",
              maxLines: 2,
              overflow:
              TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight:
                FontWeight.bold,
              ),
            ),

            const SizedBox(height: 10),

            Text(
              program["Genres"] != null &&
                  program["Genres"]
                      .isNotEmpty
                  ? program["Genres"][0]
                  : "",
              style: const TextStyle(
                color: Colors.white54,
              ),
            ),

            const Spacer(),

            Text(
              _duration(),
              style: const TextStyle(
                color: Colors.white38,
              ),
            ),
          ],
        ),
      ),
    );
  }
}