import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// One item in an archive read natively (RAR / 7z / TAR.ZST).
class NativeArchiveEntry {
  final int index;

  /// Path inside the archive with '/' separators, no leading '/'.
  final String path;
  final bool isDir;
  final int size;
  final DateTime? modified;
  final bool encrypted;

  /// Hard link: index of the entry that holds the data
  final int? linkIndex;

  const NativeArchiveEntry({
    required this.index,
    required this.path,
    required this.isDir,
    required this.size,
    this.modified,
    this.encrypted = false,
    this.linkIndex,
  });

  /// Entry to extract for this one's content
  int get dataIndex => linkIndex ?? index;
}

class ArchiveCancelledException implements Exception {
  const ArchiveCancelledException();

  @override
  String toString() => 'Cancelled';
}

class NativeArchiveException implements Exception {
  final String message;
  const NativeArchiveException(this.message);

  @override
  String toString() => message;
}

/// libarchive (ArchiveBridge.kt): reads RAR (4 and 5), 7z and TAR.ZST, creates
/// every format the app offers (see [createFormats]). Password-protected RAR /
/// 7z archives aren't supported (libarchive can't decrypt them).
class NativeArchiveService {
  static const _channel = MethodChannel('dev.aesophor.filemanager/archive');
  static final _listeners = <String, void Function(int done, int total, String file)>{};
  static bool _handlerSet = false;
  static int _nextId = 0;

  /// Archives that go through libarchive instead of the Dart archive package
  /// (.tar.zst: reads the file's first bytes, see [isLegacyZst]).
  static bool handles(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.rar') ||
        lower.endsWith('.7z') ||
        lower.endsWith('.7z.001') ||
        // Real zstd streams (libarchive writes them for [create]); the Dart zstd
        // decoder only reads what its own encoder made
        ((lower.endsWith('.tar.zst') || lower.endsWith('.tzst')) && !isLegacyZst(path));
  }

  /// Whether the file [path] is a .zst as this app wrote them before libarchive
  /// did (the Dart encoder). Those aren't valid zstd, so only the Dart decoder
  /// opens them (which in turn reads real zstd streams as garbage): the frame
  /// header says 0x60 (a 2-byte content size) but a 4-byte size follows, then
  /// raw blocks only. That layout fixes the file's length exactly, which tells
  /// them from real zstd. False for a file that can't be read.
  static bool isLegacyZst(String path) {
    try {
      final file = File(path);
      final length = file.lengthSync();
      if (length < 12) return false;
      final raf = file.openSync();
      final Uint8List h;
      try {
        h = raf.readSync(9);
      } finally {
        raf.closeSync();
      }
      if (h.length < 9 || h[0] != 0x28 || h[1] != 0xB5 || h[2] != 0x2F || h[3] != 0xFD || h[4] != 0x60) return false;
      final size = h[5] | h[6] << 8 | h[7] << 16 | h[8] << 24;
      const maxBlock = 131071;
      final blocks = size == 0 ? 1 : (size + maxBlock - 1) ~/ maxBlock;
      return length == 9 + size + 3 * blocks;
    } catch (_) {
      return false;
    }
  }

  /// Folder name to extract into: "photos.part1.rar" → "photos".
  static String baseName(String fileName) {
    var name = fileName;
    final lower = name.toLowerCase();
    if (lower.endsWith('.7z.001')) {
      name = name.substring(0, name.length - 7);
    } else if (lower.endsWith('.rar')) {
      name = name.substring(0, name.length - 4).replaceFirst(RegExp(r'\.part0*1$', caseSensitive: false), '');
    } else if (lower.endsWith('.7z')) {
      name = name.substring(0, name.length - 3);
    } else if (lower.endsWith('.tzst')) {
      name = name.substring(0, name.length - 5);
    } else if (lower.endsWith('.tar.zst')) {
      // "x.tar", as for the other .tar.* archives
      name = name.substring(0, name.length - 4);
    }
    return name.isEmpty ? fileName : name;
  }

