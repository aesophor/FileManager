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
        cancelOperation();
      }
    });
  }

  static const _channel = MethodChannel('dev.aesophor.filemanager/notifications');

  final ValueNotifier<BackgroundOperation?> activeOperation = ValueNotifier(null);

  Isolate? _activeIsolate;
  /// Completes when the progress dialog of the running operation has closed.
  Future<void> _dialogClosed = Future<void>.value();
  ReceivePort? _receivePort;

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
    Future<void> Function(bool success)? onComplete,
  }) async {
    final archiveName = p.basename(destinationPath);
    final operation = BackgroundOperation(
      id: 'compress_${DateTime.now().millisecondsSinceEpoch}',
      title: 'Compressing Files',
      archiveName: archiveName,
      isCompression: true,
    );

    activeOperation.value = operation;

    // Show progress dialog
    _dialogClosed = BackgroundOperationProgressDialog.show(context, this);

    if (format == '7z') {
      return _compressNative(context, operation, sourcePaths, destinationPath, level, deleteSource, splitSizeMB, separateArchives, onComplete);
    }

    _receivePort = ReceivePort();
    operation.newOutputs = [
      for (final (_, dest) in compressJobs(sourcePaths, destinationPath, format, separateArchives))
        if (!File(dest).existsSync()) dest,
    ];

    _activeIsolate = await Isolate.spawn(
      _compressIsolateTask,
      {
        'sendPort': _receivePort!.sendPort,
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

    _receivePort!.listen((message) {
      if (message is Map<String, dynamic>) {
        final status = message['status'] as String;
        if (status == 'progress') {
          final progress = message['progress'] as double;
          final currentFile = message['currentFile'] as String;

          operation.progress = progress;
          operation.currentFile = currentFile;
          activeOperation.value = operation;
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          activeOperation.notifyListeners();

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
    Future<void> Function(bool success)? onComplete,
  }) async {
    final archiveName = p.basename(archivePath);
    final operation = BackgroundOperation(
      id: 'extract_${DateTime.now().millisecondsSinceEpoch}',
      title: 'Extracting Archive',
      archiveName: archiveName,
      isCompression: false,
    );

    activeOperation.value = operation;

    _dialogClosed = BackgroundOperationProgressDialog.show(context, this);

    if (NativeArchiveService.handles(archivePath)) {
      return _extractNative(context, operation, archivePath, destinationDir, onComplete);
    }

    _receivePort = ReceivePort();

    _activeIsolate = await Isolate.spawn(
      _extractIsolateTask,
      {
        'sendPort': _receivePort!.sendPort,
        'archivePath': archivePath,
        'destinationDir': destinationDir,
        'password': password,
      },
    );

    _receivePort!.listen((message) {
      if (message is Map<String, dynamic>) {
        final status = message['status'] as String;
        if (status == 'progress') {
          final progress = message['progress'] as double;
          final currentFile = message['currentFile'] as String;

          operation.progress = progress;
          operation.currentFile = currentFile;
          activeOperation.value = operation;
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          activeOperation.notifyListeners();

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
    int level,
    bool deleteSource,
    int? splitSizeMB,
    bool separateArchives,
    Future<void> Function(bool success)? onComplete,
  ) async {
    operation.currentFile = 'Scanning files...';
    // One archive, or one per item next to the chosen destination
    final jobs = compressJobs(sourcePaths, destinationPath, '7z', separateArchives);
    String? error;
    try {
      for (var k = 0; k < jobs.length; k++) {
        if (operation.cancelled) return;
        final (sources, dest) = jobs[k];
        final opId = NativeArchiveService.newOperationId();
        operation.nativeId = opId;
        await NativeArchiveService.create7z(
          sources,
          dest,
          level: level,
          splitSizeMB: splitSizeMB,
          operationId: opId,
          onProgress: (done, total, file) {
            if (operation.cancelled) return;
            final f = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
            operation.progress = (k + f) / jobs.length;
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
      return; // cancelOperation already cleaned up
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
    Future<void> Function(bool success)? onComplete,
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
      return; // cancelOperation already cleaned up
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

  void cancelOperation() {
    // Only the operation on screen: a RAR running in the background isn't touched
    final current = activeOperation.value;
    if (current != null) {
      current.cancelled = true;
      final nativeId = current.nativeId;
      if (nativeId != null) {
        NativeArchiveService.cancel(nativeId);
        _cancelNotification(current);
        activeOperation.value = null;
        return;
      }
    }
    // immediate: the work runs synchronously, so a beforeNextEvent kill only
    // landed after the archive was written (and the sources deleted)
    _activeIsolate?.kill(priority: Isolate.immediate);
    _activeIsolate = null;
    _receivePort?.close();
    _receivePort = null;

    final operation = activeOperation.value;
    if (operation != null) {
      _deletePartialOutputs(operation);
      _cancelNotification(operation);
      activeOperation.value = null;
    }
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

    final status = await Permission.notification.request();
    if (status.isGranted) {
      operation.isRunningInBackground = true;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      activeOperation.notifyListeners();
      _updateNotification(operation);
    } else {
      operation.isRunningInBackground = true;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      activeOperation.notifyListeners();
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
  void _onOperationComplete(BuildContext context, BackgroundOperation operation, String message, {bool isError = false, Future<void> Function(bool success)? onComplete, bool native = false}) async {
    if (!native) {
      _activeIsolate = null;
      _receivePort?.close();
      _receivePort = null;
    }

    if (operation.isRunningInBackground) {
      if (Platform.isAndroid) {
        final id = operation.id.hashCode;
        await _channel.invokeMethod('showProgressNotification', {
          'id': id,
          'title': isError ? 'Operation Failed' : 'Successful',
          'message': isError ? 'Compression/extraction failed.' : '${operation.archiveName} processed successfully.',
          'progress': 100,
          'max': 100,
          'indeterminate': false,
        });
        Future.delayed(const Duration(seconds: 5), () {
          _channel.invokeMethod('cancelNotification', {'id': id});
        });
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
      await _dialogClosed.timeout(const Duration(seconds: 2), onTimeout: () {});
      await onComplete(!isError);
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
