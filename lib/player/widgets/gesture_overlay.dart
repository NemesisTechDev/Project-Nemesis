import 'package:flutter/material.dart';

class GestureOverlay extends StatelessWidget {

  const GestureOverlay({
    super.key,
    required this.visible,
    required this.icon,
    required this.value,
  });

  final bool visible;
  final IconData icon;
  final double value;

  @override
  Widget build(BuildContext context) {

    if (!visible) {
      return const SizedBox.shrink();
    }

    // IgnorePointer: this popup is painted above the player controls
    // (see VideoPlayerScreen), so it must never swallow taps meant for
    // the buttons underneath it while it's fading out.
    return IgnorePointer(
      child: Center(
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: Container(
          width: 140,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [

              Icon(
                icon,
                color: Colors.white,
                size: 40,
              ),

              const SizedBox(height: 16),

              LinearProgressIndicator(
                value: value,
              ),

              const SizedBox(height: 10),

              Text(
                "${(value * 100).round()}%",
                style: const TextStyle(
                  color: Colors.white,
                ),
              ),

            ],
          ),
        ),
      ),
      ),
    );

  }

}