import 'dart:ui';

import 'package:flutter/material.dart';

import '../player_manager.dart';

class PlayerLoadingScreen extends StatelessWidget {
  const PlayerLoadingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: PlayerManager.instance.currentItemNotifier,
      builder: (context, item, _) {
        if (item == null) {
          return const SizedBox();
        }

        return Stack(
          fit: StackFit.expand,
          children: [

            if (item.backdrop != null)
              Image.network(
                item.backdrop!,
                fit: BoxFit.cover,
              ),

            BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: 20,
                sigmaY: 20,
              ),
              child: Container(
                color: Colors.black.withValues(alpha: .65),
              ),
            ),

            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [

                  Image.asset(
                    "assets/images/nemesis_logo.png",
                    width: 110,
                  ),

                  const SizedBox(height: 30),

                  const CircularProgressIndicator(),

                  const SizedBox(height: 24),

                  Text(
                    item.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),

                  const SizedBox(height: 8),

                  const Text(
                    "Loading...",
                    style: TextStyle(
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}