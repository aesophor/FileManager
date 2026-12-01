import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../providers/file_manager_provider.dart';
import '../ui/screens/internal_file_picker_screen.dart';

/// "Copy to" / "Move to" for the viewers: pick a folder (internal storage or SD card)
/// and copy or move the file there. Also how files opened from other apps (e.g. a PDF
/// from LINE, which only lives in File Manager's cache) get saved.
class SaveCopyService {
  /// Returns the destination path, or null if cancelled or failed.
  static Future<String?> copyOrMoveTo(BuildContext context, String sourcePath, {required bool move}) async {
    final picked = await InternalFilePickerScreen.show(
      context,
      rootPath: '/storage/emulated/0',
      pickDirectory: true,
      confirmLabel: move ? 'Move Here' : 'Copy Here',
      title: move ? 'Move to' : 'Copy to',
    );
    if (picked == null || picked.isEmpty || !context.mounted) return null;

    final destDir = picked.first;
    if (p.dirname(sourcePath) == destDir) {
      _toast(context, 'Already in this folder');
      return null;
    }
    final dest = _uniquePath(destDir, p.basename(sourcePath));
    try {
      if (move) {
        try {
          await File(sourcePath).rename(dest);
        } on FileSystemException {
          // Different volume (e.g. internal -> SD card): copy, then delete
          await File(sourcePath).copy(dest);
          await File(sourcePath).delete();
        }
      } else {
        await File(sourcePath).copy(dest);
      }
    } catch (e) {
      if (context.mounted) _toast(context, '${move ? 'Move' : 'Copy'} failed: $e');
      return null;
    }
    if (!context.mounted) return dest;
    final provider = context.read<FileManagerProvider>();
    provider.loadDirectory(provider.currentPath, showLoading: false, clearCache: true);
    _toast(context, '${move ? 'Moved' : 'Copied'} to $destDir');
    return dest;
  }

  /// "name.pdf" -> "name (1).pdf", "name (2).pdf", ... if the name is taken.
  static String _uniquePath(String dir, String name) {
    var candidate = p.join(dir, name);
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    for (var n = 1; FileSystemEntity.typeSync(candidate) != FileSystemEntityType.notFound; n++) {
      candidate = p.join(dir, '$base ($n)$ext');
    }
    return candidate;
  }

  static void _toast(BuildContext context, String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }
}
