import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/file_item_model.dart';

/// Recent files from Android's MediaStore index (RecentsBridge.kt): newest added or
/// modified files on every volume, in one query, plus a stream that fires when the
/// index changes (a download finishes, a file is copied / saved / deleted).
class RecentsService {
  static const _channel = MethodChannel('dev.aesophor.filemanager/recents');
  static const _changes = EventChannel('dev.aesophor.filemanager/recents_changes');

  static Stream<void>? _stream;

  /// Fires (debounced natively) whenever a file is added, changed or removed.
  static Stream<void> get changes => _stream ??= _changes.receiveBroadcastStream().map((_) {});

  /// Newest first; null when MediaStore can't be used (callers fall back to scanning).
  static Future<List<FileItemModel>?> query({int limit = 60}) async {
    if (!Platform.isAndroid) return null;
    try {
      final rows = await _channel
          .invokeListMethod<Map>('query', {'limit': limit})
          .timeout(const Duration(seconds: 10));
      if (rows == null) return null;
      return [
        for (final r in rows)
          FileItemModel(
            entity: File(r['path'] as String),
            name: p.basename(r['path'] as String),
            path: r['path'] as String,
            isDirectory: false,
            size: (r['size'] as num).toInt(),
            modified: DateTime.fromMillisecondsSinceEpoch((r['modified'] as num).toInt()),
          ),
      ];
    } catch (_) {
      return null;
    }
  }

  /// What fills the volume at [volumePath] (RecentsBridge.storageBreakdown): one
  /// MediaStore pass instead of walking every file. Null when unavailable.
  static Future<StorageBreakdown?> storageBreakdown(String volumePath, {int top = 20}) async {
    if (!Platform.isAndroid) return null;
    try {
      final m = await _channel
          .invokeMapMethod<String, dynamic>('storageBreakdown', {'path': volumePath, 'top': top})
          .timeout(const Duration(seconds: 30));
      return m == null ? null : StorageBreakdown._(m);
    } catch (_) {
      return null;
    }
  }

  /// Every indexed file ending in one of [extensions] (e.g. '.pdf'); null when
  /// MediaStore can't be used (callers fall back to scanning).
  static Future<List<String>?> byExtension(List<String> extensions) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel
          .invokeListMethod<String>('byExtension', {'extensions': extensions})
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      return null;
    }
  }
}

/// Bytes per category on one volume, its total / free, and its largest files.
class StorageBreakdown {
  final int total;
  final int free;

  /// APKs + app data (cache included); null without Usage access or off
  /// internal storage.
  final int? apps;
  final int images;
  final int videos;
  final int audio;
  final int documents;
  final int archives;
  final int apks;
  final int otherFiles;
  final int fileCount;
  final List<({String path, int size, DateTime modified})> largest;

  StorageBreakdown._(Map<String, dynamic> m)
      : total = (m['total'] as num?)?.toInt() ?? 0,
        free = (m['free'] as num?)?.toInt() ?? 0,
        apps = (m['apps'] as num?)?.toInt(),
        images = (m['images'] as num?)?.toInt() ?? 0,
        videos = (m['videos'] as num?)?.toInt() ?? 0,
        audio = (m['audio'] as num?)?.toInt() ?? 0,
        documents = (m['documents'] as num?)?.toInt() ?? 0,
        archives = (m['archives'] as num?)?.toInt() ?? 0,
        apks = (m['apks'] as num?)?.toInt() ?? 0,
        otherFiles = (m['otherFiles'] as num?)?.toInt() ?? 0,
        fileCount = (m['fileCount'] as num?)?.toInt() ?? 0,
        largest = [
          for (final e in (m['largest'] as List? ?? const []))
            (
              path: (e as Map)['path'] as String,
              size: (e['size'] as num).toInt(),
              modified: DateTime.fromMillisecondsSinceEpoch((e['modified'] as num).toInt()),
            ),
        ];

  int get used => (total - free).clamp(0, total);

  /// Everything the categories don't explain: the system, hidden / unindexed
  /// files, app data when Usage access is off.
  int get systemAndOther =>
      (used - (apps ?? 0) - images - videos - audio - documents - archives - apks - otherFiles).clamp(0, used);
}
