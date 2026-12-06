import 'package:flutter/material.dart';

/// "Working…" dialog: a small spinner beside [message], optionally with
/// [actions] (e.g. Cancel). Padding is even above and below either way.
class ProgressDialog extends StatelessWidget {
  final String message;
  final List<Widget>? actions;

  const ProgressDialog({super.key, required this.message, this.actions});

  @override
  Widget build(BuildContext context) {
    final hasActions = actions != null && actions!.isNotEmpty;
    return AlertDialog(
      // With a button row, its own 40 px height adds the space at the bottom
      contentPadding: EdgeInsets.fromLTRB(24, 24, 24, hasActions ? 4 : 24),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      content: Row(
        children: [
          // Text-sized, not the 36 px default
          const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
          const SizedBox(width: 16),
          Expanded(child: Text(message)),
        ],
      ),
      actions: actions,
    );
  }
}
