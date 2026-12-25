import 'package:flutter/material.dart';

class TvSearchBar extends StatelessWidget {
  final ValueChanged<String> onChanged;

  const TvSearchBar({
    super.key,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
      const EdgeInsets.symmetric(horizontal: 20),
      child: TextField(
        onChanged: onChanged,
        decoration: InputDecoration(
          hintText: "Search channels...",
          prefixIcon: const Icon(Icons.search),
          filled: true,
          fillColor: const Color(0xff252525),
          border: OutlineInputBorder(
            borderRadius:
            BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}