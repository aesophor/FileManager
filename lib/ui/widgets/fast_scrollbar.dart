import 'package:flutter/material.dart';

/// Material [Scrollbar] that can be dragged to jump through long folders. It is
/// thin while scrolling and gets thicker only while the thumb is held down.
class FastScrollbar extends StatelessWidget {
  final ScrollController controller;
  final Widget child;
  /// Off (Settings > File Explorer Options > Scrollbar): no scrollbar at all.
  final bool enabled;

  const FastScrollbar({super.key, required this.controller, required this.child, this.enabled = true});

  // The look, shared with the PDF viewer's own scrollbar (it can't use this
  // widget: the viewer isn't a Scrollable)
  static const thin = 4.0; // thickness
  static const thick = 12.0; // while dragged
  static const alpha = 0.5; // accent colour opacity
  static const dragAlpha = 0.9; // while dragged
  static const radius = 8.0;
  static const minThumbLength = 48.0;
  static const crossAxisMargin = 2.0;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final theme = Theme.of(context);
    bool held(Set<WidgetState> states) => states.contains(WidgetState.dragged);
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith((states) => held(states) ? thick : thin),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => theme.colorScheme.primary.withValues(alpha: held(states) ? dragAlpha : alpha),
        ),
        radius: const Radius.circular(radius),
        minThumbLength: minThumbLength,
        crossAxisMargin: crossAxisMargin,
      ),
      child: Scrollbar(
        controller: controller,
        interactive: true,
        child: child,
      ),
    );
  }
}
