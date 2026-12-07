import 'dart:io';
import 'package:flutter/services.dart';
import '../models/file_item_model.dart';
import 'package:path/path.dart' as p;

class RootShizukuStatus {
  final bool isRootAvailable;
  final bool isShizukuAvailable;
  final bool shizukuPermissionGranted;

  RootShizukuStatus({
    required this.isRootAvailable,
    required this.isShizukuAvailable,
    required this.shizukuPermissionGranted,
  });

  factory RootShizukuStatus.fromMap(Map<dynamic, dynamic> map) {
    return RootShizukuStatus(
      isRootAvailable: map['isRootAvailable'] == true,
      isShizukuAvailable: map['isShizukuAvailable'] == true,
      shizukuPermissionGranted: map['shizukuPermissionGranted'] == true,
    );
  }
}

class RootShizukuService {
  static const MethodChannel _channel = MethodChannel('dev.aesophor.filemanager/root_shizuku');

  static Future<RootShizukuStatus> checkStatus() async {
    if (!Platform.isAndroid) {
      return RootShizukuStatus(isRootAvailable: false, isShizukuAvailable: false, shizukuPermissionGranted: false);
    }
    try {
      final res = await _channel.invokeMethod('checkStatus');
      if (res is Map) {
        return RootShizukuStatus.fromMap(res);
      }
    } catch (_) {}
    return RootShizukuStatus(isRootAvailable: false, isShizukuAvailable: false, shizukuPermissionGranted: false);
  }

