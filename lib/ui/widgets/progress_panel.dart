import 'package:flutter/material.dart';

import 'dialog_header.dart';

/// Progress card: title and the item being worked on, a thin bar, one line of
/// details (size / speed / time left), then Cancel (and an optional action).
class ProgressPanel extends StatelessWidget {
  final String title;
  final String subtitle;
  final double percent;
  final String detail;
  final VoidCallback onCancel;
  /// Optional text action under the bar (e.g. "Run in background").
  final String? actionLabel;
  final VoidCallback? onAction;

  const ProgressPanel({
    super.key,
    required this.title,
    required this.subtitle,
    required this.percent,
    required this.detail,
    required this.onCancel,
    this.actionLabel,
    this.onAction,
  });

  /// "About 5 seconds remaining" / "About 3 minutes remaining"; empty when unknown.
  static String eta(Duration d) {
    final s = d.inSeconds;
    if (s <= 0) return '';
    if (s < 60) return 'About $s second${s == 1 ? '' : 's'} remaining';
    final m = (s / 60).round();
    if (m < 60) return 'About $m minute${m == 1 ? '' : 's'} remaining';
    final h = s ~/ 3600;
    final rm = (s % 3600) ~/ 60;
    return 'About ${h}h ${rm}m remaining';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    final p = percent.clamp(0.0, 1.0);

    return Card(
      elevation: 12,
      margin: const EdgeInsets.symmetric(horizontal: 20),
      color: theme.colorScheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Same header as the other dialogs
            DialogHeader(title: title, subtitle: subtitle.isEmpty ? null : subtitle),
            const SizedBox(height: 16),
            TweenAnimationBuilder<double>(
              tween: Tween(end: p),
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              builder: (context, v, _) => LinearProgressIndicator(
                value: v,
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
                backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.12),
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: EdgeInsets.zero, // details line
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${(p * 100).toStringAsFixed(0)}%',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            // Cancel as a button, like the other dialogs (was an ✕ beside the bar)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onCancel, child: const Text('Cancel')),
                if (actionLabel != null) TextButton(onPressed: onAction, child: Text(actionLabel!)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
