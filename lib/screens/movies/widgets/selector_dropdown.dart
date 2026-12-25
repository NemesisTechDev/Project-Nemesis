import 'package:flutter/material.dart';

const _gold = Color(0xFFFFC107);
const _pillBg = Color(0xff2A2A2A);
const _menuBg = Color(0xff232323);

class DropdownOption<T> {
  final T value;
  final String label;
  final IconData? icon;

  const DropdownOption({
    required this.value,
    required this.label,
    this.icon,
  });
}

/// Landscape-only replacement for the horizontal chip rows (TopTabs,
/// LibraryChips, SortChips): a single compact pill that opens a
/// dropdown menu, so mode/library/sort selection can all live on one
/// row alongside the search field instead of stacking multiple
/// scrollable chip rows. Selection behavior mirrors the chips exactly
/// — same values, same callbacks — this only changes how the option
/// is presented.
class SelectorDropdown<T> extends StatelessWidget {
  final String label;
  final IconData? leadingIcon;
  final List<DropdownOption<T>> options;
  final T? selectedValue;
  final ValueChanged<T> onSelected;

  /// Caps how wide the pill (and its text) is allowed to grow — set by
  /// callers that sit inside a Flexible so long library names ellipsize
  /// instead of pushing the search field off screen.
  final double? maxWidth;

  const SelectorDropdown({
    super.key,
    required this.label,
    required this.options,
    required this.selectedValue,
    required this.onSelected,
    this.leadingIcon,
    this.maxWidth,
  });

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      height: 36,
      constraints: maxWidth != null
          ? BoxConstraints(maxWidth: maxWidth!)
          : null,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _pillBg,
        borderRadius: BorderRadius.circular(30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leadingIcon != null) ...[
            Icon(leadingIcon, size: 15, color: Colors.white70),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(width: 4),
          const Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: Colors.white70,
          ),
        ],
      ),
    );

    return PopupMenuButton<T>(
      color: _menuBg,
      elevation: 8,
      padding: EdgeInsets.zero,
      offset: const Offset(0, 42),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Colors.white12),
      ),
      constraints: const BoxConstraints(minWidth: 160, maxWidth: 260),
      onSelected: onSelected,
      itemBuilder: (context) => options.map((opt) {
        final active = opt.value == selectedValue;

        return PopupMenuItem<T>(
          value: opt.value,
          height: 40,
          child: Row(
            children: [
              if (opt.icon != null) ...[
                Icon(
                  opt.icon,
                  size: 16,
                  color: active ? _gold : Colors.white70,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  opt.label,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: TextStyle(
                    color: active ? _gold : Colors.white,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
              ),
              if (active)
                const Icon(Icons.check_rounded, size: 16, color: _gold),
            ],
          ),
        );
      }).toList(),
      child: pill,
    );
  }
}
