import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shows Android's "Open with" app chooser for a local file.
class OpenWithService {
  static const _channel = MethodChannel('dev.aesophor.filemanager/root_shizuku');

  static Future<void> open(BuildContext context, String path) async {
    try {
      await _channel.invokeMethod('imageIntent', {'path': path, 'action': 'view'});
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No app available to open this file')),
        );
      }
    }
  }
}
