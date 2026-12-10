import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../providers/file_manager_provider.dart';
import '../core/utils.dart';
import '../ui/widgets/progress_panel.dart';
import '../ui/widgets/dialog_header.dart';
import 'remote/remote_paths.dart';
import 'intent_handler_service.dart';

/// Zips one folder (args: source, destination, reply port) in its own
/// isolate, so sharing can stop it at once. Files are streamed one at a
/// time, not the whole folder held in memory. Sends progress as
/// [bytes done, bytes total, file being added], then null when done or the
/// error text.
@pragma('vm:entry-point')
Future<void> _zipFolderIsolate(List<Object> args) async {
  final src = args[0] as String;
  final dest = args[1] as String;
  final reply = args[2] as SendPort;
  try {
    final base = p.dirname(src);
    final entries = Directory(src).listSync(recursive: true, followLinks: false);
    var total = 0;
    for (final e in entries) {
      if (e is File) {
        try {
          total += e.lengthSync();
        } catch (_) {}
      }
    }
    var done = 0;
    final clock = Stopwatch()..start();
    var lastSent = -1000;
    final encoder = ZipFileEncoder()..create(dest);
    // Folder entries too, so empty folders survive
    void addDir(String dir) => encoder.addArchiveFile(ArchiveFile('${p.relative(dir, from: base)}/', 0, null)..isFile = false);
    addDir(src);
    for (final e in entries) {
      if (e is Directory) {
        addDir(e.path);
      } else if (e is File) {
        final name = p.relative(e.path, from: base);
        // A few updates a second is enough for the bar
        if (clock.elapsedMilliseconds - lastSent >= 150) {
          lastSent = clock.elapsedMilliseconds;
          reply.send([done, total, name]);
        }
        await encoder.addFile(e, name);
        try {
          done += e.lengthSync();
        } catch (_) {}
      }
    }
    reply.send([total, total, '']);
    await encoder.close();
    reply.send(null);
  } catch (e) {
    reply.send('$e');
  }
}

/// What the share compression window shows.
class _ZipProgress {
  final String title;
  final String file;
  final double percent;
  final String detail;
  const _ZipProgress(this.title, this.file, this.percent, this.detail);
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

