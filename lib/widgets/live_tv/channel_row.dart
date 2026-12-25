import 'package:flutter/material.dart';

import 'channel_card.dart';

class ChannelRow extends StatelessWidget {
  final String title;

  final List channels;

  final Map<String, dynamic> programs;

  final VoidCallback? onSeeAll;

  const ChannelRow({
    super.key,
    required this.title,
    required this.channels,
    required this.programs,
    this.onSeeAll,
  });

  @override
  Widget build(BuildContext context) {
    if (channels.isEmpty) {
      return const SizedBox();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [

        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 20,
          ),
          child: Row(
            children: [

              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const Spacer(),

              if (onSeeAll != null)
                TextButton.icon(
                  onPressed: onSeeAll,
                  icon: const Icon(
                    Icons.arrow_forward_ios,
                    size: 16,
                  ),
                  label: const Text("See All"),
                  style: TextButton.styleFrom(
                    foregroundColor:
                    const Color(0xffD4AF37),
                  ),
                ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        SizedBox(
          height: 270,
          child: ListView.separated(
            padding:
            const EdgeInsets.symmetric(horizontal: 20),
            scrollDirection: Axis.horizontal,

            itemCount: channels.length,

            separatorBuilder: (_, __) =>
            const SizedBox(width: 14),

            itemBuilder: (_, index) {

              final channel = channels[index];

              return ChannelCard(
                channel: channel,
                program:
                programs[channel["Id"]],
              );

            },
          ),
        ),

        const SizedBox(height: 28),
      ],
    );
  }
}