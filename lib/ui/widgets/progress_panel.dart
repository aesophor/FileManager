import 'package:flutter/material.dart';

/// Compact progress card in the spirit of macOS's copy window: a title, the item
/// being worked on, a thin bar with a cancel button beside it, and one line of
/// details (size / speed / time left) under it.
class ProgressPanel extends StatelessWidget {
  final IconData icon;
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
    required this.icon,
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
        padding: const EdgeInsets.fromLTRB(18, 16, 10, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                children: [
                  Icon(icon, size: 22, color: theme.colorScheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        if (subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: muted),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TweenAnimationBuilder<double>(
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
                ),
                // macOS-style stop button next to the bar
                IconButton(
                  onPressed: onCancel,
                  tooltip: 'Cancel',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.cancel, color: muted, size: 22),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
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
            if (actionLabel != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onAction,
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: Text(actionLabel!),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
