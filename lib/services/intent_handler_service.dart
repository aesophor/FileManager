import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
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

  /// Resolves the incoming files (handling content:// URIs) and opens the first;
  /// through Save As (open with) or Save (share sheet): saves them all.
  static Future<void> handleIncomingIntent(BuildContext context, List<String> rawPaths) async {
    // Read first: a later intent would replace it. "save", "self" (from File
    // Manager's own Share: stay in the app afterwards) or "" (open)
    var saveMode = '';
    var saveUris = const <String>[];
    try {
      final launch = await _channel.invokeMapMethod<String, Object?>('takeSaveAsLaunch');
      saveMode = launch?['mode'] as String? ?? '';
      saveUris = [...(launch?['uris'] as List<Object?>? ?? const []).whereType<String>()];
    } catch (_) {}
    // Save to a picked folder, then go back to the app it came from
    if (saveMode.isNotEmpty) {
      if (context.mounted) await _save(context, saveUris, goBack: saveMode == 'save');
      return;
    }

    final paths = <String>[];
    for (final rawPath in rawPaths.where((p) => p.isNotEmpty)) {
      var targetPath = rawPath;
      if (rawPath.startsWith('content://')) {
        try {
          final result = await _channel.invokeMethod('resolveContentUri', {'uri': rawPath});
          if (result != null && result['success'] == true) {
            final cachePath = result['cachePath'] as String;
            _resolvedUris[cachePath] = rawPath;
            targetPath = cachePath;
          }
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
      paths.add(targetPath);
    }
    if (paths.isEmpty) return;
    final targetPath = paths.first;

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
            temps.add(cachePath);
            paths.add(cachePath);
            final name = p.basename(r['fileName'] as String? ?? '');
            names.add(name.isEmpty || name.startsWith('temp_file') ? p.basename(cachePath) : name);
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
          await File(t).delete();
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
