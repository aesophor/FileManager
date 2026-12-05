import 'package:flutter/material.dart';

/// Home section title with a ⌄ / › arrow; tapping it folds the section away.
class CollapsibleSectionTitle extends StatelessWidget {
  final String title;
  final bool collapsed;
  final VoidCallback onTap;

  const CollapsibleSectionTitle({super.key, required this.title, required this.collapsed, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold, fontSize: 18),
          ),
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: collapsed ? -0.25 : 0,
            duration: const Duration(milliseconds: 200),
            child: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 22,
              color: theme.colorScheme.onSurface.withOpacity(0.6),
            ),
          ),
        ],
      ),
    );
  }
}

/// Section content that slides shut when [collapsed].
class CollapsibleSectionBody extends StatelessWidget {
  final bool collapsed;
  final Widget child;

  const CollapsibleSectionBody({super.key, required this.collapsed, required this.child});

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      // A little space stays when folded, so a run of folded titles is spaced
      // like a title below a row of cards
      child: collapsed ? const SizedBox(width: double.infinity, height: 4) : child,
    );
  }
}
