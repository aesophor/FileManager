import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// One "Label   value" row of an Info window. [copyable] rows (Name, Path) copy
/// the value on tap and show a copy icon; otherwise [onTap] (e.g. edit
/// permissions) runs on tap and [trailing] shows in the icon slot.
class InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final bool copyable;
  final Widget? trailing;
  final VoidCallback? onTap;

  const InfoRow({
    super.key,
    required this.label,
    required this.value,
    this.copyable = false,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (value.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);

    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0, horizontal: 8.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              label,
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: theme.colorScheme.primary),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 7,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500), softWrap: true),
                ),
                if (copyable || trailing != null) ...[
                  // Keep long values (paths) off the icon
                  const SizedBox(width: 12),
                  // Centered on the first text line (the row is top-aligned for wrapped paths)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: copyable
                        ? Icon(Icons.content_copy, size: 14, color: theme.colorScheme.onSurface.withValues(alpha: 0.4))
                        : trailing!,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: copyable || onTap != null
          ? InkWell(
              onTap: copyable
                  ? () {
                      Clipboard.setData(ClipboardData(text: value));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Copied $label to clipboard'), duration: const Duration(seconds: 1)),
                      );
                    }
                  : onTap,
              borderRadius: BorderRadius.circular(8),
              child: row,
            )
          : row,
    );
  }
}

/// Pencil for an Info row that edits on tap; same size as the copy icon so the
/// row keeps the height of the others.
class InfoEditIcon extends StatelessWidget {
  const InfoEditIcon({super.key});

  @override
  Widget build(BuildContext context) =>
      Icon(Icons.edit_outlined, size: 14, color: Theme.of(context).colorScheme.primary);
}
