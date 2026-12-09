import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import '../providers/file_manager_provider.dart';
import '../providers/media_provider.dart';
import 'network_connections_service.dart';
import 'pin_service.dart';
import 'preferences_service.dart';
import 'recycle_bin_service.dart';

class SettingsBackupService {
  /// Not settings, so never backed up and kept as they are on restore:
  /// - everything of the Secure Vault ("vault_*"): its passphrase-wrapped key
  ///   doesn't belong in a file in shared storage, and restoring an old one
  ///   would lock you out after a passphrase change
  /// - the Recycle Bin's item list: describes the trash folder right now
  /// - the open tabs: the app keeps its own in memory and saves them over a
  ///   restored list
  /// - cached storage totals: re-measured anyway
  /// - when updates were last checked for
  /// - the backup folder: a path of this phone (another may have no such SD card)
  static bool _isExcluded(String key) => key.startsWith('vault_') || _excluded.contains(key);
  static final Set<String> _excluded = {
    RecycleBinService.itemsKey,
    PreferencesService.tabsListKey,
    PreferencesService.settingsBackupDirKey,
    PreferencesService.lastUpdateCheckKey,
    'cached_total_storage',
    'cached_used_storage',
  };

  static const String _defaultBackupFileName = 'nfile_settings_backup.json';

  /// Saves the settings to [dir] (default: the backup folder in Settings).
  static Future<void> backupSettings(BuildContext context, {String? dir}) async {
    final backupDir = dir ?? PreferencesService.getSettingsBackupDir();
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys();
      final Map<String, dynamic> backupData = {};

      for (final key in keys) {
        if (_isExcluded(key)) continue;
        final val = prefs.get(key);
        if (val != null) {
          backupData[key] = val;
        }
      }

      // Create backup directory if it doesn't exist
      final directory = Directory(backupDir);
      if (!directory.existsSync()) {
        directory.createSync(recursive: true);
      }

      final jsonStr = const JsonEncoder.withIndent('  ').convert(backupData);

      // Write to default backup file
      final defaultFile = File('$backupDir/$_defaultBackupFileName');
      await defaultFile.writeAsString(jsonStr);

      // Write to timestamped backup file
      final now = DateTime.now();
      final timestamp = '${now.year}${_twoDigits(now.month)}${_twoDigits(now.day)}_${_twoDigits(now.hour)}${_twoDigits(now.minute)}${_twoDigits(now.second)}';
      final timestampedFile = File('$backupDir/nfile_settings_backup_$timestamp.json');
      await timestampedFile.writeAsString(jsonStr);

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Settings backed up to ${displayDir(backupDir)}/$_defaultBackupFileName'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to backup settings: $e', style: const TextStyle(color: Colors.white)),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  /// [dir] as shown: without the internal storage's "/storage/emulated/0/".
  static String displayDir(String dir) {
    const internal = '/storage/emulated/0';
    if (dir == internal) return 'Internal Storage';
    return dir.startsWith('$internal/') ? dir.substring(internal.length + 1) : dir;
  }

  static String _twoDigits(int n) {
    if (n >= 10) return '$n';
    return '0$n';
  }

  static Future<void> restoreSettings(BuildContext context, String filePath) async {
    try {
      final file = File(filePath);
      if (!file.existsSync()) {
        throw Exception('Backup file does not exist');
      }

      final jsonStr = await file.readAsString();
      final decoded = jsonDecode(jsonStr);
      if (decoded is! Map<String, dynamic>) {
        throw Exception('Invalid backup file format');
      }

      // Check and convert everything before touching the current settings: a
      // bad value half-way used to leave them mostly erased
      final restored = <String, Object>{};
      for (final entry in decoded.entries) {
        if (_isExcluded(entry.key)) continue;
        final val = entry.value;
        if (val is bool || val is int || val is double || val is String) {
          restored[entry.key] = val as Object;
        } else if (val is List && val.every((e) => e is String)) {
          restored[entry.key] = List<String>.from(val);
        } else {
          throw Exception('Unexpected value for "${entry.key}"; is this a settings backup?');
        }
      }
      if (restored.isEmpty) throw Exception('The backup has no settings');

      // Edits of network files whose connection the backup removes or points
      // elsewhere are never uploaded: marked before anything is written
      // (throws, nothing changed, if an upload doesn't finish)
      final fm = Provider.of<FileManagerProvider>(context, listen: false);
      final backupConnections = NetworkConnectionsService.parseSaved(restored);
      final moved = await fm.beginRestore(backupConnections.list, partial: backupConnections.partial);
      // (The marks stay unless the old settings are surely back)
      var applied = false;
      try {
        final prefs = await SharedPreferences.getInstance();
        final snapshot = {for (final k in prefs.getKeys()) k: prefs.get(k)};

        Future<void> writeAll(Map<String, Object?> values) async {
          for (final e in values.entries) {
            final v = e.value;
            if (v is bool) {
              await prefs.setBool(e.key, v);
            } else if (v is int) {
              await prefs.setInt(e.key, v);
            } else if (v is double) {
              await prefs.setDouble(e.key, v);
            } else if (v is String) {
              await prefs.setString(e.key, v);
            } else if (v is List) {
              await prefs.setStringList(e.key, List<String>.from(v));
            }
          }
        }

        try {
          applied = true;
          await prefs.clear();
          await writeAll(restored);
          // Excluded keys keep their current values
          await writeAll({for (final k in snapshot.keys) if (_isExcluded(k)) k: snapshot[k]});
        } catch (e) {
          // Put everything back as it was
          await prefs.clear();
          await writeAll(snapshot);
          applied = false;
          rethrow;
        }

        // Services that keep settings in memory: re-read them (a failure
        // there doesn't undo the restore)
        try {
          await PinService.init();
        } catch (_) {}

        // Saved connections are kept decrypted in memory: re-read the restored ones
        // (older backups with plain-text passwords get encrypted on the way)
        try {
          await NetworkConnectionsService.reload();
        } catch (_) {}
      } finally {
        // Closes the replaced connections, lets uploads go on (never throws)
        await fm.endRestore(moved, applied: applied);
      }

      // Reload preferences in providers to update the active UI instantly
      if (context.mounted) {
        Provider.of<FileManagerProvider>(context, listen: false).reloadPreferences();
        Provider.of<MediaProvider>(context, listen: false).reloadPreferences();
        final locked = NetworkConnectionsService.lockedPasswords;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            // Passwords are encrypted with a key that never leaves this phone
            content: Text(locked == 0
                ? 'Settings restored successfully!'
                : 'Settings restored. Re-enter the password for $locked network connection${locked == 1 ? '' : 's'}.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to restore settings: $e', style: const TextStyle(color: Colors.white)),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }
}
