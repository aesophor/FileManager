import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../providers/file_manager_provider.dart';
import 'remote/remote_paths.dart';

/// Zips one folder (args: source, destination, reply port) in its own
/// isolate, so sharing can stop it at once. Files are streamed one at a
/// time, not the whole folder held in memory. Replies null when done, or
/// the error text.
@pragma('vm:entry-point')
Future<void> _zipFolderIsolate(List<Object> args) async {
  final src = args[0] as String;
  final dest = args[1] as String;
  final reply = args[2] as SendPort;
  try {
    final base = p.dirname(src);
    final encoder = ZipFileEncoder()..create(dest);
    // Folder entries too, so empty folders survive
    void addDir(String dir) => encoder.addArchiveFile(
          ArchiveFile('${p.relative(dir, from: base)}/', 0, null)..isFile = false,
        );
    addDir(src);
    for (final e in Directory(src).listSync(recursive: true, followLinks: false)) {
      if (e is Directory) {
        addDir(e.path);
      } else if (e is File) {
        await encoder.addFile(e, p.relative(e.path, from: base));
      }
    }
    await encoder.close();
    reply.send(null);
  } catch (e) {
    reply.send('$e');
  }
}

class FolderShareService {
  /// ZIPs made for sharing live in the app's cache (cache/share_zips; Settings >
  /// Clear cache removes them too) and are
  /// deleted once they're no longer needed; anything an interrupted share
  /// left behind goes on a later share once it's an hour old.
  static Future<Directory> _shareDir() async {
    final dir = Directory(p.join((await getTemporaryDirectory()).path, 'share_zips'))..createSync(recursive: true);
    final cutoff = DateTime.now().subtract(const Duration(hours: 1));
    for (final f in dir.listSync().whereType<File>()) {
      try {
        if (f.lastModifiedSync().isBefore(cutoff)) f.deleteSync();
      } catch (_) {}
    }
    return dir;
  }

  /// "<folder>-<4 random digits>.zip", not an existing file.
  static File _zipFileFor(Directory dir, String folder) {
    final random = Random();
    while (true) {
      final f = File(p.join(dir.path, '${p.basename(folder)}-${1000 + random.nextInt(9000)}.zip'));
      if (!f.existsSync()) return f;
    }
  }

  static void _deleteAll(Iterable<File> files) {
    for (final f in files) {
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  /// Deletes [files] once File Manager is back in front: the app shared to
  /// may still be reading them while it's open.
  static void _deleteWhenBack(List<File> files) {
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(onResume: () {
      listener.dispose();
      _deleteAll(files);
    });
  }

  /// Shares files as they are and folders as ZIPs (after asking).
  static Future<void> sharePaths(BuildContext context, List<String> paths) async {
    if (paths.isEmpty) return;

    // Network items: download copies first, then share those
    if (paths.any(RemotePaths.isRemote)) {
      final local = await context.read<FileManagerProvider>().localCopiesFor(context, paths);
      if (local == null || !context.mounted) return;
      paths = local;
    }

    // Folders can't be shared as they are: ask before zipping them
    final folders = paths.where(FileSystemEntity.isDirectorySync).toList();
    if (folders.isNotEmpty) {
      final what = folders.length == 1 ? '1 folder' : '${folders.length} folders';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Compress before sharing?'),
          content: Text('Folders can only be shared as ZIP files. '
              'Compress $what${folders.length < paths.length ? ' (files are shared as they are)' : ''}?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Compress & Share')),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
    }

    final zips = <File>[];
    final toShare = <XFile>[];
    if (folders.isNotEmpty) {
      final zipped = await _zipFolders(context, folders, zips);
      if (!zipped) {
        _deleteAll(zips); // stopped or failed: nothing is kept
        return;
      }
    }
    for (final path in paths) {
      if (FileSystemEntity.isFileSync(path)) toShare.add(XFile(path));
    }
    toShare.addAll(zips.map((f) => XFile(f.path)));

    if (toShare.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No shareable items found.')));
      }
      return;
    }
    try {
      final result = await Share.shareXFiles(toShare);
      if (zips.isEmpty) return;
      // Sheet closed without picking an app: the ZIPs aren't needed any more
      if (result.status == ShareResultStatus.dismissed) {
        _deleteAll(zips);
      } else {
        _deleteWhenBack(zips);
      }
    } catch (e) {
      _deleteAll(zips);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not share: $e')));
      }
    }
  }

  /// Zips [folders] into [zips] behind a progress dialog. False when the user
  /// stopped it (Cancel / Back) or it failed; the ZIP being written is
  /// abandoned at once.
  static Future<bool> _zipFolders(BuildContext context, List<String> folders, List<File> zips) async {
    final stop = Completer<void>();
    BuildContext? dialogContext;
    void closeDialog() {
      final ctx = dialogContext;
      dialogContext = null;
      if (ctx != null && ctx.mounted) Navigator.of(ctx).pop();
    }

    void cancel() {
      if (!stop.isCompleted) stop.complete();
      closeDialog();
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogContext = ctx;
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) cancel(); // Back stops it
          },
          child: AlertDialog(
            content: const Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 20),
                Expanded(child: Text('Compressing folders for sharing...')),
              ],
            ),
            actions: [TextButton(onPressed: cancel, child: const Text('Cancel'))],
          ),
        );
      },
    );

    String? error;
    try {
      final dir = await _shareDir();
      for (final folder in folders) {
        final zip = _zipFileFor(dir, folder);
        zips.add(zip);
        final port = ReceivePort();
        final isolate = await Isolate.spawn(_zipFolderIsolate, [folder, zip.path, port.sendPort]);
        final done = Completer<Object?>();
        final sub = port.listen(done.complete);
        await Future.any([done.future, stop.future]);
        sub.cancel();
        port.close();
        if (stop.isCompleted) {
          isolate.kill(priority: Isolate.immediate);
          return false;
        }
        final reply = await done.future;
        if (reply != null) {
          error = '$reply';
          break;
        }
      }
    } catch (e) {
      error = '$e';
    }
    closeDialog();
    if (error != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not compress: $error')));
    }
    return error == null && !stop.isCompleted;
  }
}
