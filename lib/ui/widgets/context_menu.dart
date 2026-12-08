import 'package:flutter/material.dart';
import 'nfile_icon.dart';

/// One look for every popup / context menu in the app
abstract final class ContextMenu {
  static const double itemHeight = 40;
  static const double elevation = 8;
  static const double iconSize = 20;
  static const double iconGap = 12;
  static const double radius = 16;
  static const ShapeBorder shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(radius)));
  static const PopupMenuPosition position = PopupMenuPosition.under;
  static const TextStyle labelStyle = TextStyle(fontWeight: FontWeight.w500);
  static const Color destructiveColor = Colors.redAccent;

  /// Icon + label menu entry
  static PopupMenuItem<T> item<T>(T value, IconData icon, String label,
          {Color? color, Color? iconColor, bool enabled = true}) =>
      PopupMenuItem<T>(
        height: itemHeight,
        value: value,
        enabled: enabled,
        child: row(icon, label, color: color, iconColor: iconColor),
      );

  /// Red entry (Delete and the like)
  static PopupMenuItem<T> destructive<T>(T value, IconData icon, String label) =>
      item(value, icon, label, color: destructiveColor);

  /// Entry with a check mark in front when [checked] (sort order, filter, ...)
  static PopupMenuItem<T> checked<T>(T value, String label, {required bool checked}) => PopupMenuItem<T>(
        height: itemHeight,
        value: value,
        child: Builder(
          builder: (context) => Row(children: [
            SizedBox(
              width: 24,
              child: checked ? Icon(Icons.check, size: iconSize, color: Theme.of(context).colorScheme.primary) : null,
            ),
            const SizedBox(width: iconGap),
            Flexible(child: Text(label, style: labelStyle)),
          ]),
        ),
      );

  /// Icon + label row, for entries that need a custom [PopupMenuItem]
  static Widget row(IconData icon, String label, {Color? color, Color? iconColor}) => Row(children: [
        NfileIcon(icon, size: iconSize, color: iconColor ?? color),
        const SizedBox(width: iconGap),
        Flexible(child: Text(label, style: labelStyle.copyWith(color: color))),
      ]);
}
