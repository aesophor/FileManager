import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../models/file_item_model.dart';
import '../../services/root_shizuku_service.dart';

/// Root Explorer style permission editor: Owner / Group / Others x Read / Write /
/// Execute, plus Set UID / Set GID / Sticky, with a live `drwxr-x--- (750)` preview.
class PermissionsDialog extends StatefulWidget {
  final String name;
  final int mode;
  final bool isDirectory;

  /// Applies the picked mode; null when it took effect, else why not (shown in
  /// the window).
  final Future<String?> Function(int mode) apply;

  const PermissionsDialog({
    super.key,
    required this.name,
    required this.mode,
    required this.isDirectory,
    required this.apply,
  });

  /// Shows the editor; Apply runs chmod and the window closes only once it took
  /// effect (otherwise the reason shows inside it, not in a snackbar hidden behind
  /// the Info window). Returns the new mode, or null when cancelled / unchanged.
  static Future<int?> editAndApply(
    BuildContext context, {
    required String path,
    required int mode,
    required bool isDirectory,
    required bool useRoot,
  }) {
    return showDialog<int>(
      context: context,
      builder: (_) => PermissionsDialog(
        name: path.split('/').last,
        mode: mode,
        isDirectory: isDirectory,
        apply: (m) async => await chmod(path, m, useRoot: useRoot)
            ? null
            : "Android doesn't allow changing permissions on this storage.",
      ),
    );
  }

  /// Editor for a network file (SFTP / FTP): [apply] changes it on the server.
  static Future<int?> editRemote(
    BuildContext context, {
    required String name,
    required int mode,
    required bool isDirectory,
    required Future<String?> Function(int mode) apply,
  }) {
    return showDialog<int>(
      context: context,
      builder: (_) => PermissionsDialog(name: name, mode: mode, isDirectory: isDirectory, apply: apply),
    );
  }

  /// chmod [path] to [mode] (the 12 permission bits). Tries as the app first, then
  /// as root / Shizuku. Shared storage goes through FUSE, which ignores chmod, so the
  /// privileged try targets the backing /data/media path. True when stat() shows
  /// the new mode afterwards.
  static Future<bool> chmod(String path, int mode, {required bool useRoot}) async {
    final want = mode & 0xfff;
    final oct = want.toRadixString(8);
    bool applied() {
      try {
        return FileStat.statSync(path).mode & 0xfff == want;
      } catch (_) {
        return false;
      }
    }

    try {
      await Process.run('chmod', [oct, path]).timeout(const Duration(seconds: 5));
    } catch (_) {}
    if (applied()) return true;

    var target = path;
    final m = RegExp(r'^/storage/emulated/(\d+)(/.*)?$').firstMatch(path);
    if (m != null) target = '/data/media/${m[1]}${m[2] ?? ''}';
    final quoted = "'${target.replaceAll("'", r"'\''")}'";
    try {
      await RootShizukuService.runCommand('chmod $oct $quoted', useRoot: useRoot).timeout(const Duration(seconds: 10));
    } catch (_) {}
    return applied();
  }

  @override
  State<PermissionsDialog> createState() => _PermissionsDialogState();
}

class _PermissionsDialogState extends State<PermissionsDialog> {
  late int _mode = widget.mode & 0xfff;
  bool _busy = false;
  String? _error;

  Future<void> _apply() async {
    if (_mode == widget.mode & 0xfff) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.apply(_mode);
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, _mode);
    } else {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  bool _bit(int b) => _mode & b != 0;
  void _toggle(int b) => setState(() {
    _mode ^= b;
    _error = null;
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    final header = theme.textTheme.labelSmall?.copyWith(color: muted, fontWeight: FontWeight.w600);
    final label = theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600);

    // Column bits: owner 0400 0200 0100, group 040 020 010, others 04 02 01,
    // special 04000 02000 01000 (setuid, setgid, sticky)
    TableRow row(String name, int shift) => TableRow(
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Text(name, style: label),
        ),
        for (final b in [4, 2, 1])
          Center(
            child: Checkbox(
              value: _bit(b << shift),
              visualDensity: VisualDensity.compact,
              onChanged: (_) => _toggle(b << shift),
            ),
          ),
      ],
    );

    // Fixed label column so both tables (around the divider) line up
    const labelColumn = {0: FixedColumnWidth(72)};

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Permissions'),
                Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
            ),
          ),
          // Live preview
          Text(
            FileItemModel.modeWithOctal(_mode, isDirectory: widget.isDirectory),
            style: theme.textTheme.titleSmall?.copyWith(
              fontFamily: 'monospace',
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      // Fixed size: the error line below must not resize the window
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Table(
                columnWidths: labelColumn,
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    children: [
                      const SizedBox.shrink(),
                      for (final h in ['Read', 'Write', 'Execute']) Center(child: Text(h, style: header)),
                    ],
                  ),
                  row('Owner', 6),
                  row('Group', 3),
                  row('Others', 0),
                ],
              ),
              Divider(height: 16, thickness: 0.5, color: theme.dividerColor.withValues(alpha: 0.4)),
              Table(
                columnWidths: labelColumn,
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  // Special bits in the same columns: setuid 04000, setgid 02000, sticky 01000
                  TableRow(
                    children: [
                      const SizedBox.shrink(),
                      for (final h in ['Set UID', 'Set GID', 'Sticky'])
                        Center(child: Text(h, style: header)),
                    ],
                  ),
                  row('Special', 9),
                ],
              ),
              const SizedBox(height: 10),
              // Always takes its line, blank until Apply fails
              Visibility(
                visible: _error != null,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Row(
                  children: [
                    Icon(Icons.error_outline, size: 18, color: theme.colorScheme.error),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error ?? ' ',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _busy ? null : _apply,
          style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          child: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Apply'),
        ),
      ],
    );
  }
}
