import 'package:flutter/material.dart';

/// Material [Scrollbar] that can be dragged to jump through long folders. It is
/// thin while scrolling and gets thicker only while the thumb is held down.
class FastScrollbar extends StatelessWidget {
  final ScrollController controller;
  final Widget child;
  /// Off (Settings > File Explorer Options > Scrollbar): no scrollbar at all.
  final bool enabled;

  const FastScrollbar({super.key, required this.controller, required this.child, this.enabled = true});

  static const _thin = 4.0;
  static const _thick = 12.0;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final theme = Theme.of(context);
    bool held(Set<WidgetState> states) => states.contains(WidgetState.dragged);
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith((states) => held(states) ? _thick : _thin),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => theme.colorScheme.primary.withValues(alpha: held(states) ? 0.9 : 0.5),
        ),
        radius: const Radius.circular(8),
        minThumbLength: 48,
        crossAxisMargin: 2,
      ),
      child: Scrollbar(
        controller: controller,
        interactive: true,
        child: child,
      ),
    );
  }
}
