import 'package:flutter/material.dart';

/// One option of a dialog's choice group (File Already Exists, Drag & Drop):
/// filled when chosen, outlined otherwise. The dialog's Confirm button acts.
class ChoiceButton extends StatelessWidget {
  final Widget child;
  final bool selected;

  /// Null: not available (greyed out)
  final VoidCallback? onTap;

  const ChoiceButton({super.key, required this.child, required this.selected, this.onTap});

  @override
  Widget build(BuildContext context) {
    // Little side padding: three fit in a row on a 720 px screen
    const pad = EdgeInsets.symmetric(horizontal: 4, vertical: 6);
    return selected
        ? FilledButton(onPressed: onTap, style: FilledButton.styleFrom(padding: pad), child: child)
        : OutlinedButton(onPressed: onTap, style: OutlinedButton.styleFrom(padding: pad), child: child);
  }
}
