import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:archive/archive_io.dart';
import 'package:dart_lz4/dart_lz4.dart';
import 'package:just_zstd/just_zstd.dart';

import 'background_archive_service.dart';
import 'native_archive_service.dart';

class ArchiveService {
  /// Creates an archive, or one per source ([separateArchives]), in
  /// [destinationDir], natively with libarchive (see [NativeArchiveService.create]).
  /// The sources are deleted ([deleteSource]) only once every archive is written.
  static Future<void> createArchive({
    required List<String> sourcePaths,
    required String destinationDir,
    required String archiveName,
    required String format, // see NativeArchiveService.createFormats
    required int compressionLevel, // 0 (None), 3 (Fast), 6 (Standard), 9 (Maximum)
    String? password, // ZIP only
    int? splitSizeMB,
    required bool deleteSource,
    required bool separateArchives,
  }) async {
    // Never delete a folder the archive is being written into
    if (deleteSource && sourcePaths.any((s) => s == destinationDir || p.isWithin(s, destinationDir))) {
      throw StateError("Can't delete the source: the archive would be saved inside it");
    }
    if (!NativeArchiveService.canCreate(format)) throw UnsupportedError('Unsupported format $format');
    // Same names as the Compress dialog's job (clashing ones made unique)
    final jobs = BackgroundArchiveService.compressJobs(
        sourcePaths, p.join(destinationDir, '$archiveName.$format'), format, separateArchives);
    for (final (sources, dest) in jobs) {
      await NativeArchiveService.create(sources, dest,
          format: format, level: compressionLevel, password: format == 'zip' ? password : null, splitSizeMB: splitSizeMB);
    }
    if (deleteSource) {
      for (final path in sourcePaths) {
        await _deleteEntity(path);
      }
    }
  }

  /// Opens a ZIP with [password]: [decode] gets the decoder and the password to
  /// hand it. Passwords are UTF-8 bytes in the ZIPs libarchive writes for us
  /// (and in 7-Zip's, WinZip's, ...), while the archive package takes one byte
  /// per UTF-16 unit, which is also how the ZIPs older versions of this app
  /// wrote were encrypted. So a non-ASCII password is tried as UTF-8 first,
  /// then the old way ([decode] may run twice: a stream has to be reset).
  static Archive decodeZip(Archive Function(ZipDecoder decoder, String? password) decode, String? password) {
    if (password == null || password.isEmpty) return decode(ZipDecoder(), null);
    final asUtf8 = String.fromCharCodes(utf8.encode(password));
    if (asUtf8 == password) return decode(ZipDecoder(), password);
    final decoder = ZipDecoder();
    final archive = decode(decoder, asUtf8);
    // The password is only checked when an entry is unpacked: try the smallest
    // encrypted one
    ZipFileHeader? probe;
    for (final h in decoder.directory.fileHeaders) {
      if ((h.generalPurposeBitFlag & 1) == 0 || (h.uncompressedSize ?? 0) <= 0) continue;
      if (probe == null || h.uncompressedSize! < probe.uncompressedSize!) probe = h;
    }
    if (probe == null) return archive;
    try {
      archive.findFile(probe.filename)?.content;
      return archive;
    } catch (_) {
      return decode(ZipDecoder(), password);
    }
  }

  /// Extracts an archive to the specified destination directory.
  static Future<void> extractArchive({
    required String archivePath,
    required String destinationDir,
    String? password,
  }) async {
    return compute(_decodeArchiveTask, {
      'archivePath': archivePath,
      'destinationDir': destinationDir,
      'password': password,
    });
  }