  static Future<Map<String, int>?> getStorageSpace({String? path}) async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _channel.invokeMethod('getStorageSpace', {'path': path});
      if (res is Map) {
        return {
          'totalBytes': res['totalBytes'] as int? ?? 0,
          'availableBytes': res['availableBytes'] as int? ?? 0,
          'usedBytes': res['usedBytes'] as int? ?? 0,
        };
      }
    } catch (_) {}
    return null;
  }

  static Future<bool> requestShizukuPermission() async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _channel.invokeMethod('requestShizukuPermission');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static String _normalize(String path) {
    String normalized = path.replaceAll(RegExp(r'/+'), '/');
    if (normalized.isEmpty) normalized = '/';
    if (normalized.startsWith('/sdcard')) {
      normalized = normalized.replaceFirst('/sdcard', '/storage/emulated/0');
    } else if (normalized.startsWith('/mnt/sdcard')) {
      normalized = normalized.replaceFirst('/mnt/sdcard', '/storage/emulated/0');
    }
    return normalized;
  }

  /// [s] as one shell word: single-quoted, so no name can expand ($, `, ")
  /// or run anything.
  static String _q(String s) => "'${s.replaceAll("'", "'\\''")}'";

  /// "Already there" guard for [dest] (also a dangling link), then [cmd].
  /// [same]: no error when [dest] is that very file (a case-only rename on
  /// storage that ignores case).
  static String _noClobber(String dest, String cmd, {String? same}) {
    final taken = '{ [ -e ${_q(dest)} ] || [ -L ${_q(dest)} ]; }';
    final cond = same == null ? taken : '$taken && ! [ ${_q(same)} -ef ${_q(dest)} ]';
    return 'if $cond; then echo ${_q('"${dest.split('/').last}" already exists')} >&2; exit 1; fi; $cmd';
  }

  static Future<bool> isDirectory(String path, {required bool useRoot}) async {
    final p = _q(_normalize(path));
    final out = await runCommand('if [ -d $p ]; then echo y; else echo n; fi', useRoot: useRoot);
    return out?.trim() == 'y';
  }

  static Future<bool> exists(String path, {required bool useRoot}) async {
    final p = _q(_normalize(path));
    final out = await runCommand('if [ -e $p ] || [ -L $p ]; then echo y; else echo n; fi', useRoot: useRoot);
    return out?.trim() == 'y';
  }

  /// [destPath], or "name (1)", "name (2)", ... if taken.
  static Future<String> uniquePath(String destPath, bool isDir, {required bool useRoot}) async {
    if (!await exists(destPath, useRoot: useRoot)) return destPath;
    final slash = destPath.lastIndexOf('/');
    final parent = destPath.substring(0, slash);
    final name = destPath.substring(slash + 1);
    final dot = isDir ? -1 : name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var i = 1;; i++) {
      final candidate = '$parent/$base ($i)$ext';
      if (!await exists(candidate, useRoot: useRoot)) return candidate;
    }
  }

  static Future<String?> runCommand(String command, {required bool useRoot}) async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _channel.invokeMethod('runCommand', {
        'command': command,
        'useRoot': useRoot,
      });
      return res?.toString();
    } catch (e) {
      throw Exception('Execution failed: $e');
    }
  }

  static Future<List<FileItemModel>> listFiles(String path, {required bool useRoot, bool showHiddenFiles = false}) async {
    String normalizedPath = _normalize(path);

    final cleanPath = (normalizedPath == '/' || !normalizedPath.endsWith('/')) 
        ? normalizedPath 
        : normalizedPath.substring(0, normalizedPath.length - 1);
    
    // If cleanPath is "/", use empty string prefix to prevent search pattern from becoming //* and //.*
    final searchPrefix = cleanPath == '/' ? '' : cleanPath;
    final q = _q(searchPrefix);
    final cmd = 'for f in $q/* $q/.*; do [ -e "\$f" ] && [ "\${f##*/}" != "." ] && [ "\${f##*/}" != ".." ] && (stat -L -c "%F|%s|%Y|%n" "\$f" 2>/dev/null || stat -c "%F|%s|%Y|%n" "\$f"); done';
    
    final output = await runCommand(cmd, useRoot: useRoot);
    if (output == null || output.trim().isEmpty) return [];

    final lines = output.split('\n');
    final items = <FileItemModel>[];

    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final parts = line.split('|');
      if (parts.length < 4) continue;

      final typeStr = parts[0];
      final sizeStr = parts[1];
      final timeStr = parts[2];
      final fullPath = parts.sublist(3).join('|');

      final name = p.basename(fullPath);
      if (!showHiddenFiles && name.startsWith('.') && name != '.' && name != '..') {
        continue;
      }

      final isDir = typeStr.toLowerCase().contains('directory');
      final size = int.tryParse(sizeStr) ?? 0;
      final seconds = int.tryParse(timeStr) ?? 0;
      final modified = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

      items.add(FileItemModel.fromCustom(
        path: fullPath,
        isDirectory: isDir,
        size: size,
        modified: modified,
      ));
    }

    return items;
  }

  static Future<void> deleteItem(String path, {required bool useRoot}) async {
    final clean = _normalize(path);
    final cmd = 'rm -rf ${_q(clean)}';
    await runCommand(cmd, useRoot: useRoot);
  }

  static Future<void> renameItem(String oldPath, String newName, {required bool useRoot}) async {
    final cleanOld = _normalize(oldPath);
    final cleanNew = _normalize(p.join(p.dirname(oldPath), newName));
    // (Only the case changes, on storage that ignores case: the "other" name
    // is the file itself, not in the way)
    final cmd = _noClobber(cleanNew, 'mv -T ${_q(cleanOld)} ${_q(cleanNew)}', same: cleanOld);
    await runCommand(cmd, useRoot: useRoot);
  }

  static Future<void> createFolder(String parentPath, String name, {required bool useRoot}) async {
    final cleanParent = _normalize(parentPath);
    final cleanPath = p.join(cleanParent, name);
    final cmd = 'mkdir -p ${_q(cleanPath)}';
    await runCommand(cmd, useRoot: useRoot);
  }

  static Future<void> createFile(String parentPath, String name, {required bool useRoot}) async {
    final cleanParent = _normalize(parentPath);
    final cleanPath = p.join(cleanParent, name);
    final cmd = _noClobber(cleanPath, 'touch ${_q(cleanPath)}');
    await runCommand(cmd, useRoot: useRoot);
  }

  /// [overwrite]: replace [destPath] (saving an edited copy back); otherwise
  /// an existing one is an error.
  static Future<void> copyItem(String srcPath, String destPath, {required bool useRoot, bool overwrite = false}) async {
    final cleanSrc = _normalize(srcPath);
    final cleanDest = _normalize(destPath);
    // Never into or over something there; modification times kept
    final cp = 'cp -r -T --preserve=t ${_q(cleanSrc)} ${_q(cleanDest)}';
    final cmd = overwrite ? cp : _noClobber(cleanDest, cp);
    await runCommand(cmd, useRoot: useRoot);
  }

  static Future<void> moveItem(String srcPath, String destPath, {required bool useRoot}) async {
    final cleanSrc = _normalize(srcPath);
    final cleanDest = _normalize(destPath);
    final cmd = _noClobber(cleanDest, 'mv -T ${_q(cleanSrc)} ${_q(cleanDest)}');
    await runCommand(cmd, useRoot: useRoot);
  }
}
