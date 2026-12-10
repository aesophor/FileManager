import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/file_manager_provider.dart';
import 'folder_share_service.dart';
import 'save_copy_service.dart';

class IntentHandlerService {
  static const MethodChannel _channel = MethodChannel('dev.aesophor.filemanager/root_shizuku');

  // Registry to map resolved local cache paths back to their original content:// URIs
  static final Map<String, String> _resolvedUris = {};

  /// Checks if a cache path was resolved from a content URI.
  static bool isIncomingCacheFile(String cachePath) {
    return _resolvedUris.containsKey(cachePath);
  }

  /// Gets the original content URI associated with a cache path, if any.
  static String? getOriginalUri(String cachePath) {
    return _resolvedUris[cachePath];
  }

  static int _held = 0;
  static Completer<void>? _idle;

  /// Holds off [whenIncomingHandled] until the returned release is called
  static void Function() holdShareCleanup() {
    _held++;
    _idle ??= Completer<void>();
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (--_held == 0) {
        _idle?.complete();
        _idle = null;
      }
    };
  }

  /// Done once incoming files being saved / opened have been read (File
  /// Manager's own Share deletes its shared copies only after that)
  static Future<void> whenIncomingHandled() => _idle?.future ?? Future.value();

  /// Copies of opened files (resolveContentUri's "incoming_…" folders)
  /// older than an hour: no longer being viewed. Run at start and with each
  /// new file.
  static Future<void> deleteOldCopies() async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(hours: 1));
      await for (final e in (await getTemporaryDirectory()).list()) {
        // Opened since File Manager started: may still be on screen
        if (!p.basename(e.path).startsWith('incoming_') || _openCopies.contains(e.path)) continue;
        try {
          if ((await e.stat()).modified.isBefore(cutoff)) await e.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Folders of the files opened since File Manager started
  static final Set<String> _openCopies = {};

  /// A file sent to File Manager ({"mode", "uris"} from MainActivity's
  /// takeIncoming): "open" opens the first; "save" (Save File) / "self" (Save
  /// File from File Manager's own Share: stay in the app) saves them all.
  static Future<void> handleIncomingIntent(BuildContext context, Map<String, Object?> incoming) async {
    final mode = incoming['mode'] as String? ?? 'open';
    final uris = [...(incoming['uris'] as List<Object?>? ?? const []).whereType<String>()];
    unawaited(deleteOldCopies());
    // Save to a picked folder, then go back to the app it came from
    if (mode != 'open') {
      if (context.mounted) await _save(context, uris, goBack: mode == 'save');
      return;
    }

    if (uris.isEmpty) return;
    var targetPath = uris.first;
    if (targetPath.startsWith('content://')) {
      try {
        final result = await _channel.invokeMapMethod<String, Object?>('resolveContentUri', {'uri': targetPath});
        if (result == null || result['success'] != true) return;
        targetPath = result['cachePath'] as String;
        _openCopies.add(p.dirname(targetPath));
      } catch (e) {
        debugPrint('Error resolving content URI: $e');
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error reading shared file: $e')),
          );
        }
        return;
      }
    }

    if (context.mounted) {
      final provider = context.read<FileManagerProvider>();

      // Bypass "open-with" sheet/loop for incoming file intents by opening natively directly if supported
      if (provider.hasNativeViewer(targetPath)) {
        await provider.openFileNatively(context, targetPath);
      } else {
        await provider.openFile(context, targetPath);
      }
    }
  }

  /// Save File: copies each sent file (content:// or file://) to its own
  /// temp file under its own name, saves them to a picked folder, then
  /// removes the temp files. Text or a link (no file): nothing to save.
  static Future<void> _save(BuildContext context, List<String> uris, {required bool goBack}) async {
    final paths = <String>[], names = <String>[], temps = <String>[];
    var unreadable = 0;
    try {
      for (final uri in uris) {
        try {
          if (uri.startsWith('content://')) {
            final r = await _channel.invokeMapMethod<String, Object?>('resolveContentUri', {'uri': uri});
            if (r == null || r['success'] != true) throw Exception('not read');
            final cachePath = r['cachePath'] as String;
            temps.add(p.dirname(cachePath)); // its incoming_… folder
            paths.add(cachePath);
            names.add(p.basename(cachePath));
          } else if (uri.startsWith('/')) {
            // file:// URI, sent as its path
            if (!File(uri).existsSync()) throw Exception('not found');
            paths.add(uri);
            names.add(p.basename(uri));
          }
        } catch (_) {
          unreadable++;
        }
      }
      if (paths.isEmpty) {
        await SaveCopyService.toast(unreadable > 0 ? 'Could not read the shared file' : 'Nothing to save: not a file');
        return;
      }
      if (unreadable > 0) {
        await SaveCopyService.toast('$unreadable of ${paths.length + unreadable} files could not be read');
      }
      if (!context.mounted) return;
      if (await SaveCopyService.saveTo(context, paths, names: names) && goBack) {
        await const MethodChannel('dev.aesophor.filemanager/notifications').invokeMethod('moveTaskToBack');
      }
    } catch (e) {
      await SaveCopyService.toast('Could not read the shared file: $e');
    } finally {
      // From File Manager's own Share: its copies are read now
      if (!goBack) FolderShareService.dropSharedCopies();
      for (final t in temps) {
        try {
          await Directory(t).delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Writes edited file contents back to the original content URI.
  static Future<bool> saveContentUriFile(String cachePath, String content) async {
    final originalUri = _resolvedUris[cachePath];
    if (originalUri == null) return false;

    try {
      final bool? success = await _channel.invokeMethod<bool>('writeContentUri', {
        'uri': originalUri,
        'content': content,
      });
      return success ?? false;
    } catch (e) {
      debugPrint('Error saving to content URI: $e');
      return false;
    }
  }
}