  static void _decodeArchiveTask(Map<String, dynamic> args) {
    String archivePath = args['archivePath'] as String;
    final destinationDir = args['destinationDir'] as String;
    final password = args['password'] as String?;

    File? tempCombinedFile;

    try {
      // Check for multi-volume archive (.001)
      if (archivePath.endsWith('.001')) {
        final baseName = archivePath.substring(0, archivePath.length - 4);
        final tempDir = Directory.systemTemp.createTempSync('extract_part');
        tempCombinedFile = File(p.join(tempDir.path, 'combined_archive'));
        final raf = tempCombinedFile.openSync(mode: FileMode.write);
        int partNum = 1;
        while (true) {
          final partExt = partNum.toString().padLeft(3, '0');
          final partFile = File('$baseName.$partExt');
          if (!partFile.existsSync()) break;
          raf.writeFromSync(partFile.readAsBytesSync());
          partNum++;
        }
        raf.closeSync();
        archivePath = tempCombinedFile.path;
      }

      final file = File(archivePath);
      final lowerPath = archivePath.toLowerCase();

      // stream zip files to avoid OOM
      if (lowerPath.endsWith('.zip') || lowerPath.contains('.zip.')) {
        final inputStream = InputFileStream(archivePath);
        final archive = decodeZip((d, pw) => d.decodeBuffer(inputStream..reset(), password: pw), password);
        
        for (final fileEntry in archive.files) {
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
        return;
      }

      // stream tar.gz files
      if (lowerPath.endsWith('.tar.gz') || lowerPath.endsWith('.tgz')) {
        final tempTarFile = File(p.join(Directory.systemTemp.path, 'temp_${DateTime.now().millisecondsSinceEpoch}.tar'));
        final inputStream = InputFileStream(archivePath);
        final outputStream = OutputFileStream(tempTarFile.path);
        GZipDecoder().decodeStream(inputStream, outputStream);
        inputStream.closeSync();
        outputStream.closeSync();

        final tarInputStream = InputFileStream(tempTarFile.path);
        final archive = TarDecoder().decodeBuffer(tarInputStream);
        for (final fileEntry in archive.files) {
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
        return;
      }

      // stream tar files
      if (lowerPath.endsWith('.tar')) {
        final inputStream = InputFileStream(archivePath);
        final archive = TarDecoder().decodeBuffer(inputStream);
        for (final fileEntry in archive.files) {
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
        return;
      }

      final bytes = file.readAsBytesSync();
      late Archive archive;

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
        return;
      } else if (lowerPath.endsWith('.bz2')) {
        final decodedBytes = BZip2Decoder().decodeBytes(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(decodedBytes);
        return;
      } else if (lowerPath.endsWith('.lz4')) {
        final decodedBytes = lz4FrameDecode(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(Uint8List.fromList(decodedBytes));
        return;
      } else if (lowerPath.endsWith('.zst') || lowerPath.endsWith('.zstd')) {
        final decodedBytes = const ZstdDecoder().decodeBytes(bytes);
        final name = p.basenameWithoutExtension(archivePath);
        final destFile = File(p.join(destinationDir, name));
        destFile.createSync(recursive: true);
        destFile.writeAsBytesSync(Uint8List.fromList(decodedBytes));
        return;
      } else {
        // try streaming zip for unknown extension to avoid OOM
        final inputStream = InputFileStream(archivePath);
        try {
          final zipArchive = decodeZip((d, pw) => d.decodeBuffer(inputStream..reset(), password: pw), password);
          for (final fileEntry in zipArchive.files) {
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
          return;
        } catch (_) {
          inputStream.closeSync();
          archive = decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), password);
        }
      }

      for (final fileEntry in archive) {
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
    } finally {
      if (tempCombinedFile != null && tempCombinedFile.existsSync()) {
        try {
          tempCombinedFile.parent.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  static Future<void> _deleteEntity(String path) async {
    try {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.directory) {
        await Directory(path).delete(recursive: true);
      } else if (type == FileSystemEntityType.file) {
        await File(path).delete();
      }
    } catch (_) {}
  }

  static Future<Archive?> readArchive(String archivePath, {String? password}) async {
    return compute(_readArchiveTask, {'archivePath': archivePath, 'password': password});
  }

  static Archive? _readArchiveTask(Map<String, dynamic> args) {
    final archivePath = args['archivePath'] as String;
    final password = args['password'] as String?;

    try {
      final file = File(archivePath);
      if (!file.existsSync() || file.lengthSync() == 0) return Archive();
      final bytes = file.readAsBytesSync();
      final lowerPath = archivePath.toLowerCase();

      try {
        if (lowerPath.endsWith('.zip') || lowerPath.contains('.zip.')) {
          return decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), password);
        } else if (lowerPath.endsWith('.tar.gz') || lowerPath.endsWith('.tgz')) {
          final tarBytes = GZipDecoder().decodeBytes(bytes);
          return TarDecoder().decodeBytes(tarBytes);
        } else if (lowerPath.endsWith('.tar.bz2') || lowerPath.endsWith('.tbz2')) {
          final tarBytes = BZip2Decoder().decodeBytes(bytes);
          return TarDecoder().decodeBytes(tarBytes);
        } else if (lowerPath.endsWith('.tar.lz4') || lowerPath.endsWith('.tlz4')) {
          final tarBytes = lz4FrameDecode(bytes);
          return TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
        } else if (lowerPath.endsWith('.tar.zst') || lowerPath.endsWith('.tzst')) {
          final tarBytes = const ZstdDecoder().decodeBytes(bytes);
          return TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
        } else if (lowerPath.endsWith('.tar')) {
          return TarDecoder().decodeBytes(bytes);
        } else {
          return decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), password);
        }
      } catch (_) {
        return Archive();
      }
    } catch (e) {
      debugPrint('Error reading archive: $e');
      return Archive();
    }
  }

  static Future<bool> addFileToArchive({
    required String archivePath,
    required String filePathToAdd,
    required String internalPath,
  }) async {
    return compute(_addFileToArchiveTask, {
      'archivePath': archivePath,
      'filePathToAdd': filePathToAdd,
      'internalPath': internalPath,
    });
  }

  static bool _addFileToArchiveTask(Map<String, dynamic> args) {
    final archivePath = args['archivePath'] as String;
    final filePathToAdd = args['filePathToAdd'] as String;
    final internalPath = args['internalPath'] as String;

    try {
      final archiveFile = File(archivePath);
      final fileToAdd = File(filePathToAdd);
      if (!fileToAdd.existsSync()) return false;

      Archive archive = Archive();
      final lowerPath = archivePath.toLowerCase();
      bool isGz = false;
      bool isBz2 = false;
      bool isLz4 = false;
      bool isZst = false;

      if (archiveFile.existsSync() && archiveFile.lengthSync() > 0) {
        final bytes = archiveFile.readAsBytesSync();
        try {
          if (lowerPath.endsWith('.zip')) {
            archive = ZipDecoder().decodeBytes(bytes);
          } else if (lowerPath.endsWith('.tar.gz') || lowerPath.endsWith('.tgz')) {
            isGz = true;
            final tarBytes = GZipDecoder().decodeBytes(bytes);
            archive = TarDecoder().decodeBytes(tarBytes);
          } else if (lowerPath.endsWith('.tar.bz2') || lowerPath.endsWith('.tbz2')) {
            isBz2 = true;
            final tarBytes = BZip2Decoder().decodeBytes(bytes);
            archive = TarDecoder().decodeBytes(tarBytes);
          } else if (lowerPath.endsWith('.tar.lz4') || lowerPath.endsWith('.tlz4')) {
            isLz4 = true;
            final tarBytes = lz4FrameDecode(bytes);
            archive = TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
          } else if (lowerPath.endsWith('.tar.zst') || lowerPath.endsWith('.tzst')) {
            isZst = true;
            final tarBytes = const ZstdDecoder().decodeBytes(bytes);
            archive = TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
          } else if (lowerPath.endsWith('.tar')) {
            archive = TarDecoder().decodeBytes(bytes);
          } else {
            archive = ZipDecoder().decodeBytes(bytes);
          }
        } catch (_) {
          // Can't be read here: writing a new archive would replace all of it
          return false;
        }
        if (!_safeToRewrite(archive, bytes, lowerPath)) return false;
      }

      final newFileBytes = fileToAdd.readAsBytesSync();
      final nameInside = p.join(internalPath, p.basename(filePathToAdd)).replaceAll('\\', '/');
      archive.addFile(ArchiveFile(nameInside, newFileBytes.length, newFileBytes));

      List<int>? newArchiveBytes;
      if (lowerPath.endsWith('.tar')) {
        newArchiveBytes = TarEncoder().encode(archive);
      } else if (isGz) {
        final tarBytes = TarEncoder().encode(archive);
        newArchiveBytes = GZipEncoder().encode(tarBytes);
      } else if (isBz2) {
        final tarBytes = TarEncoder().encode(archive);
        newArchiveBytes = BZip2Encoder().encode(tarBytes);
      } else if (isLz4) {
        final tarBytes = TarEncoder().encode(archive);
        newArchiveBytes = lz4FrameEncode(Uint8List.fromList(tarBytes));
      } else if (isZst) {
        final tarBytes = TarEncoder().encode(archive);
        newArchiveBytes = const ZstdEncoder().encodeBytes(Uint8List.fromList(tarBytes));
      } else {
        newArchiveBytes = ZipEncoder().encode(archive);
      }

      if (newArchiveBytes != null) {
        _replaceFile(archiveFile, newArchiveBytes);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('Error adding to archive: $e');
      return false;
    }
  }

  /// Whether [archive] (decoded from [bytes]) can be written back whole: no
  /// password-protected ZIP entries (they'd be re-encoded without a password,
  /// or lost) and every entry readable (a damaged one would be dropped).
  static bool _safeToRewrite(Archive archive, List<int> bytes, String lowerPath) {
    // (As the decoders pick: anything not a tar variant was read as ZIP)
    const tars = ['.tar', '.tar.gz', '.tgz', '.tar.bz2', '.tbz2', '.tar.lz4', '.tlz4', '.tar.zst', '.tzst'];
    final isZip = !tars.any(lowerPath.endsWith);
    try {
      if (isZip) {
        if (ZipDirectory.read(InputStream(bytes)).fileHeaders.any((h) => h.generalPurposeBitFlag & 1 != 0)) {
          return false;
        }
        // Checksums too: a damaged entry would be written back as is
        ZipDecoder().decodeBytes(bytes, verify: true);
      }
      for (final f in archive.files) {
        if (f.isFile) f.content; // decompresses (throws if damaged)
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Replaces [target] with [bytes] through a part file next to it: a crash or
  /// a full disk mid-write leaves the old archive whole.
  static void _replaceFile(File target, List<int> bytes) {
    final part = File(p.join(target.parent.path,
        '.${p.basename(target.path)}.${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}.nfpart'));
    try {
      part.writeAsBytesSync(bytes, flush: true);
      part.renameSync(target.path);
    } catch (_) {
      try {
        part.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  static Future<bool> deleteItemsFromArchive({
    required String archivePath,
    required List<String> internalPathsToDelete,
  }) async {
    return compute(_deleteItemsFromArchiveTask, {
      'archivePath': archivePath,
      'internalPathsToDelete': internalPathsToDelete,
    });
  }

  static bool _deleteItemsFromArchiveTask(Map<String, dynamic> args) {
    final archivePath = args['archivePath'] as String;
    final internalPathsToDelete = args['internalPathsToDelete'] as List<String>;

    try {
      final archiveFile = File(archivePath);
      if (!archiveFile.existsSync() || archiveFile.lengthSync() == 0) return false;

      final bytes = archiveFile.readAsBytesSync();
      final lowerPath = archivePath.toLowerCase();
      late Archive archive;
      bool isGz = false;
      bool isBz2 = false;
      bool isLz4 = false;
      bool isZst = false;

      try {
        if (lowerPath.endsWith('.zip')) {
          archive = ZipDecoder().decodeBytes(bytes);
        } else if (lowerPath.endsWith('.tar.gz') || lowerPath.endsWith('.tgz')) {
          isGz = true;
          final tarBytes = GZipDecoder().decodeBytes(bytes);
          archive = TarDecoder().decodeBytes(tarBytes);
        } else if (lowerPath.endsWith('.tar.bz2') || lowerPath.endsWith('.tbz2')) {
          isBz2 = true;
          final tarBytes = BZip2Decoder().decodeBytes(bytes);
          archive = TarDecoder().decodeBytes(tarBytes);
        } else if (lowerPath.endsWith('.tar.lz4') || lowerPath.endsWith('.tlz4')) {
          isLz4 = true;
          final tarBytes = lz4FrameDecode(bytes);
          archive = TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
        } else if (lowerPath.endsWith('.tar.zst') || lowerPath.endsWith('.tzst')) {
          isZst = true;
          final tarBytes = const ZstdDecoder().decodeBytes(bytes);
          archive = TarDecoder().decodeBytes(Uint8List.fromList(tarBytes));
        } else if (lowerPath.endsWith('.tar')) {
          archive = TarDecoder().decodeBytes(bytes);
        } else {
          archive = ZipDecoder().decodeBytes(bytes);
        }
      } catch (_) {
        return false;
      }
      if (!_safeToRewrite(archive, bytes, lowerPath)) return false;

      final newArchive = Archive();
      for (final f in archive.files) {
        var name = f.name.replaceAll('\\', '/');
        while (name.startsWith('/')) {
          name = name.substring(1);
        }
        while (name.startsWith('./')) {
          name = name.substring(2);
        }
        bool shouldDelete = false;
        for (final toDel in internalPathsToDelete) {
          if (toDel.endsWith('/')) {
            if (name.startsWith(toDel) || name == toDel.substring(0, toDel.length - 1)) {
              shouldDelete = true;
              break;
            }
          } else {
            if (name == toDel) {
              shouldDelete = true;
              break;
            }
          }
        }
        if (!shouldDelete) {
          newArchive.addFile(f);
        }
      }

      List<int>? newArchiveBytes;
      if (lowerPath.endsWith('.tar')) {
        newArchiveBytes = TarEncoder().encode(newArchive);
      } else if (isGz) {
        final tarBytes = TarEncoder().encode(newArchive);
        newArchiveBytes = GZipEncoder().encode(tarBytes);
      } else if (isBz2) {
        final tarBytes = TarEncoder().encode(newArchive);
        newArchiveBytes = BZip2Encoder().encode(tarBytes);
      } else if (isLz4) {
        final tarBytes = TarEncoder().encode(newArchive);
        newArchiveBytes = lz4FrameEncode(Uint8List.fromList(tarBytes));
      } else if (isZst) {
        final tarBytes = TarEncoder().encode(newArchive);
        newArchiveBytes = const ZstdEncoder().encodeBytes(Uint8List.fromList(tarBytes));
      } else {
        newArchiveBytes = ZipEncoder().encode(newArchive);
      }

      if (newArchiveBytes != null) {
        _replaceFile(archiveFile, newArchiveBytes);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('Error deleting from archive: $e');
      return false;
    }
  }
}
