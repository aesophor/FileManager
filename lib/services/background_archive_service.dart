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

  /// RAR / 7z: the native operation to cancel (see NativeArchiveService)
  String? nativeId;
  bool cancelled = false;

  /// ZIP / TAR: archives this run writes that didn't exist before it, removed
  /// (with their split parts) if it's cancelled
  List<String> newOutputs = const [];

  /// ZIP / TAR: this job's own worker and its messages (a job started later
  /// must not take them over)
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

class _FileEntry {
  final String fullPath;
  final String relPath;
  _FileEntry(this.fullPath, this.relPath);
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
    );

    activeOperation.value = operation;
    _running.add(operation);
    _track(context, operation, OperationKind.compress, listFor ?? [...sourcePaths, destinationPath],
        listDest ?? p.dirname(destinationPath));

    // Show progress dialog
    operation.dialogClosed = BackgroundOperationProgressDialog.show(context, this);

    // Another archive job still running: this one starts when it's over
    if (!await _waitTurn(operation)) return;
    operation.entry?.started.value = true;

    // Every format natively (libarchive streams from disk: any size, fast, real
    // progress); the Dart encoder below kept the whole archive in memory
    if (NativeArchiveService.canCreate(format)) {
      return _compressNative(context, operation, sourcePaths, destinationPath, format, level, password, deleteSource,
          splitSizeMB, separateArchives, onComplete);
    }

    final port = ReceivePort();
    operation.port = port;
    operation.newOutputs = [
      for (final (_, dest) in compressJobs(sourcePaths, destinationPath, format, separateArchives))
        if (!File(dest).existsSync()) dest,
    ];

    try {
      operation.isolate = await Isolate.spawn(
      _compressIsolateTask,
      {
        'sendPort': port.sendPort,
        'sourcePaths': sourcePaths,
        'destinationPath': destinationPath,
        'format': format,
        'level': level,
        'deleteSource': deleteSource,
        'password': password,
        'splitSizeMB': splitSizeMB,
        'separateArchives': separateArchives,
      },
    );
    } catch (e) {
      // ignore: use_build_context_synchronously (checks context.mounted itself)
      _onOperationComplete(context, operation, 'Compression failed: $e', isError: true, onComplete: onComplete);
      return;
    }
    // Cancelled while the worker was starting
    if (operation.cancelled) {
      operation.isolate?.kill(priority: Isolate.immediate);
      port.close();
      _deletePartialOutputs(operation); // it may have begun writing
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
          _onOperationComplete(context, operation, 'Archive created successfully', onComplete: onComplete);
        } else if (status == 'error') {
          final error = message['error'] as String;
          _onOperationComplete(context, operation, 'Compression failed: $error', isError: true, onComplete: onComplete);
        }
      }
    });
  }

  Future<void> startExtraction({
    required BuildContext context,
    required String archivePath,
    required String destinationDir,
    String? password,
    Future<void> Function(bool success, bool hidden)? onComplete,
    List<String>? listFor,
    String? listDest,
  }) async {
    final archiveName = p.basename(archivePath);
    final operation = BackgroundOperation(
      id: 'extract_${DateTime.now().millisecondsSinceEpoch}',
      title: 'Extracting Archive',
      archiveName: archiveName,
      isCompression: false,
    );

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

    try {
      operation.isolate = await Isolate.spawn(
        _extractIsolateTask,
        {
          'sendPort': port.sendPort,
          'archivePath': archivePath,
          'destinationDir': destinationDir,
          'password': password,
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

  /// 7z: libarchive writes it natively (no isolate); progress comes over the channel.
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
    try {
      for (var k = 0; k < jobs.length; k++) {
        if (operation.cancelled) return;
        final (sources, dest) = jobs[k];
        final opId = NativeArchiveService.newOperationId();
        operation.nativeId = opId;
        await NativeArchiveService.create(
          sources,
          dest,
          format: format,
          level: level,
          password: password,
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
      }
      // Only once every archive is complete
      if (deleteSource && !operation.cancelled) {
        for (final path in sourcePaths) {
          final type = FileSystemEntity.typeSync(path);
          if (type == FileSystemEntityType.directory) {
            await Directory(path).delete(recursive: true);
          } else if (type == FileSystemEntityType.file) {
            await File(path).delete();
          }
        }
      }
    } on ArchiveCancelledException {
      _cancel(operation); // (already done by Cancel: makes sure the queue moves on)
      return;
    } catch (e) {
      error = e.toString();
    } finally {
      operation.nativeId = null;
    }
    if (operation.cancelled) return;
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
      _deletePartialOutputs(operation);
    }
    _cancelNotification(operation);
    if (identical(activeOperation.value, operation)) activeOperation.value = null;
    operation.releaseSlot?.call(); // the next queued job may start
  }

  /// Removes what a cancelled ZIP / TAR run may have half written.
  static void _deletePartialOutputs(BackgroundOperation operation) {
    for (final dest in operation.newOutputs) {
      try {
        final file = File(dest);
        if (file.existsSync()) file.deleteSync();
        for (var n = 1;; n++) {
          final part = File('$dest.${n.toString().padLeft(3, '0')}');
          if (!part.existsSync()) break;
          part.deleteSync();
        }
      } catch (_) {}
    }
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
      _updateNotification(operation);
    }
  }

  Future<void> _updateNotification(BackgroundOperation operation) async {
    if (!Platform.isAndroid) return;
    try {
      final progressInt = (operation.progress * 100).toInt();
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
    try {
      // Its own worker only (another job's is untouched)
      operation.port?.close();
      operation.port = null;
      operation.isolate = null;
      _running.remove(operation);
      OperationsTracker.instance.remove(operation.entry);
      // The work is done: the next queued archive job can start (this one's
      // follow-up upload doesn't hold it up)
      operation.releaseSlot?.call();

      if (operation.isRunningInBackground) {
        if (Platform.isAndroid) {
          final id = operation.id.hashCode;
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
    if (!separate || sources.length < 2) return [(sources, destinationPath)];
    final used = <String>{};
    return [
      for (final s in sources)
        () {
          final base = separateArchiveName(s);
          var name = '$base.$ext';
          for (var i = 2; used.contains(name.toLowerCase()); i++) {
            name = '$base ($i).$ext';
          }
          used.add(name.toLowerCase());
          return ([s], p.join(p.dirname(destinationPath), name));
        }(),
    ];
  }

  @visibleForTesting
  static void compressIsolateTaskForTest(Map<String, dynamic> args) => _compressIsolateTask(args);

  static void _compressIsolateTask(Map<String, dynamic> args) async {
    final sendPort = args['sendPort'] as SendPort;
    final sourcePaths = args['sourcePaths'] as List<String>;
    final destinationPath = args['destinationPath'] as String;
    final format = args['format'] as String;
    final level = args['level'] as int;
    final deleteSource = args['deleteSource'] as bool;
    final password = args['password'] as String?;
    final splitSizeMB = args['splitSizeMB'] as int?;
    final separate = args['separateArchives'] as bool? ?? false;

    try {
      // One archive, or one per item next to the chosen destination
      final jobs = compressJobs(sourcePaths, destinationPath, format, separate);
      for (var k = 0; k < jobs.length; k++) {
        final (sources, dest) = jobs[k];
        _compressOne(sendPort, sources, dest, format, level, password, splitSizeMB, k / jobs.length, 1 / jobs.length);
      }

      // Only once every archive is complete
      if (deleteSource) {
        for (final path in sourcePaths) {
          final type = FileSystemEntity.typeSync(path);
          if (type == FileSystemEntityType.directory) {
            Directory(path).deleteSync(recursive: true);
          } else if (type == FileSystemEntityType.file) {
            File(path).deleteSync();
          }
        }
      }

      sendPort.send({
        'status': 'progress',
        'progress': 1.0,
        'currentFile': jobs.length > 1 ? '${jobs.length} archives created' : 'Archive created successfully',
      });
      await Future.delayed(const Duration(milliseconds: 300));

      sendPort.send({'status': 'completed'});
    } catch (e) {
      sendPort.send({'status': 'error', 'error': e.toString()});
    }
  }

  /// Writes one archive; progress goes from [base] to [base] + [span].
  /// [password]: ZIP only (WinZip AES). [splitSizeMB]: a bigger archive is cut
  /// into dest.001, dest.002, ...
  static void _compressOne(
    SendPort sendPort,
    List<String> sourcePaths,
    String destinationPath,
    String format,
    int level,
    String? password,
    int? splitSizeMB,
    double base,
    double span,
  ) {
    void progress(double f, String file) => sendPort.send({'status': 'progress', 'progress': base + f * span, 'currentFile': file});

    progress(0, 'Scanning files...');

    final allFiles = <_FileEntry>[];
    // Folder entries too, so empty folders survive (only empty folders used
    // to fail with "No files found")
    final allDirs = <String>[];
    for (final path in sourcePaths) {
      final entityType = FileSystemEntity.typeSync(path);
      if (entityType == FileSystemEntityType.file) {
        allFiles.add(_FileEntry(path, p.basename(path)));
      } else if (entityType == FileSystemEntityType.directory) {
        final dir = Directory(path);
        if (dir.existsSync()) {
          allDirs.add(p.basename(path));
          final list = dir.listSync(recursive: true);
          for (final sub in list) {
            if (sub is Directory) {
              allDirs.add(p.relative(sub.path, from: p.dirname(path)));
            } else if (sub is File) {
              final relPath = p.relative(sub.path, from: p.dirname(path));
              allFiles.add(_FileEntry(sub.path, relPath));
            }
          }
        }
      }
    }

    if (allFiles.isEmpty && allDirs.isEmpty) {
      throw 'Nothing to compress in ${sourcePaths.map(p.basename).join(', ')}';
    }

    final archive = Archive();
    for (final dir in allDirs) {
      archive.addFile(ArchiveFile('$dir/', 0, <int>[])
        ..isFile = false
        ..compress = false);
    }
    for (int i = 0; i < allFiles.length; i++) {
      final entry = allFiles[i];
      progress((i / allFiles.length) * 0.4, entry.relPath);
      final bytes = File(entry.fullPath).readAsBytesSync();
      archive.addFile(ArchiveFile(entry.relPath, bytes.length, bytes));
    }

    progress(0.5, 'Encoding archive structure...');

    final zipPassword = (password != null && password.isNotEmpty) ? password : null;
    List<int>? encodedBytes;
    if (format == 'zip') {
      encodedBytes = ZipEncoder(password: zipPassword).encode(archive, level: level);
    } else if (format == 'tar') {
      encodedBytes = TarEncoder().encode(archive);
    } else if (format == 'tar.gz') {
      final tarBytes = TarEncoder().encode(archive);
      progress(0.7, 'Applying GZIP compression...');
      encodedBytes = GZipEncoder().encode(tarBytes);
    } else if (format == 'tar.bz2') {
      final tarBytes = TarEncoder().encode(archive);
      progress(0.7, 'Applying BZIP2 compression...');
      encodedBytes = BZip2Encoder().encode(tarBytes);
    } else if (format == 'tar.lz4') {
      final tarBytes = TarEncoder().encode(archive);
      progress(0.7, 'Applying LZ4 compression...');
      encodedBytes = lz4FrameEncode(Uint8List.fromList(tarBytes));
    } else if (format == 'tar.zst') {
      final tarBytes = TarEncoder().encode(archive);
      progress(0.7, 'Applying ZSTD compression...');
      encodedBytes = const ZstdEncoder().encodeBytes(Uint8List.fromList(tarBytes));
    }

    if (encodedBytes == null) throw 'Unsupported format';

    progress(0.9, 'Saving archive to disk...');
    ArchiveService.writeMaybeSplit(destinationPath, encodedBytes, splitSizeMB);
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
        final archive = ZipDecoder().decodeBuffer(inputStream, password: password != null && password.isNotEmpty ? password : null);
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
        final tempTarFile = File(p.join(Directory.systemTemp.path, 'temp_${DateTime.now().millisecondsSinceEpoch}.tar'));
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
        try {
          tempTarFile.deleteSync();
        } catch (_) {}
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
          final zipArchive = ZipDecoder().decodeBuffer(inputStream, password: password != null && password.isNotEmpty ? password : null);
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
          archive = ZipDecoder().decodeBytes(bytes, password: password != null && password.isNotEmpty ? password : null);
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
