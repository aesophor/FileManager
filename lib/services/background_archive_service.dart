import 'dart:async';
import 'operations_tracker.dart';
import 'progress_notifications.dart';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:archive/archive_io.dart';
import 'package:dart_lz4/dart_lz4.dart';
import 'package:just_zstd/just_zstd.dart';
import '../providers/file_manager_provider.dart';
import 'package:provider/provider.dart';
import '../ui/widgets/background_operation_progress_dialog.dart';
import 'archive_service.dart';
import 'native_archive_service.dart';
import 'package:nfile/services/archive_names.dart';

class BackgroundOperation {
  final String id;
  final String title;
  final String archiveName;
  final bool isCompression;
  double progress; // 0.0 to 1.0
  String currentFile;
  bool isRunningInBackground;

  /// Last progress notification: percent and time (Android drops updates past
  /// a few per second, which could be the final result).
  int notifiedPct = -1;

  /// Extraction in Dart of a .tar.gz: the decompressed tar it writes first
  /// (deleted here too: Cancel kills the worker before it can clean up).
  String? tempPath;
  DateTime notifiedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Compression, RAR / 7z / TAR.ZST extraction: the native operation to cancel
  /// (see NativeArchiveService)
  String? nativeId;
  bool cancelled = false;

  /// Runs once if the job is cancelled (onComplete doesn't run then): its
  /// caller's temporary files can go.
  void Function()? onCancelled;

  /// Extraction in Dart (ZIP / TAR): this job's own worker and its messages (a
  /// job started later must not take them over)
  Isolate? isolate;
  ReceivePort? port;

  /// Completes when this job's progress dialog has closed.
  Future<void> dialogClosed = Future<void>.value();

  /// Lets the next queued archive job start (see _waitTurn); idempotent.
  void Function()? releaseSlot;

  /// Its entry in the folder views' operations list.
  OngoingOperation? entry;

  BackgroundOperation({
    required this.id,
    required this.title,
    required this.archiveName,
    required this.isCompression,
    this.progress = 0.0,
    this.currentFile = '',
    this.isRunningInBackground = false,
  });
}

