import 'package:flutter/material.dart';

import '../../../widgets/common/pressable.dart';

class TopTabs extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;

  const TopTabs({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _tab("Movies", "movies"),
        const SizedBox(width: 12),
        _tab("TV Shows", "tvshows"),
      ],
    );
  }

  Widget _tab(String title, String value) {
    final selectedTab = selected == value;

    return Pressable(
      onTap: () => onChanged(value),
      borderRadius: BorderRadius.circular(100),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeInOut,
        padding: const EdgeInsets.symmetric(
          horizontal: 22,
          vertical: 11,
        ),
        decoration: BoxDecoration(
          color: selectedTab
              ? const Color(0xFFFFC107)
              : const Color(0xFF232323),
          borderRadius: BorderRadius.circular(100),
        ),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: selectedTab
                ? Colors.black
                : Colors.white70,
          ),
        ),
      ),
    );
  }
}