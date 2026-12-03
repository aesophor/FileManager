import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;

class VaultFileRecord {
  final String id;
  final String originalName;
  final String originalPath;
  final String scrambledPath;
  final int size;
  final String lockedAt;
  final bool isInPlace;
  final bool isFolder;

  VaultFileRecord({
    required this.id,
    required this.originalName,
    required this.originalPath,
    required this.scrambledPath,
    required this.size,
    required this.lockedAt,
    required this.isInPlace,
    this.isFolder = false,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'originalName': originalName,
    'originalPath': originalPath,
    'scrambledPath': scrambledPath,
    'size': size,
    'lockedAt': lockedAt,
    'isInPlace': isInPlace,
    'isFolder': isFolder,
  };

  factory VaultFileRecord.fromJson(Map<String, dynamic> json) => VaultFileRecord(
    id: json['id'] as String,
    originalName: json['originalName'] as String,
    originalPath: json['originalPath'] as String,
    scrambledPath: json['scrambledPath'] as String,
    size: json['size'] as int,
    lockedAt: json['lockedAt'] as String,
    isInPlace: json['isInPlace'] as bool,
    isFolder: json['isFolder'] as bool? ?? false,
  );
}

/// The unlocked vault: its 256-bit key, held in memory only while the vault is open.
class VaultKey {
  final Uint8List key;
  final Uint8List keyBlock;
  VaultKey(this.key, this.keyBlock);
}

enum VaultState {
  /// Never set up
  none,

  /// Set up before passphrases: a 4-digit PIN and XOR-scrambled files
  legacyPin,

  /// AES-256-GCM, key wrapped with the passphrase
  passphrase,
}

class VaultLockedException implements Exception {
  final Duration remaining;
  VaultLockedException(this.remaining);
  @override
  String toString() => 'Too many tries; wait ${remaining.inSeconds} s';
}

class WrongPassphraseException implements Exception {
  @override
  String toString() => 'Wrong passphrase';
}

/// Secure Vault.
///
/// Files are encrypted with AES-256-GCM by `VaultBridge.kt` under a random vault
/// key. The key is stored only encrypted with the passphrase (PBKDF2-HMAC-SHA256,
/// [_iterations] rounds); a copy goes into every vault file's header so files
/// stay openable with the passphrase alone. The file list is encrypted too.
class VaultService {
  static const _channel = MethodChannel('dev.aesophor.filemanager/vault');

  // Prefs keys: all start with "vault_" (Settings Backup skips them)
  static const _kKeyBlock = 'vault_key_block';
  static const _kLegacyHash = 'vault_password_hash';
  static const _kLegacySalt = 'vault_salt';
  static const _kLegacyPin = 'vault_legacy_pin'; // sealed by the vault key, only while old files remain
  static const _kFailures = 'vault_failed_attempts';
  static const _kLockedUntil = 'vault_locked_until';

  /// PBKDF2 rounds for new keys: 0 = measured on the phone (about 1 s of work,
  /// 210k to 2M rounds). The count is stored with each key.
  static const int _iterations = 0;
  static const int minPassphraseLength = 8;

  static const _magicV1 = 'NFILE_VAULT_V1';
  static const _keyBlockSize = 80;

  // --- Setup and unlocking ---------------------------------------------------

  static Future<VaultState> state() async {
    final prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey(_kKeyBlock)) {
      // Settings lost (e.g. cleared) but the vault is still here: its file list
      // starts with the same passphrase-wrapped key
      final list = await _listFile();
      if (await list.exists() && await list.length() > _keyBlockSize) {
        final raf = await list.open();
        try {
          await prefs.setString(_kKeyBlock, base64Encode(await raf.read(_keyBlockSize)));
        } finally {
          await raf.close();
        }
      }
    }
    if (prefs.containsKey(_kKeyBlock)) return VaultState.passphrase;
    if (prefs.containsKey(_kLegacyHash)) return VaultState.legacyPin;
    return VaultState.none;
  }