  static void _deleteAll(Iterable<FileSystemEntity> items) {
    for (final f in items) {
      try {
        if (f.existsSync()) f.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// Deletes [files] once File Manager is back in front: the app shared to
  /// may still be reading them while it's open.
  static void _deleteWhenBack(List<FileSystemEntity> files) {
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(
      onResume: () async {
        listener.dispose();
        // Shared to File Manager's own Save File: it may not have read them yet
        await IntentHandlerService.whenIncomingHandled().timeout(const Duration(minutes: 5), onTimeout: () {});
        _deleteAll(files);
      },
    );
  }

  /// The share plugin copies every shared file into cache/share_plus and
  /// only empties it on the next share, so a shared video or APK stayed
  /// there. Removes those copies.
  static Future<void> clearPluginCopies() async {
    try {
      final dir = Directory(p.join((await getTemporaryDirectory()).path, 'share_plus'));
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  /// Share.shareXFiles, then drops the plugin's copies (and [temps]) once
  /// they're no longer needed: at once if the sheet was closed without
  /// picking an app, else when File Manager is back in front (the app
  /// shared to may still be reading them while it's open).
  static Future<ShareResult> shareFiles(List<XFile> files, {String? text, List<FileSystemEntity> temps = const []}) async {
    final pluginCopies = Directory(p.join((await getTemporaryDirectory()).path, 'share_plus'));
    // The plugin copies each file to share_plus/<name>: two files with the
    // same name (a/x.txt, b/x.txt) would become one. Share later ones as
    // temp copies named "x (1).txt"
    final names = {for (final f in files) p.basename(f.path)};
    final used = <String>{};
    Directory? renamedDir;
    final unique = <XFile>[];
    for (final f in files) {
      final name = p.basename(f.path);
      if (used.add(name)) {
        unique.add(f);
        continue;
      }
      final base = p.basenameWithoutExtension(name), ext = p.extension(name);
      var n = 1;
      var newName = '$base ($n)$ext';
      while (names.contains(newName) || used.contains(newName)) {
        newName = '$base (${++n})$ext';
      }
      used.add(newName);
      try {
        renamedDir ??= await Directory(p.join((await getTemporaryDirectory()).path, 'share_renamed')).create(recursive: true);
        final dir = await renamedDir.createTemp();
        unique.add(XFile((await File(f.path).copy(p.join(dir.path, newName))).path));
      } catch (_) {
        _deleteAll([...temps, if (renamedDir != null) renamedDir]);
        rethrow;
      }
    }
    files = unique;
    if (renamedDir != null) temps = [...temps, renamedDir];
    final ShareResult result;
    _inFlight = [...temps, pluginCopies];
    try {
      result = await Share.shareXFiles(files, text: text);
    } catch (_) {
      _deleteAll([...temps, pluginCopies]);
      rethrow;
    }
    if (result.status == ShareResultStatus.dismissed) {
      _deleteAll([...temps, pluginCopies]);
    } else {
      _deleteWhenBack([...temps, pluginCopies]);
    }
    return result;
  }

  /// The copies of the share in progress. Shared to File Manager's own Save
  /// File, the share never reports back (no result), so they'd stay:
  /// [dropSharedCopies] deletes them once that save is done.
  static List<FileSystemEntity> _inFlight = const [];

  static void dropSharedCopies() {
    _deleteAll(_inFlight);
    _inFlight = const [];
  }

  /// Shares files as they are and folders as ZIPs (after asking).
  static Future<void> sharePaths(BuildContext context, List<String> paths) async {
    if (paths.isEmpty) return;

    // Network items: download copies first, then share those. The copies are
    // temporary like the ZIPs and go with them.
    final downloads = <FileSystemEntity>[];
    if (paths.any(RemotePaths.isRemote)) {
      final local = await context.read<FileManagerProvider>().localCopiesFor(context, paths);
      if (local == null) return;
      for (var i = 0; i < paths.length; i++) {
        if (RemotePaths.isRemote(paths[i])) downloads.add(Directory(p.dirname(local[i])));
      }
      if (!context.mounted) {
        _deleteAll(downloads);
        return;
      }
      paths = local;
    }

    // Folders can't be shared as they are: ask before zipping them
    final folders = paths.where(FileSystemEntity.isDirectorySync).toList();
    if (folders.isNotEmpty) {
      final what = folders.length == 1 ? '1 folder' : '${folders.length} folders';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: DialogHeader(
            title: 'Compress before sharing?',
            subtitle:
                'Folders can only be shared as ZIP files. '
                'Compress $what${folders.length < paths.length ? ' (files are shared as they are)' : ''}?',
            subtitleMaxLines: null,
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Compress & Share')),
          ],
        ),
      );
      if (ok != true || !context.mounted) {
        _deleteAll(downloads);
        return;
      }
    }

    final zips = <File>[];
    final toShare = <XFile>[];
    if (folders.isNotEmpty) {
      final zipped = await _zipFolders(context, folders, zips);
      if (!zipped) {
        _deleteAll([...zips, ...downloads]); // stopped or failed: nothing is kept
        return;
      }
    }
    for (final path in paths) {
      if (FileSystemEntity.isFileSync(path)) toShare.add(XFile(path));
    }
    toShare.addAll(zips.map((f) => XFile(f.path)));

    final temps = <FileSystemEntity>[...zips, ...downloads.toSet()];
    if (toShare.isEmpty) {
      _deleteAll(temps);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No shareable items found.')));
      }
      return;
    }
    try {
      await shareFiles(toShare, temps: temps);
    } catch (e) {
      _deleteAll(temps);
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
    final progress = ValueNotifier(_ZipProgress('Compressing ${p.basename(folders.first)}.zip', '', 0, ''));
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
      barrierColor: Colors.black.withOpacity(0.4),
      builder: (ctx) {
        dialogContext = ctx;
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) cancel(); // Back stops it
          },
          // Same window as Compress, without Run in background
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
            child: Center(
              child: ValueListenableBuilder<_ZipProgress>(
                valueListenable: progress,
                builder: (_, s, __) => ProgressPanel(
                  title: s.title,
                  subtitle: s.file.isEmpty ? 'Preparing...' : s.file,
                  percent: s.percent,
                  detail: s.detail,
                  onCancel: cancel,
                ),
              ),
            ),
          ),
        );
      },
    );

    String? error;
    try {
      final dir = await _shareDir();
      for (var i = 0; i < folders.length; i++) {
        final folder = folders[i];
        final zip = _zipFileFor(dir, folder);
        zips.add(zip);
        final title = 'Compressing ${p.basename(folder)}.zip';
        final which = folders.length > 1 ? 'Folder ${i + 1} of ${folders.length}' : '';
        progress.value = _ZipProgress(title, '', 0, which);
        final port = ReceivePort();
        final isolate = await Isolate.spawn(_zipFolderIsolate, [folder, zip.path, port.sendPort]);
        final done = Completer<Object?>();
        final sub = port.listen((msg) {
          if (msg is List) {
            final total = msg[1] as int;
            final sizes = '${FileUtils.formatBytes(msg[0] as int, 1)} of ${FileUtils.formatBytes(total, 1)}';
            progress.value = _ZipProgress(
              title,
              msg[2] as String,
              total == 0 ? 1 : (msg[0] as int) / total,
              which.isEmpty ? sizes : '$which · $sizes',
            );
          } else if (!done.isCompleted) {
            done.complete(msg);
          }
        });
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
