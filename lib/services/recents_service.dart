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