  static Future<VaultKey> create(String passphrase) async {
    if (await state() != VaultState.none) throw StateError('The vault already exists');
    final vault = await _newKey(passphrase);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kKeyBlock, base64Encode(vault.keyBlock));
    return vault;
  }

  static Future<VaultKey> _newKey(String passphrase) async {
    final res = await _channel.invokeMapMethod<String, Uint8List>(
      'createKey',
      {'passphrase': passphrase, 'iterations': _iterations},
    );
    return VaultKey(res!['key']!, res['keyBlock']!);
  }

  /// Throws [WrongPassphraseException], or [VaultLockedException] while
  /// wrong tries are being delayed.
  static Future<VaultKey> unlock(String passphrase) async {
    await _checkLockout();
    final prefs = await SharedPreferences.getInstance();
    return _unwrap(passphrase, base64Decode(prefs.getString(_kKeyBlock)!));
  }

  static Future<VaultKey> _unwrap(String passphrase, Uint8List block) async {
    try {
      final key = await _channel.invokeMethod<Uint8List>(
        'unwrapKey',
        {'passphrase': passphrase, 'keyBlock': block},
      );
      return VaultKey(key!, block);
    } on PlatformException catch (e) {
      if (e.code == 'BAD_KEY') throw WrongPassphraseException();
      rethrow;
    }
  }

  static Future<bool> verifyLegacyPin(String pin) async {
    await _checkLockout();
    final prefs = await SharedPreferences.getInstance();
    final salt = prefs.getString(_kLegacySalt);
    final hash = prefs.getString(_kLegacyHash);
    if (salt == null || hash == null) return false;
    return sha256.convert(utf8.encode(pin + salt)).toString() == hash;
  }

  /// Old PIN vault → passphrase vault. Old files are re-encrypted by
  /// [migrateOldFiles]; until that finishes, the PIN is kept encrypted with
  /// the new key so leftover files can still be converted on a later unlock.
  static Future<VaultKey> upgradeFromPin(String pin, String passphrase) async {
    final vault = await _newKey(passphrase);
    final sealed = await _seal(vault, utf8.encode(pin));
    final prefs = await SharedPreferences.getInstance();
    // PIN first: once the key block exists the vault counts as upgraded, and
    // old files can only be converted with the PIN
    await prefs.setString(_kLegacyPin, base64Encode(sealed));
    await prefs.setString(_kKeyBlock, base64Encode(vault.keyBlock));
    return vault;
  }

  static Future<bool> hasOldFiles() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_kLegacyPin) || prefs.containsKey(_kLegacyHash);
  }

  /// Re-encrypts old XOR-scrambled files with AES. Each old file is replaced
  /// only after its new version is fully written and verified. Returns how
  /// many files couldn't be converted (they stay as they were).
  static Future<int> migrateOldFiles(VaultKey vault, {void Function(int done, int total)? onProgress}) async {
    final prefs = await SharedPreferences.getInstance();
    final sealedPin = prefs.getString(_kLegacyPin);
    final records = await loadRecords(vault);
    var failed = 0;
    if (sealedPin == null) {
      // Can't convert without the PIN: just count what's left
      for (final r in records) {
        if (!await File(r.scrambledPath).exists() || await _isV1(r.scrambledPath)) failed++;
      }
    } else {
      final pin = utf8.decode(await _open(vault, base64Decode(sealedPin)));
      for (var i = 0; i < records.length; i++) {
        onProgress?.call(i, records.length);
        final path = records[i].scrambledPath;
        final tmp = '$path.v2';
        try {
          // Not there right now (SD card out?): keep the PIN to convert it later
          if (!await File(path).exists()) {
            failed++;
            continue;
          }
          if (!await _isV1(path)) continue;
          await _channel.invokeMethod('migrateV1', {
            'pin': pin,
            'key': vault.key,
            'keyBlock': vault.keyBlock,
            'src': path,
            'dst': tmp,
          });
          await _channel.invokeMethod('verifyFile', {'key': vault.key, 'src': tmp});
          await File(tmp).rename(path); // atomically replaces the old file
        } catch (_) {
          failed++;
          try {
            if (await File(tmp).exists()) await File(tmp).delete();
          } catch (_) {}
        }
      }
      onProgress?.call(records.length, records.length);
    }
    // Writes the file list encrypted (it was plain JSON)
    await saveRecords(vault, records);
    if (failed == 0) {
      await prefs.remove(_kLegacyPin);
      await prefs.remove(_kLegacyHash);
      await prefs.remove(_kLegacySalt);
    }
    return failed;
  }

  static Future<bool> _isV1(String path) async {
    final f = File(path);
    if (!await f.exists()) return false;
    final raf = await f.open();
    try {
      final head = await raf.read(_magicV1.length);
      return ascii.decode(head, allowInvalid: true) == _magicV1;
    } finally {
      await raf.close();
    }
  }

  /// New passphrase, same vault key: no file is re-encrypted, only each
  /// file's 80-byte key header is rewritten.
  /// Throws [WrongPassphraseException] if [current] is wrong.
  static Future<VaultKey> changePassphrase(VaultKey vault, String current, String newPassphrase) async {
    await _unwrap(current, vault.keyBlock);
    final block = await _channel.invokeMethod<Uint8List>(
      'wrapKey',
      {'passphrase': newPassphrase, 'key': vault.key, 'iterations': _iterations},
    );
    final updated = VaultKey(vault.key, block!);
    final records = await loadRecords(vault);
    for (final r in records) {
      try {
        if (await _isV1(r.scrambledPath) || !await File(r.scrambledPath).exists()) continue;
        await _channel.invokeMethod('setKeyBlock', {'path': r.scrambledPath, 'keyBlock': updated.keyBlock});
      } catch (_) {
        // Only the copy of the key inside that file is stale; the vault still opens it
      }
    }
    await saveRecords(updated, records);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kKeyBlock, base64Encode(updated.keyBlock));
    return updated;
  }

  // --- Wrong-passphrase delay --------------------------------------------------

  static Future<void> _checkLockout() async {
    final left = await lockoutRemaining();
    if (left > Duration.zero) throw VaultLockedException(left);
  }

  /// Time left before another try is allowed.
  static Future<Duration> lockoutRemaining() async {
    final prefs = await SharedPreferences.getInstance();
    final until = prefs.getInt(_kLockedUntil) ?? 0;
    final left = until - DateTime.now().millisecondsSinceEpoch;
    return left > 0 ? Duration(milliseconds: left) : Duration.zero;
  }

  /// 4 free tries; from the 5th wrong one: 30 s, 1 min, 2 min, ... up to 1 hour.
  static Future<Duration> recordFailure() async {
    final prefs = await SharedPreferences.getInstance();
    final n = (prefs.getInt(_kFailures) ?? 0) + 1;
    await prefs.setInt(_kFailures, n);
    if (n < 5) return Duration.zero;
    final secs = min(3600, 30 * (1 << min(n - 5, 7)));
    await prefs.setInt(_kLockedUntil, DateTime.now().millisecondsSinceEpoch + secs * 1000);
    return Duration(seconds: secs);
  }

  static Future<void> recordSuccess() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kFailures);
    await prefs.remove(_kLockedUntil);
  }

  /// Blocks screenshots, screen recording and the recent-apps preview.
  static Future<void> setSecureScreen(bool on) async {
    try {
      await _channel.invokeMethod('setSecure', {'on': on});
    } catch (_) {}
  }

  // --- File list -------------------------------------------------------------

  static Future<Directory> getVaultDir() async {
    final docDir = await getApplicationDocumentsDirectory();
    final vaultDir = Directory(p.join(docDir.path, 'vault'));
    if (!await vaultDir.exists()) {
      await vaultDir.create(recursive: true);
    }
    return vaultDir;
  }

  static Future<File> _listFile() async => File(p.join((await getVaultDir()).path, 'records.bin'));
  static Future<File> _legacyListFile() async => File(p.join((await getVaultDir()).path, 'metadata.json'));

  static Future<List<VaultFileRecord>> loadRecords(VaultKey vault) async {
    final file = await _listFile();
    String? json;
    if (await file.exists()) {
      // keyBlock(80) | sealed JSON
      final bytes = await file.readAsBytes();
      json = utf8.decode(await _open(vault, Uint8List.sublistView(bytes, _keyBlockSize)));
    } else {
      final legacy = await _legacyListFile();
      if (await legacy.exists()) json = await legacy.readAsString();
    }
    if (json == null) return [];
    final list = jsonDecode(json) as List;
    return list.map((e) => VaultFileRecord.fromJson(e as Map<String, dynamic>)).toList();
  }

  static Future<void> saveRecords(VaultKey vault, List<VaultFileRecord> records) async {
    final file = await _listFile();
    final sealed = await _seal(vault, utf8.encode(jsonEncode(records.map((e) => e.toJson()).toList())));
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes([...vault.keyBlock, ...sealed], flush: true);
    await tmp.rename(file.path);
    final legacy = await _legacyListFile();
    if (await legacy.exists()) await legacy.delete();
  }

  static Future<Uint8List> _seal(VaultKey vault, List<int> data) async =>
      (await _channel.invokeMethod<Uint8List>('seal', {'key': vault.key, 'data': Uint8List.fromList(data)}))!;

  static Future<Uint8List> _open(VaultKey vault, Uint8List data) async =>
      (await _channel.invokeMethod<Uint8List>('open', {'key': vault.key, 'data': data}))!;

  static final _random = Random.secure();

  /// Unique even when many files are locked within the same millisecond
  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}${_random.nextInt(1 << 20).toRadixString(16).padLeft(5, '0')}';

  // --- Locking / unlocking ---------------------------------------------------

  static Future<VaultFileRecord> lockFile({
    required File file,
    required VaultKey vault,
    required bool inPlace,
    String? customName,
    String? customPath,
    bool isFolder = false,
  }) async {
    if (!await file.exists()) {
      throw Exception('File does not exist: ${file.path}');
    }
    final originalPath = customPath ?? file.path;
    final originalName = customName ?? p.basename(originalPath);
    final size = await file.length();
    final id = _newId();

    final String scrambledPath;
    if (inPlace) {
      // Next to the original, hidden (dot file)
      final dir = isFolder ? originalPath : p.dirname(originalPath);
      scrambledPath = p.join(dir, '.vault_$id.nfv');
    } else {
      scrambledPath = p.join((await getVaultDir()).path, 'vault_$id.nfv');
    }

    final meta = jsonEncode({'name': originalName, 'path': originalPath, 'size': size, 'id': id, 'isFolder': isFolder});
    await _channel.invokeMethod('encryptFile', {
      'key': vault.key,
      'keyBlock': vault.keyBlock,
      'src': file.path,
      'dst': scrambledPath,
      'meta': meta,
    });
    // Read the encrypted copy back before deleting the original
    try {
      await _channel.invokeMethod('verifyFile', {'key': vault.key, 'src': scrambledPath});
    } catch (e) {
      try {
        await File(scrambledPath).delete();
      } catch (_) {}
      rethrow;
    }

    final record = VaultFileRecord(
      id: id,
      originalName: originalName,
      originalPath: originalPath,
      scrambledPath: scrambledPath,
      size: size,
      lockedAt: DateTime.now().toIso8601String(),
      isInPlace: inPlace,
      isFolder: isFolder,
    );
    final records = await loadRecords(vault);
    records.add(record);
    await saveRecords(vault, records);

    await file.delete();
    return record;
  }

  /// Zips the folder (stored, no compression, streamed from disk), then locks the zip.
  static Future<VaultFileRecord> lockDirectory({
    required Directory directory,
    required VaultKey vault,
    required bool inPlace,
  }) async {
    if (!await directory.exists()) {
      throw Exception('Directory does not exist: ${directory.path}');
    }
    final originalPath = directory.path;
    final originalName = p.basename(originalPath);

    final entries = await directory.list(recursive: true, followLinks: false).toList();
    for (final e in entries) {
      // Files already in the vault (locked in place) would vanish from the list
      if (e is File && p.extension(e.path) == '.nfv') {
        throw Exception('"$originalName" holds files that are already in the vault; restore them first');
      }
      // Links can't be stored, and deleting the folder would lose them
      if (e is Link) throw Exception('"$originalName" contains links (${p.basename(e.path)}), which the vault can\'t store');
    }

    final tempDir = await getTemporaryDirectory();
    final zipPath = p.join(tempDir.path, 'temp_vault_zip_${_newId()}.zip');
    try {
      final encoder = ZipFileEncoder();
      encoder.create(zipPath, level: ZipFileEncoder.STORE);
      try {
        for (final entity in entries) {
          final rel = p.relative(entity.path, from: p.dirname(originalPath)).replaceAll('\\', '/');
          if (entity is File) {
            await encoder.addFile(entity, rel, ZipFileEncoder.STORE);
          } else if (entity is Directory) {
            encoder.addArchiveFile(ArchiveFile('$rel/', 0, null)..isFile = false);
          }
        }
      } finally {
        await encoder.close();
      }

      final record = await lockFile(
        file: File(zipPath),
        vault: vault,
        inPlace: inPlace,
        customName: originalName,
        customPath: originalPath,
        isFolder: true,
      );

      // Delete exactly what went into the zip; anything added meanwhile stays
      for (final e in entries.whereType<File>()) {
        try {
          await e.delete();
        } catch (_) {}
      }
      final dirs = entries.whereType<Directory>().toList()
        ..sort((a, b) => b.path.length.compareTo(a.path.length)); // deepest first
      for (final d in [...dirs, if (!inPlace) directory]) {
        try {
          await d.delete(); // only if empty
        } catch (_) {}
      }
      return record;
    } finally {
      try {
        final zip = File(zipPath);
        if (await zip.exists()) await zip.delete();
      } catch (_) {}
    }
  }

  /// Restores a file or folder to where it was locked from. If something
  /// already exists there, restores next to it as "name (1)".
  static Future<String> unlockFile({
    required VaultFileRecord record,
    required VaultKey vault,
  }) async {
    final scrambled = File(record.scrambledPath);
    if (!await scrambled.exists()) {
      throw Exception('Vault file not found: ${record.scrambledPath}');
    }
    if (await _isV1(record.scrambledPath)) {
      throw Exception('This file still uses the old format; reopen the vault to convert it');
    }

    // Decrypted under a hidden name next to the target first, then renamed:
    // nothing existing is overwritten, and a half-written copy left by a
    // crash is removed by [cleanupRestoreLeftovers]
    final parent = p.dirname(record.originalPath);
    await Directory(parent).create(recursive: true);
    final staging = _stagingPath(record);
    String restoredPath;
    if (record.isFolder) {
      final tempDir = await getTemporaryDirectory();
      final zipPath = p.join(tempDir.path, 'temp_vault_${_newId()}.zip');
      try {
        await _channel.invokeMethod('decryptFile', {'key': vault.key, 'src': record.scrambledPath, 'dst': zipPath});
        await extractFileToDisk(zipPath, staging);
      } finally {
        try {
          await File(zipPath).delete();
        } catch (_) {}
      }
      // The zip holds one top folder (the original's name); none if it was empty
      await Directory(staging).create(recursive: true);
      final top = Directory(staging).listSync();
      if (top.length > 1 || (top.isNotEmpty && top.first is! Directory)) throw Exception('Unexpected folder archive');
      final extracted = top.isEmpty ? await Directory(p.join(staging, record.originalName)).create() : top.first as Directory;
      if (record.isInPlace && await Directory(record.originalPath).exists()) {
        // The folder is still there (it held the locked copy): move the content in
        for (final child in extracted.listSync()) {
          await child.rename(_freePath(p.join(record.originalPath, p.basename(child.path))));
        }
        restoredPath = record.originalPath;
      } else {
        restoredPath = _freePath(record.originalPath);
        await extracted.rename(restoredPath);
      }
      await Directory(staging).delete(recursive: true);
    } else {
      await _channel.invokeMethod('decryptFile', {'key': vault.key, 'src': record.scrambledPath, 'dst': staging});
      restoredPath = _freePath(record.originalPath);
      await File(staging).rename(restoredPath);
    }

    await scrambled.delete();
    final records = await loadRecords(vault);
    records.removeWhere((e) => e.id == record.id);
    await saveRecords(vault, records);
    return restoredPath;
  }

  static String _stagingPath(VaultFileRecord r) => p.join(p.dirname(r.originalPath), '.vault_restoring_${r.id}');

  /// Removes half-restored copies left by a crash mid-restore (their record
  /// is still in the vault, so nothing is lost).
  static Future<void> cleanupRestoreLeftovers(List<VaultFileRecord> records) async {
    for (final r in records) {
      for (final path in [_stagingPath(r), '${_stagingPath(r)}.part']) {
        try {
          final type = FileSystemEntity.typeSync(path, followLinks: false);
          if (type == FileSystemEntityType.directory) {
            await Directory(path).delete(recursive: true);
          } else if (type != FileSystemEntityType.notFound) {
            await File(path).delete();
          }
        } catch (_) {}
      }
    }
  }

  static String _freePath(String path) {
    if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) return path;
    final dir = p.dirname(path);
    final ext = p.extension(path);
    final base = p.basenameWithoutExtension(path);
    for (var i = 1;; i++) {
      final candidate = p.join(dir, '$base ($i)$ext');
      if (FileSystemEntity.typeSync(candidate) == FileSystemEntityType.notFound) return candidate;
    }
  }

  static Future<void> deleteRecord(VaultKey vault, VaultFileRecord record) async {
    final file = File(record.scrambledPath);
    if (await file.exists()) await file.delete();
    final records = await loadRecords(vault);
    records.removeWhere((e) => e.id == record.id);
    await saveRecords(vault, records);
  }

  /// Deletes decrypted temp copies left in the cache (viewer killed mid-view,
  /// or files handed to another app). Called when the vault opens and closes.
  static Future<void> cleanupTemporaryFiles() async {
    try {
      final cacheDir = await getTemporaryDirectory();
      await for (final e in cacheDir.list(followLinks: false)) {
        if (e is File && p.basename(e.path).startsWith('temp_vault_')) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Decrypts to the app's private cache for viewing.
  static Future<File> decryptTemporary({
    required VaultFileRecord record,
    required VaultKey vault,
  }) async {
    if (!await File(record.scrambledPath).exists()) {
      throw Exception('Vault file not found');
    }
    final cacheDir = await getTemporaryDirectory();
    final extension = record.isFolder ? '.zip' : '';
    final tempFile = File(p.join(cacheDir.path, 'temp_vault_${record.id}_${record.originalName}$extension'));
    await _channel.invokeMethod('decryptFile', {'key': vault.key, 'src': record.scrambledPath, 'dst': tempFile.path});
    return tempFile;
  }
}
