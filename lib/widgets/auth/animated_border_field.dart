import 'package:flutter/material.dart';

/// A bordered text field whose label lives directly on the border line
/// itself (instead of a caption above the field, or a hint/placeholder
/// inside it) and drifts slowly back and forth along that border as a
/// continuous, ambient animation rather than sitting static.
class AnimatedBorderField extends StatefulWidget {
  const AnimatedBorderField({
    super.key,
    required this.label,
    required this.controller,
    required this.focusNode,
    this.obscureText = false,
    this.keyboardType,
    this.prefixIcon,
    this.suffixIcon,
  });

  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool obscureText;
  final TextInputType? keyboardType;
  final IconData? prefixIcon;
  final Widget? suffixIcon;

  @override
  State<AnimatedBorderField> createState() => _AnimatedBorderFieldState();
}

class _AnimatedBorderFieldState extends State<AnimatedBorderField>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drift;
  bool _focused = false;

  static const Color gold = Color(0xFFD4AF37);

  @override
  void initState() {
    super.initState();
    // Slow, gentle ping-pong drift — deliberately not tied to focus, so
    // the label keeps quietly moving whether or not the field is active.
    _drift = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 7),
    )..repeat(reverse: true);

    widget.focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    setState(() => _focused = widget.focusNode.hasFocus);
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labelStyle = TextStyle(
      color: _focused ? gold : Colors.white60,
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
    );

    final painter = TextPainter(
      text: TextSpan(text: widget.label.toUpperCase(), style: labelStyle),
      textDirection: TextDirection.ltr,
    )..layout();

    return Padding(
      padding: const EdgeInsets.only(top: 9),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const minLeft = 14.0;
          final maxLeft =
              (constraints.maxWidth - painter.width - 26).clamp(minLeft, double.infinity);

          return Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _focused
                        ? gold.withValues(alpha: 0.7)
                        : Colors.white.withValues(alpha: 0.14),
                    width: _focused ? 1.4 : 1,
                  ),
                ),
                child: TextField(
                  controller: widget.controller,
                  focusNode: widget.focusNode,
                  obscureText: widget.obscureText,
                  keyboardType: widget.keyboardType,
                  style: const TextStyle(color: Colors.white),
                  cursorColor: gold,
                  decoration: InputDecoration(
                    prefixIcon: widget.prefixIcon != null
                        ? Icon(
                            widget.prefixIcon,
                            color: _focused ? gold : Colors.white.withValues(alpha: 0.4),
                            size: 20,
                          )
                        : null,
                    suffixIcon: widget.suffixIcon,
                    border: InputBorder.none,
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
                  ),
                ),
              ),

              // The label itself, masking the border line beneath it as
              // it drifts so it reads as cut into the boundary rather
              // than floating on top of it.
              AnimatedBuilder(
                animation: _drift,
                builder: (context, _) {
                  final t = Curves.easeInOut.transform(_drift.value);
                  final left = minLeft + (maxLeft - minLeft) * t;
                  return Positioned(
                    left: left,
                    top: -8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(widget.label.toUpperCase(), style: labelStyle),
                    ),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