class BackgroundArchiveService {
  static final BackgroundArchiveService instance = BackgroundArchiveService._();
  BackgroundArchiveService._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'cancelOperationFromNotification') {
        // A background copy / move's notification, or else the archive job's
        final id = call.arguments;
        if (id is int && ProgressNotifications.cancelFromNotification(id)) return;
        // The archive job whose notification it is (not the one on screen)
        for (final op in _running.toList()) {
          if (op.id.hashCode == id) _cancel(op);
        }
      }
    });
  }

  static const _channel = MethodChannel('dev.aesophor.filemanager/notifications');

  final ValueNotifier<BackgroundOperation?> activeOperation = ValueNotifier(null);

  /// Jobs started and not over yet (running or waiting their turn).
  final Set<BackgroundOperation> _running = {};

  /// Archive jobs run one at a time: each waits for the one started before it.
  Future<void> _queueTail = Future<void>.value();
  int _queued = 0; // jobs holding or waiting for a turn

  /// Waits until the archive jobs started before [operation] are over (the
  /// dialog says "Waiting" meanwhile). False if it was cancelled while waiting.
  Future<bool> _waitTurn(BackgroundOperation operation) async {
    final prev = _queueTail;
    final done = Completer<void>();
    _queueTail = done.future;
    var released = false;
    operation.releaseSlot = () {
      if (released) return;
      released = true;
      _queued--;
      // (Cancelled while waiting: the next job still waits for the one before)
      prev.whenComplete(done.complete);
    };
    final waits = _queued++ > 0;
    if (waits) {
      operation.currentFile = 'Waiting for the previous archive job...';
      _notifyIfShown(operation);
    }
    await prev;
    if (operation.cancelled) return false;
    if (waits) {
      // Its turn: "Preparing..." until the first file
      operation.currentFile = '';
      _notifyIfShown(operation);
    }
    return true;
  }

  /// Lists [operation] in the operations list of each storage in [paths].
  void _track(BuildContext context, BackgroundOperation operation, OperationKind kind, List<String> paths, String dest) {
    FileManagerProvider? fm;
    try {
      fm = Provider.of<FileManagerProvider>(context, listen: false);
    } catch (_) {}
    operation.entry = OperationsTracker.instance.add(
      kind: kind,
      name: operation.archiveName,
      destination: fm?.displayLocation(dest) ?? dest,
      storages: () => {for (final x in paths) fm?.storageKeyFor(x) ?? '/'},
      canOpen: () =>
          operation.isRunningInBackground && !operation.cancelled && _running.contains(operation) && (fm?.noProgressDialog ?? true),
      open: (ctx) => _showAgain(ctx, operation),
    );
  }

  /// Operations list > tap: a hidden job's progress dialog comes back.
  void _showAgain(BuildContext context, BackgroundOperation operation) {
    if (!operation.isRunningInBackground || operation.cancelled || !_running.contains(operation)) return;
    operation.isRunningInBackground = false;
    _cancelNotification(operation);
    activeOperation.value = operation;
    operation.dialogClosed = BackgroundOperationProgressDialog.show(context, this);
  }

  void _notifyIfShown(BackgroundOperation operation) {
    if (identical(activeOperation.value, operation)) {
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      activeOperation.notifyListeners();
    }
  }

  Future<void> startCompression({
    required BuildContext context,
    required List<String> sourcePaths,
    required String destinationPath,
    required String format,
    required int level,
    required bool deleteSource,
    int? splitSizeMB,
    String? password,
    bool separateArchives = false,
    Future<void> Function(bool success, bool hidden)? onComplete,
    void Function()? onCancelled,
    // Where the operations list shows it (network folders: not the cache copies)
    List<String>? listFor,
    String? listDest,
  }) async {
    final archiveName = p.basename(destinationPath);
    final operation = BackgroundOperation(
      id: 'compress_${DateTime.now().millisecondsSinceEpoch}',
      title: 'Compressing Files',
      archiveName: archiveName,
      isCompression: true,
    )..onCancelled = onCancelled;

    activeOperation.value = operation;
    _running.add(operation);
    _track(context, operation, OperationKind.compress, listFor ?? [...sourcePaths, destinationPath],
        listDest ?? p.dirname(destinationPath));

    // Show progress dialog
    operation.dialogClosed = BackgroundOperationProgressDialog.show(context, this);

    // Another archive job still running: this one starts when it's over
    if (!await _waitTurn(operation)) return;
    operation.entry?.started.value = true;

    // libarchive, natively: streamed from disk (any size), progress per file
    if (!NativeArchiveService.canCreate(format)) {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Compression failed: unsupported format $format',
          isError: true, onComplete: onComplete, native: true);
      return;
    }
    return _compressNative(context, operation, sourcePaths, destinationPath, format, level, password, deleteSource,
        splitSizeMB, separateArchives, onComplete);
  }

  Future<void> startExtraction({
    required BuildContext context,
    required String archivePath,
    required String destinationDir,
    String? password,
    Future<void> Function(bool success, bool hidden)? onComplete,
    void Function()? onCancelled,
    List<String>? listFor,
    String? listDest,
  }) async {
    final archiveName = p.basename(archivePath);
    final operation = BackgroundOperation(
      id: 'extract_${DateTime.now().millisecondsSinceEpoch}',
      title: 'Extracting Archive',
      archiveName: archiveName,
      isCompression: false,
    )..onCancelled = onCancelled;

    activeOperation.value = operation;
    _running.add(operation);
    _track(context, operation, OperationKind.extract, listFor ?? [archivePath, destinationDir],
        listDest ?? destinationDir);

    operation.dialogClosed = BackgroundOperationProgressDialog.show(context, this);

    // Another archive job still running: this one starts when it's over
    if (!await _waitTurn(operation)) return;
    operation.entry?.started.value = true;

    if (NativeArchiveService.handles(archivePath)) {
      return _extractNative(context, operation, archivePath, destinationDir, onComplete);
    }

    final port = ReceivePort();
    operation.port = port;
    final tempTar = operation.tempPath =
        p.join(Directory.systemTemp.path, 'extract_${DateTime.now().microsecondsSinceEpoch}.tar');

    try {
      operation.isolate = await Isolate.spawn(
        _extractIsolateTask,
        {
          'sendPort': port.sendPort,
          'archivePath': archivePath,
          'destinationDir': destinationDir,
          'password': password,
          'tempTar': tempTar,
        },
      );
    } catch (e) {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Extraction failed: $e', isError: true, onComplete: onComplete);
      return;
    }
    if (operation.cancelled) {
      operation.isolate?.kill(priority: Isolate.immediate);
      port.close();
      return;
    }

    port.listen((message) {
      if (message is Map<String, dynamic>) {
        final status = message['status'] as String;
        if (status == 'progress') {
          final progress = message['progress'] as double;
          final currentFile = message['currentFile'] as String;

          operation.progress = progress;
          operation.entry?.progress.value = progress.clamp(0.0, 1.0).toDouble();
          operation.currentFile = currentFile;
          // Only its own dialog (another job may be on screen)
          _notifyIfShown(operation);

          if (operation.isRunningInBackground) {
            _updateNotification(operation);
          }
        } else if (status == 'completed') {
          _onOperationComplete(context, operation, 'Archive extracted successfully', onComplete: onComplete);
        } else if (status == 'error') {
          final error = message['error'] as String;
          _onOperationComplete(context, operation, 'Extraction failed: $error', isError: true, onComplete: onComplete);
        }
      }
    });
  }

  /// libarchive writes the archive natively (no isolate); progress comes over the
  /// channel. Nothing is left of an archive that fails or is cancelled.
  Future<void> _compressNative(
    BuildContext context,
    BackgroundOperation operation,
    List<String> sourcePaths,
    String destinationPath,
    String format,
    int level,
    String? password,
    bool deleteSource,
    int? splitSizeMB,
    bool separateArchives,
    Future<void> Function(bool success, bool hidden)? onComplete,
  ) async {
    operation.currentFile = 'Scanning files...';
    // One archive, or one per item next to the chosen destination
    final jobs = compressJobs(sourcePaths, destinationPath, format, separateArchives);
    String? error;
    // Archives finished before a Cancel (several jobs): removed with it, unless
    // they replaced an older file
    final made = <String>[];
    void removeMade() {
      for (final f in made) {
        try {
          File(f).deleteSync();
        } catch (_) {}
      }
    }

    try {
      for (var k = 0; k < jobs.length; k++) {
        if (operation.cancelled) return removeMade();
        final (sources, dest) = jobs[k];
        final opId = NativeArchiveService.newOperationId();
        operation.nativeId = opId;
        final isNew = !File(dest).existsSync();
        final written = await NativeArchiveService.create(
          sources,
          dest,
          format: format,
          level: level,
          password: format == 'zip' ? password : null,
          splitSizeMB: splitSizeMB,
          operationId: opId,
          onProgress: (done, total, file) {
            if (operation.cancelled) return;
            final f = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
            operation.progress = (k + f) / jobs.length;
            operation.entry?.progress.value = operation.progress;
            operation.currentFile = file;
            if (activeOperation.value == operation) {
              // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
              activeOperation.notifyListeners();
            }
            if (operation.isRunningInBackground) _updateNotification(operation);
          },
        );
        if (isNew) made.addAll(written);
      }
      // Cancelled as the last archive ended
      if (operation.cancelled) return removeMade();
      // Only once every archive is complete
      if (deleteSource) {
        for (final path in sourcePaths) {
          // Cancel now keeps the sources not deleted yet (the archives stay:
          // they are complete)
          if (operation.cancelled) break;
          final type = FileSystemEntity.typeSync(path);
          if (type == FileSystemEntityType.directory) {
            await Directory(path).delete(recursive: true);
          } else if (type == FileSystemEntityType.file) {
            await File(path).delete();
          }
        }
      }
    } on ArchiveCancelledException {
      removeMade();
      _cancel(operation); // (already done by Cancel: makes sure the queue moves on)
      return;
    } catch (e) {
      error = e.toString();
    } finally {
      operation.nativeId = null;
    }
    if (operation.cancelled) {
      // Cancelled while deleting the sources: some are gone, the archive is there
      if (deleteSource && context.mounted) {
        final provider = Provider.of<FileManagerProvider>(context, listen: false);
        await provider.loadDirectory(provider.currentPath, showLoading: false);
      }
      return;
    }
    if (error == null) {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Archive created successfully', onComplete: onComplete, native: true);
    } else {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Compression failed: $error', isError: true, onComplete: onComplete, native: true);
    }
  }

  /// RAR / 7z: libarchive runs natively, so no isolate; progress comes over the channel.
  Future<void> _extractNative(
    BuildContext context,
    BackgroundOperation operation,
    String archivePath,
    String destinationDir,
    Future<void> Function(bool success, bool hidden)? onComplete,
  ) async {
    final opId = NativeArchiveService.newOperationId();
    operation.nativeId = opId;
    operation.currentFile = 'Reading archive...';
    String? error;
    try {
      await NativeArchiveService.extract(
        archivePath,
        dest: destinationDir,
        operationId: opId,
        onProgress: (done, total, file) {
          if (operation.cancelled) return;
          operation.progress = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
          operation.entry?.progress.value = operation.progress;
          operation.currentFile = file;
          // Another operation may have taken the dialog since "Run in background"
          if (activeOperation.value == operation) {
            // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
            activeOperation.notifyListeners();
          }
          if (operation.isRunningInBackground) _updateNotification(operation);
        },
      );
    } on ArchiveCancelledException {
      _cancel(operation); // (already done by Cancel: makes sure the queue moves on)
      return;
    } catch (e) {
      error = e.toString();
    } finally {
      operation.nativeId = null;
    }
    // Cancelled while libarchive was finishing up
    if (operation.cancelled) return;
    if (error == null) {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Archive extracted successfully', onComplete: onComplete, native: true);
    } else {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Extraction failed: $error', isError: true, onComplete: onComplete, native: true);
    }
  }

  /// Hidden operations counted in the background service (keeps the app alive).
  final Set<BackgroundOperation> _working = {};

  void _holdWork(BackgroundOperation operation) {
    if (_working.add(operation)) ProgressNotifications.beginWork();
  }

  void _releaseWork(BackgroundOperation operation) {
    if (_working.remove(operation)) ProgressNotifications.endWork();
  }

  /// Cancel in the progress dialog: the job on screen (one hidden earlier keeps going).
  void cancelOperation() {
    final current = activeOperation.value;
    if (current != null) _cancel(current);
  }

  void _cancel(BackgroundOperation operation) {
    if (operation.cancelled) return;
    operation.cancelled = true;
    final cancelled = operation.onCancelled;
    operation.onCancelled = null;
    if (cancelled != null) {
      // After the worker has stopped writing into its folder
      Future.delayed(const Duration(seconds: 3), () {
        try {
          cancelled();
        } catch (_) {}
      });
    }
    _running.remove(operation);
    OperationsTracker.instance.remove(operation.entry);
    _releaseWork(operation);
    final nativeId = operation.nativeId;
    if (nativeId != null) {
      NativeArchiveService.cancel(nativeId);
    } else if (operation.isolate != null || operation.port != null) {
      // immediate: the work runs synchronously, so a beforeNextEvent kill only
      // landed after the archive was written (and the sources deleted)
      operation.isolate?.kill(priority: Isolate.immediate);
      operation.isolate = null;
      operation.port?.close();
      operation.port = null;
    }
    _deleteTemp(operation);
    _cancelNotification(operation);
    if (identical(activeOperation.value, operation)) activeOperation.value = null;
    operation.releaseSlot?.call(); // the next queued job may start
  }

  /// Removes [operation]'s temporary file (now, and once more in case the
  /// killed worker was still writing it).
  void _deleteTemp(BackgroundOperation operation) {
    final path = operation.tempPath;
    if (path == null) return;
    operation.tempPath = null;
    void delete() {
      try {
        File(path).deleteSync();
      } catch (_) {}
    }

    delete();
    Future.delayed(const Duration(seconds: 2), delete);
  }

  void runInBackground() async {
    final operation = activeOperation.value;
    if (operation == null) return;

    // Hidden from now on: the job can end while the permission prompt is up
    operation.isRunningInBackground = true;
    _holdWork(operation);
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    activeOperation.notifyListeners();
    final status = await Permission.notification.request();
    // (Over meanwhile: a progress notification now would never be cleared)
    if (status.isGranted && identical(activeOperation.value, operation) && _running.contains(operation)) {
      _updateNotification(operation, force: true);
    }
  }

  Future<void> _updateNotification(BackgroundOperation operation, {bool force = false}) async {
    if (!Platform.isAndroid) return;
    if (!_running.contains(operation)) return; // over: the result is shown instead
    final progressInt = (operation.progress * 100).toInt();
    final now = DateTime.now();
    if (!force &&
        (progressInt == operation.notifiedPct ||
            now.difference(operation.notifiedAt) < const Duration(milliseconds: 500))) {
      return;
    }
    operation.notifiedPct = progressInt;
    operation.notifiedAt = now;
    try {
      await _channel.invokeMethod('showProgressNotification', {
        'id': operation.id.hashCode,
        'title': operation.title,
        'message': '${operation.archiveName} ($progressInt%)',
        'progress': progressInt,
        'max': 100,
        'indeterminate': operation.progress <= 0.0,
      });
    } catch (e) {
      debugPrint('Error updating notification: $e');
    }
  }

  Future<void> _cancelNotification(BackgroundOperation operation) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('cancelNotification', {
        'id': operation.id.hashCode,
      });
    } catch (_) {}
  }

  /// [onComplete] runs last, after the progress dialog has closed (network
  /// folders upload the result from there).
  /// [native]: a RAR / 7z run, which has no isolate, so a zip job started
  /// meanwhile keeps its own.
  void _onOperationComplete(BuildContext context, BackgroundOperation operation, String message, {bool isError = false, Future<void> Function(bool success, bool hidden)? onComplete, bool native = false}) async {
    // (Whatever fails below: the background service must be let go)
    // Done: onComplete takes care of its files, not a late Cancel
    operation.onCancelled = null;
    try {
      // Its own worker only (another job's is untouched)
      operation.port?.close();
      operation.port = null;
      operation.isolate = null;
      _deleteTemp(operation);
      _running.remove(operation);
      OperationsTracker.instance.remove(operation.entry);
      // The work is done: the next queued archive job can start (this one's
      // follow-up upload doesn't hold it up)
      operation.releaseSlot?.call();

      // (The notification, list refresh and toast must not keep onComplete
      // from running: it uploads the result and deletes the temporary files)
      try {
        if (operation.isRunningInBackground) {
          if (Platform.isAndroid) {
            final id = operation.id.hashCode;
            // Right after a progress update Android may drop this one: wait a bit
            final since = DateTime.now().difference(operation.notifiedAt);
            if (since < const Duration(seconds: 1)) await Future.delayed(const Duration(seconds: 1) - since);
            // (A failure here mustn't skip the rest: the dialog, the upload)
            try {
              await _channel.invokeMethod('showProgressNotification', {
                'id': id,
                'title': isError ? 'Operation Failed' : 'Successful',
                'message': isError ? 'Compression/extraction failed.' : '${operation.archiveName} processed successfully.',
                // (progress == max: not ongoing, no Cancel; 0 of 0: no bar either)
                'progress': isError ? 0 : 100,
                'max': isError ? 0 : 100,
                'indeterminate': false,
              });
            } catch (_) {}
            // A failure stays until dismissed: nothing else may tell about it
            // (the toast is missed while the app is in the background)
            if (!isError) {
              Future.delayed(const Duration(seconds: 5), () {
                _channel.invokeMethod('cancelNotification', {'id': id}).catchError((_) => null);
              });
            }
          }
        }

        // The screen that started this may be gone ("Run in background", then left):
        // finish the bookkeeping anyway, just skip the UI bits
        if (context.mounted) {
          try {
            final provider = Provider.of<FileManagerProvider>(context, listen: false);
            await provider.loadDirectory(provider.currentPath, showLoading: false);
          } catch (_) {}
        }

        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              // White: the default dark-mode toast text is dark
              content: Text(message, style: const TextStyle(color: Colors.white)),
              backgroundColor: isError ? Colors.redAccent : Colors.green,
            ),
          );
        }
      } catch (_) {}

      // Not a newer operation that took over the dialog
      if (activeOperation.value == operation) activeOperation.value = null;

      if (onComplete != null) {
        // Wait until the progress dialog is really gone (it pops the top route), so
        // a dialog opened by onComplete isn't the one that gets popped.
        await operation.dialogClosed.timeout(const Duration(seconds: 2), onTimeout: () {});
        // (Its hidden upload holds the service itself before this lets go)
        await onComplete(!isError, operation.isRunningInBackground);
      }
    } finally {
      _releaseWork(operation);
    }
  }

  /// Archive name for one item with "Separate archives": "photos" for a folder,
  /// "report" for report.pdf.
  static String separateArchiveName(String path) => archiveBaseName(path);

  /// One archive per source, or all in [destinationPath]. Separate names that
  /// would clash ("a" folder and "a.txt") get " (2)", " (3)", ...
  static List<(List<String>, String)> compressJobs(List<String> sources, String destinationPath, String ext, bool separate) {
    // Never onto an existing file: it may be one of the sources (backup.zip
    // compressed to backup.zip), which "Delete source" would then delete
    final used = <String>{};
    String free(String dir, String base) {
      var name = '$base.$ext';
      // (Split archives are name.ext.001, .002, ...: those mustn't exist either)
      bool taken(String n) =>
          used.contains(n.toLowerCase()) ||
          FileSystemEntity.typeSync(p.join(dir, n), followLinks: false) != FileSystemEntityType.notFound ||
          FileSystemEntity.typeSync(p.join(dir, '$n.001'), followLinks: false) != FileSystemEntityType.notFound;
      for (var i = 2; taken(name); i++) {
        name = '$base ($i).$ext';
      }
      used.add(name.toLowerCase());
      return p.join(dir, name);
    }

    final dir = p.dirname(destinationPath);
    if (!separate || sources.length < 2) {
      final name = p.basename(destinationPath);
      final base = name.toLowerCase().endsWith('.${ext.toLowerCase()}') ? name.substring(0, name.length - ext.length - 1) : name;
      return [(sources, free(dir, base))];
    }
    return [for (final s in sources) ([s], free(dir, separateArchiveName(s)))];
  }

  static void _extractIsolateTask(Map<String, dynamic> args) async {
    final sendPort = args['sendPort'] as SendPort;
    final archivePath = args['archivePath'] as String;
    final destinationDir = args['destinationDir'] as String;
    final password = args['password'] as String?;

    try {
      sendPort.send({'status': 'progress', 'progress': 0.0, 'currentFile': 'Reading archive...'});

      final file = File(archivePath);
      if (!file.existsSync()) {
        sendPort.send({'status': 'error', 'error': 'Archive file not found'});
        return;
      }
      final lowerPath = archivePath.toLowerCase();

      // stream zip files to avoid OOM
      if (lowerPath.endsWith('.zip') || lowerPath.contains('.zip.')) {
        sendPort.send({'status': 'progress', 'progress': 0.1, 'currentFile': 'Opening zip...'});
        final inputStream = InputFileStream(archivePath);
        final archive = ArchiveService.decodeZip((d, pw) => d.decodeBuffer(inputStream..reset(), password: pw), password);
        final totalFiles = archive.length;
        
        for (int i = 0; i < totalFiles; i++) {
          final fileEntry = archive[i];
          final progress = 0.2 + (i / totalFiles) * 0.8;
          sendPort.send({
            'status': 'progress',
            'progress': progress,
            'currentFile': fileEntry.name,
          });

          final filename = fileEntry.name;
          final destPath = p.join(destinationDir, filename);
          if (fileEntry.isFile) {
            final outputStream = OutputFileStream(destPath);
            fileEntry.writeContent(outputStream);
            outputStream.closeSync();
          } else {
            Directory(destPath).createSync(recursive: true);
          }
        }
        inputStream.closeSync();
        sendPort.send({'status': 'completed'});
        return;
      }

      // stream tar.gz files
      if (lowerPath.endsWith('.tar.gz') || lowerPath.endsWith('.tgz')) {
        sendPort.send({'status': 'progress', 'progress': 0.1, 'currentFile': 'Decompressing gzip...'});
        final tempTarFile = File(args['tempTar'] as String);
        try {
          final inputStream = InputFileStream(archivePath);
          final outputStream = OutputFileStream(tempTarFile.path);
          GZipDecoder().decodeStream(inputStream, outputStream);
          inputStream.closeSync();
          outputStream.closeSync();

          sendPort.send({'status': 'progress', 'progress': 0.3, 'currentFile': 'Extracting tar...'});
          final tarInputStream = InputFileStream(tempTarFile.path);
          final archive = TarDecoder().decodeBuffer(tarInputStream);
          final totalFiles = archive.length;
        
          for (int i = 0; i < totalFiles; i++) {
            final fileEntry = archive[i];
            final progress = 0.3 + (i / totalFiles) * 0.7;
            sendPort.send({
              'status': 'progress',
              'progress': progress,
              'currentFile': fileEntry.name,
            });

            final filename = fileEntry.name;
            final destPath = p.join(destinationDir, filename);
            if (fileEntry.isFile) {
              final outputStream = OutputFileStream(destPath);
              fileEntry.writeContent(outputStream);
              outputStream.closeSync();
            } else {
              Directory(destPath).createSync(recursive: true);
            }
          }
          tarInputStream.closeSync();
        } finally {
          // (Also on an error; after Cancel the main isolate deletes it)
          try {
            tempTarFile.deleteSync();
          } catch (_) {}
        }
        sendPort.send({'status': 'completed'});
        return;
      }

      // stream tar files
      if (lowerPath.endsWith('.tar')) {
        sendPort.send({'status': 'progress', 'progress': 0.1, 'currentFile': 'Opening tar...'});
        final inputStream = InputFileStream(archivePath);
        final archive = TarDecoder().decodeBuffer(inputStream);
        final totalFiles = archive.length;
        
        for (int i = 0; i < totalFiles; i++) {
          final fileEntry = archive[i];
          final progress = 0.2 + (i / totalFiles) * 0.8;
          sendPort.send({
            'status': 'progress',
            'progress': progress,
            'currentFile': fileEntry.name,
          });

          final filename = fileEntry.name;
          final destPath = p.join(destinationDir, filename);
          if (fileEntry.isFile) {
            final outputStream = OutputFileStream(destPath);
            fileEntry.writeContent(outputStream);
            outputStream.closeSync();
          } else {
            Directory(destPath).createSync(recursive: true);
          }
        }
        inputStream.closeSync();
        sendPort.send({'status': 'completed'});
        return;
      }

      final bytes = file.readAsBytesSync();
      late Archive archive;
      sendPort.send({'status': 'progress', 'progress': 0.1, 'currentFile': 'Decompressing archive...'});

      if (lowerPath.endsWith('.tar.bz2') || lowerPath.endsWith('.tbz2')) {
        final tarBytes = BZip2Decoder().decodeBytes(bytes);
        archive = TarDecoder().decodeBytes(tarBytes);
      } else if (lowerPath.endsWith('.tar.lz4') || lowerPath.endsWith('.tlz4')) {
        final tarBytes = lz4FrameDecode(bytes);
        archive = TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
      } else if (lowerPath.endsWith('.tar.zst') || lowerPath.endsWith('.tzst')) {
        final tarBytes = const ZstdDecoder().decodeBytes(bytes);
        archive = TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
      } else if (lowerPath.endsWith('.gz')) {
        final decodedBytes = GZipDecoder().decodeBytes(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(decodedBytes);
        sendPort.send({'status': 'completed'});
        return;
      } else if (lowerPath.endsWith('.bz2')) {
        final decodedBytes = BZip2Decoder().decodeBytes(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(decodedBytes);
        sendPort.send({'status': 'completed'});
        return;
      } else if (lowerPath.endsWith('.lz4')) {
        final decodedBytes = lz4FrameDecode(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(Uint8List.fromList(decodedBytes));
        sendPort.send({'status': 'completed'});
        return;
      } else if (lowerPath.endsWith('.zst') || lowerPath.endsWith('.zstd')) {
        final decodedBytes = const ZstdDecoder().decodeBytes(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(Uint8List.fromList(decodedBytes));
        sendPort.send({'status': 'completed'});
        return;
      } else {
        // try streaming zip for unknown extension to avoid OOM
        sendPort.send({'status': 'progress', 'progress': 0.1, 'currentFile': 'Opening archive...'});
        final inputStream = InputFileStream(archivePath);
        try {
          final zipArchive = ArchiveService.decodeZip((d, pw) => d.decodeBuffer(inputStream..reset(), password: pw), password);
          final totalFiles = zipArchive.length;
          
          for (int i = 0; i < totalFiles; i++) {
            final fileEntry = zipArchive[i];
            final progress = 0.2 + (i / totalFiles) * 0.8;
            sendPort.send({
              'status': 'progress',
              'progress': progress,
              'currentFile': fileEntry.name,
            });

            final filename = fileEntry.name;
            final destPath = p.join(destinationDir, filename);
            if (fileEntry.isFile) {
              final outputStream = OutputFileStream(destPath);
              fileEntry.writeContent(outputStream);
              outputStream.closeSync();
            } else {
              Directory(destPath).createSync(recursive: true);
            }
          }
          inputStream.closeSync();
          sendPort.send({'status': 'completed'});
          return;
        } catch (_) {
          inputStream.closeSync();
          archive = ArchiveService.decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), password);
        }
      }

      sendPort.send({'status': 'progress', 'progress': 0.3, 'currentFile': 'Extracting files...'});

      final totalFiles = archive.length;
      for (int i = 0; i < totalFiles; i++) {
        final fileEntry = archive[i];
        final progress = 0.3 + (i / totalFiles) * 0.7;
        sendPort.send({
          'status': 'progress',
          'progress': progress,
          'currentFile': fileEntry.name,
        });

        final filename = fileEntry.name;
        if (fileEntry.isFile) {
          final data = fileEntry.content as List<int>;
          final destFile = File(p.join(destinationDir, filename));
          destFile.createSync(recursive: true);
          destFile.writeAsBytesSync(data);
        } else {
          Directory(p.join(destinationDir, filename)).createSync(recursive: true);
        }
      }

      sendPort.send({
        'status': 'progress',
        'progress': 1.0,
        'currentFile': 'Archive extracted successfully',
      });
      await Future.delayed(const Duration(milliseconds: 300));
      sendPort.send({'status': 'completed'});
    } catch (e) {
      sendPort.send({'status': 'error', 'error': e.toString()});
    }
  }
}
