import 'package:flutter/material.dart';

/// Dialog title with a muted subtitle (Batch Rename, Create Archive).
class DialogHeader extends StatelessWidget {
  final String title;
  final String? subtitle;

  /// Lines the subtitle may take (null: wrap freely, for sentences)
  final int? subtitleMaxLines;

  const DialogHeader({super.key, required this.title, this.subtitle, this.subtitleMaxLines = 1});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                // Same as a plain dialog title (Rename, Info)
                style: theme.dialogTheme.titleTextStyle ?? theme.textTheme.headlineSmall,
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  maxLines: subtitleMaxLines,
                  overflow: subtitleMaxLines == null ? null : TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withOpacity(0.55),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
