import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'background_archive_service.dart';

/// Android progress notifications for hidden (background) copy / move. The
/// notification's Cancel button calls back by id.
class ProgressNotifications {
  static const _channel = MethodChannel('dev.aesophor.filemanager/notifications');
  static final Map<int, VoidCallback> _onCancel = {};
  static const _firstId = 0x7100;
  static int _nextId = _firstId;

  static int newId() => _nextId++;

  /// Notification Cancel for [id]: true if it was one of ours.
  static bool cancelFromNotification(int id) {
    // (One that just finished is still ours: not the archive job's to cancel)
    if (id < _firstId || id >= _nextId) return false;
    _onCancel[id]?.call();
    return true;
  }

  static Future<void> show(int id, {required String title, required String message, double? progress, VoidCallback? onCancel}) async {
    if (!Platform.isAndroid) return;
    if (onCancel != null) _onCancel[id] = onCancel;
    // It owns the channel's handler, which routes Cancel here: make sure it exists
    BackgroundArchiveService.instance;
    final pct = ((progress ?? 0) * 100).round().clamp(0, 99);
    try {
      await _channel.invokeMethod('showProgressNotification', {
        'id': id,
        'title': title,
        'message': message,
        'progress': pct,
        'max': 100,
        'indeterminate': progress == null || progress <= 0,
      });
    } catch (_) {}
  }

  /// Replaces the progress with the result, gone after 5 s. [failed]: it stays
  /// until dismissed (nothing else may tell about a hidden operation's failure).
  static Future<void> finish(int id, {required String title, required String message, bool failed = false}) async {
    _onCancel.remove(id);
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('showProgressNotification', {
        'id': id,
        'title': title,
        'message': message,
        // (progress == max: not ongoing, no Cancel; 0 of 0: no bar either)
        'progress': failed ? 0 : 100,
        'max': failed ? 0 : 100,
        'indeterminate': false,
      });
    } catch (_) {}
    if (!failed) Future.delayed(const Duration(seconds: 5), () => cancel(id));
  }

  static int _work = 0;

  /// A hidden operation starts: while any runs, a foreground service keeps the
  /// app alive in the background. Pair with [endWork].
  static void beginWork() {
    _work++;
    _sendWork();
  }

  static void endWork() {
    if (_work == 0) return;
    _work--;
    _sendWork();
  }

  static void _sendWork() {
    if (!Platform.isAndroid) return;
    _channel.invokeMethod('backgroundWork', {'count': _work}).catchError((_) => null);
  }

  static Future<void> cancel(int id) async {
    _onCancel.remove(id);
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('cancelNotification', {'id': id});
    } catch (_) {}
  }
}