  static void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'progress') return;
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final listener = _listeners[args['opId']];
      listener?.call((args['done'] as num).toInt(), (args['total'] as num).toInt(), args['file'] as String? ?? '');
    });
  }

  static Exception _map(PlatformException e) {
    switch (e.code) {
      case 'CANCELLED':
        return const ArchiveCancelledException();
      default:
        return NativeArchiveException(e.message ?? e.code);
    }
  }

  /// [operationId] lets [cancel] stop it (a solid RAR is unpacked to list it).
  static Future<List<NativeArchiveEntry>> list(String path, {String? operationId}) async {
    try {
      final raw = await _channel.invokeListMethod<Map>('list', {'path': path, 'opId': operationId});
      return [
        for (final m in raw ?? const <Map>[])
          NativeArchiveEntry(
            index: (m['index'] as num).toInt(),
            path: _clean(m['path'] as String? ?? ''),
            isDir: m['dir'] as bool? ?? false,
            size: (m['size'] as num?)?.toInt() ?? 0,
            modified: m['mtime'] == null ? null : DateTime.fromMillisecondsSinceEpoch((m['mtime'] as num).toInt()),
            encrypted: m['encrypted'] as bool? ?? false,
            linkIndex: (m['linkIndex'] as num?)?.toInt(),
          ),
      ];
    } on PlatformException catch (e) {
      throw _map(e);
    }
  }

  static String _clean(String path) {
    final parts = path.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty && s != '.' && s != '..');
    return parts.join('/');
  }

  /// A new id for [extract]'s progress and [cancel].
  static String newOperationId() => 'arc_${DateTime.now().microsecondsSinceEpoch}_${_nextId++}';

  /// Extracts everything into [dest] (folder structure kept), or only [targets]
  /// (entry index, exact output file; an index may appear more than once).
  /// Existing files are replaced.
  static Future<void> extract(
    String path, {
    String? dest,
    List<(int, String)>? targets,
    String? operationId,
    void Function(int done, int total, String file)? onProgress,
  }) async {
    assert(dest != null || targets != null);
    final opId = operationId ?? newOperationId();
    if (onProgress != null) {
      _ensureHandler();
      _listeners[opId] = onProgress;
    }
    try {
      await _channel.invokeMethod('extract', {
        'path': path,
        'dest': dest,
        'targets': targets?.map((t) => {'index': t.$1, 'out': t.$2}).toList(),
        'opId': opId,
      });
    } on PlatformException catch (e) {
      throw _map(e);
    } finally {
      _listeners.remove(opId);
    }
  }

  /// Formats [create] writes (libarchive, natively: streamed from disk, so
  /// any size, and fast).
  static const createFormats = {'zip', '7z', 'tar', 'tar.gz', 'tar.bz2', 'tar.lz4', 'tar.zst'};

  static bool canCreate(String format) => createFormats.contains(format);

  /// Creates [dest] in [format] (see [createFormats]) from [sources]. [level]
  /// 0 / 3 / 6 / 9 (store / fast / standard / best). [password]: ZIP only
  /// (WinZip AES-256). With [splitSizeMB], a bigger archive becomes dest.001,
  /// dest.002, ... Returns the files written.
  static Future<List<String>> create(
    List<String> sources,
    String dest, {
    required String format,
    required int level,
    String? password,
    int? splitSizeMB,
    String? operationId,
    void Function(int done, int total, String file)? onProgress,
  }) async {
    final opId = operationId ?? newOperationId();
    if (onProgress != null) {
      _ensureHandler();
      _listeners[opId] = onProgress;
    }
    try {
      final written = await _channel.invokeListMethod<String>('create', {
        'path': dest,
        'sources': sources,
        'format': format,
        'level': level,
        'password': (password != null && password.isNotEmpty) ? password : null,
        'splitBytes': (splitSizeMB != null && splitSizeMB > 0) ? splitSizeMB * 1024 * 1024 : null,
        'opId': opId,
      });
      return written ?? const [];
    } on PlatformException catch (e) {
      throw _map(e);
    } finally {
      _listeners.remove(opId);
    }
  }

  static Future<void> cancel(String operationId) async {
    try {
      await _channel.invokeMethod('cancel', {'opId': operationId});
    } catch (_) {}
  }
}
