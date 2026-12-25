import 'package:flutter/material.dart';

class CategoryChip extends StatelessWidget {
  final String title;
  final bool selected;
  final VoidCallback onTap;

  const CategoryChip({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
      const EdgeInsets.only(right: 8),
      child: ChoiceChip(
          showCheckmark: false,
        label: Text(title),
        selected: selected,
        onSelected: (_) => onTap(),

        selectedColor: const Color(0xffD4AF37),
        backgroundColor: const Color(0xff2B2B2B),

        labelStyle: TextStyle(
          color: selected
              ? Colors.black
              : Colors.white,
        ),
      ),
    );
  }
}