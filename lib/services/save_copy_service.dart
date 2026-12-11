import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../core/utils.dart';
import '../providers/file_manager_provider.dart';
import 'remote/on_phone_files.dart';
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
      if (OnPhoneFiles.handles(sourcePath)) {
        // A file of a folder on this phone (Termux): read in place, then
        // (Move) removed there
        await OnPhoneFiles.copyTo(sourcePath, dest);
        if (move) {
          try {
            await OnPhoneFiles.delete(sourcePath);
          } catch (e) {
            // Copied, but not moved: said so (the viewer keeps showing it)
            if (context.mounted) _toast(context, 'Copied to $destDir, but the original couldn\'t be removed: $e');
            return null;
          }
        }
      } else if (move) {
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

  /// Save As / share sheet Save: pick a folder, copy [paths] into it (named
  /// [names], default their own). True if saved.
  static Future<bool> saveTo(BuildContext context, List<String> paths, {List<String>? names}) async {
    final picked = await InternalFilePickerScreen.show(
      context,
      rootPath: '/storage/emulated/0',
      pickDirectory: true,
      confirmLabel: 'Save Here',
      title: 'Save to',
    );
    if (picked == null || picked.isEmpty || !context.mounted) return false;
    final destDir = picked.first;
    try {
      for (var i = 0; i < paths.length; i++) {
        final dest = _uniquePath(destDir, names?[i] ?? p.basename(paths[i]));
        if (OnPhoneFiles.handles(paths[i])) {
          // A file of a folder on this phone (Termux): read in place
          await OnPhoneFiles.copyTo(paths[i], dest);
        } else {
          await File(paths[i]).copy(dest);
        }
      }
    } catch (e) {
      await toast('Save failed: $e');
      return false;
    }
    await toast('Saved to $destDir');
    if (!context.mounted) return true;
    final provider = context.read<FileManagerProvider>();
    provider.loadDirectory(provider.currentPath, showLoading: false, clearCache: true);
    return true;
  }

  /// Android toast: seen over the Open with sheet, and over the app File
  /// Manager returns to after Save File
  static Future<void> toast(String text) async {
    try {
      await const MethodChannel('dev.aesophor.filemanager/root_shizuku').invokeMethod('toast', {'text': text});
    } catch (_) {}
  }

  /// "name.pdf" -> "name (1).pdf", "name (2).pdf", ... if the name is taken.
  static String _uniquePath(String dir, String name) {
    name = FileUtils.storageSafeName(name);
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
