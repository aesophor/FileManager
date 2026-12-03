// Secure Vault bookkeeping: locking, unlocking, folders, the old PIN format's
// migration and passphrase changes. The native crypto (VaultBridge.kt, tested
// separately on the JVM) is replaced by a fake that copies bytes behind a
// readable header, so only the Dart side is exercised here.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nfile/services/vault_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakePaths extends PathProviderPlatform {
  final String root;
  _FakePaths(this.root);
  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(root, 'docs');
  @override
  Future<String?> getTemporaryPath() async => p.join(root, 'cache');
}

const _magicV2 = 'NFILE_VAULT_V2';
final _key = Uint8List.fromList(List.filled(32, 7));
/// 80 bytes, like the real key block
Uint8List _block(String pass) => Uint8List(80)..setAll(0, utf8.encode('KB:$pass'));
String _blockPass(Uint8List b) => utf8.decode(b.takeWhile((x) => x != 0).toList()).substring(3);

/// Fake V2 file: magic | metaLen(4) | meta | data
Future<void> _writeFake(String dst, String meta, List<int> data) async {
  final m = utf8.encode(meta);
  final b = BytesBuilder()
    ..add(ascii.encode(_magicV2))
    ..add([m.length >> 24, m.length >> 16 & 255, m.length >> 8 & 255, m.length & 255])
    ..add(m)
    ..add(data);
  await File(dst).writeAsBytes(b.toBytes());
}

(String, Uint8List) _readFake(String src) {
  final b = File(src).readAsBytesSync();
  if (ascii.decode(b.sublist(0, 14), allowInvalid: true) != _magicV2) {
    throw PlatformException(code: 'VAULT_ERROR', message: 'Not a vault file');
  }
  final len = b[14] << 24 | b[15] << 16 | b[16] << 8 | b[17];
  return (utf8.decode(b.sublist(18, 18 + len)), b.sublist(18 + len));
}

/// Writes a file in the old PIN format, the way the old Dart code did
void _writeV1(String path, String pin, Map<String, dynamic> meta, List<int> data) {
  final h = sha256.convert(utf8.encode(pin)).bytes;
  List<int> xor(List<int> b) => [for (var i = 0; i < b.length; i++) b[i] ^ (h[i % 32] ^ (i & 0xFF))];
  final m = xor(utf8.encode(jsonEncode(meta)));
  final n = data.length < 8192 ? data.length : 8192;
  File(path).writeAsBytesSync([
    ...ascii.encode('NFILE_VAULT_V1'),
    m.length >> 24, m.length >> 16 & 255, m.length >> 8 & 255, m.length & 255,
    ...m,
    ...xor(data.sublist(0, n)),
    ...data.sublist(n),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  final setKeyBlockCalls = <String>[];
  var failMigrationFor = <String>{};

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vault_test');
    await Directory(p.join(root.path, 'cache')).create();
    await Directory(p.join(root.path, 'docs')).create();
    PathProviderPlatform.instance = _FakePaths(root.path);
    SharedPreferences.setMockInitialValues({});
    setKeyBlockCalls.clear();
    failMigrationFor = {};

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.aesophor.filemanager/vault'),
      (call) async {
        final a = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
        switch (call.method) {
          case 'createKey':
            return {'key': _key, 'keyBlock': _block(a['passphrase'])};
          case 'wrapKey':
            return _block(a['passphrase']);
          case 'unwrapKey':
            if (_blockPass(a['keyBlock']) == a['passphrase']) return _key;
            throw PlatformException(code: 'BAD_KEY');
          case 'seal':
            return Uint8List.fromList([42, ...a['data'] as Uint8List]);
          case 'open':
            final d = a['data'] as Uint8List;
            if (d.first != 42) throw PlatformException(code: 'BAD_KEY');
            return d.sublist(1);
          case 'encryptFile':
            await _writeFake(a['dst'], a['meta'], await File(a['src']).readAsBytes());
            return null;
          case 'verifyFile':
            _readFake(a['src']);
            return null;
          case 'decryptFile':
            final (meta, data) = _readFake(a['src']);
            await File(a['dst']).writeAsBytes(data);
            return meta;
          case 'setKeyBlock':
            setKeyBlockCalls.add(a['path']);
            return null;
          case 'migrateV1':
            if (failMigrationFor.contains(a['src'])) throw PlatformException(code: 'VAULT_ERROR', message: 'boom');
            // Undo the old XOR the way VaultBridge does
            final b = File(a['src']).readAsBytesSync();
            final h = sha256.convert(utf8.encode(a['pin'])).bytes;
            int k(int i) => h[i % 32] ^ (i & 0xFF);
            final len = b[14] << 24 | b[15] << 16 | b[16] << 8 | b[17];
            final meta = utf8.decode([for (var i = 0; i < len; i++) b[18 + i] ^ k(i)]);
            final data = b.sublist(18 + len);
            for (var i = 0; i < data.length && i < 8192; i++) {
              data[i] ^= k(i);
            }
            await _writeFake(a['dst'], meta, data);
            return meta;
          case 'setSecure':
            return null;
        }
        throw MissingPluginException(call.method);
      },
    );
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('create, lock (sandbox + in place), unlock, wrong passphrase', () async {
    expect(await VaultService.state(), VaultState.none);
    final vault = await VaultService.create('correct horse');
    expect(await VaultService.state(), VaultState.passphrase);
    await expectLater(VaultService.unlock('nope'), throwsA(isA<WrongPassphraseException>()));
    final again = await VaultService.unlock('correct horse');
    expect(again.key, vault.key);

    final docs = await Directory(p.join(root.path, 'files')).create();
    final a = File(p.join(docs.path, 'a.txt'))..writeAsStringSync('alpha');
    final b = File(p.join(docs.path, 'b.txt'))..writeAsStringSync('beta');
    final ra = await VaultService.lockFile(file: a, vault: vault, inPlace: false);
    final rb = await VaultService.lockFile(file: b, vault: vault, inPlace: true);
    expect(a.existsSync() || b.existsSync(), isFalse);
    expect(ra.scrambledPath, isNot(rb.scrambledPath));
    expect(p.dirname(rb.scrambledPath), docs.path);
    expect(p.basename(rb.scrambledPath), startsWith('.vault_'));

    // The list on disk: the wrapped key, then the sealed (not plain) JSON
    final listFile = File(p.join(root.path, 'docs', 'vault', 'records.bin'));
    final listBytes = listFile.readAsBytesSync();
    expect(utf8.decode(listBytes.sublist(0, 16)), 'KB:correct horse');
    expect((await VaultService.loadRecords(vault)).map((r) => r.originalName), ['a.txt', 'b.txt']);

    // Preview
    final tmp = await VaultService.decryptTemporary(record: ra, vault: vault);
    expect(tmp.readAsStringSync(), 'alpha');
    await VaultService.cleanupTemporaryFiles();
    expect(tmp.existsSync(), isFalse);

    // Restore; something new took the old name meanwhile -> "a (1).txt"
    File(p.join(docs.path, 'a.txt')).writeAsStringSync('new a');
    final restored = await VaultService.unlockFile(record: ra, vault: vault);
    expect(p.basename(restored), 'a (1).txt');
    expect(File(restored).readAsStringSync(), 'alpha');
    expect(File(p.join(docs.path, 'a.txt')).readAsStringSync(), 'new a');
    expect(File(ra.scrambledPath).existsSync(), isFalse);
    await VaultService.unlockFile(record: rb, vault: vault);
    expect(b.readAsStringSync(), 'beta');
    expect(await VaultService.loadRecords(vault), isEmpty);
  });

  test('ids stay unique when many files are locked at once', () async {
    final vault = await VaultService.create('correct horse');
    final dir = await Directory(p.join(root.path, 'many')).create();
    final paths = <String>{};
    for (var i = 0; i < 30; i++) {
      final f = File(p.join(dir.path, 'f$i'))..writeAsStringSync('$i');
      paths.add((await VaultService.lockFile(file: f, vault: vault, inPlace: false)).scrambledPath);
    }
    expect(paths.length, 30);
  });

  test('folders: sandbox and in place, empty subfolders kept', () async {
    final vault = await VaultService.create('correct horse');
    for (final inPlace in [false, true]) {
      final dir = Directory(p.join(root.path, 'Photos$inPlace'));
      File(p.join(dir.path, 'x', 'one.jpg'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.generate(100000, (i) => i % 251));
      File(p.join(dir.path, 'two.txt')).writeAsStringSync('two');
      Directory(p.join(dir.path, 'empty')).createSync();

      final r = await VaultService.lockDirectory(directory: dir, vault: vault, inPlace: inPlace);
      expect(r.isFolder, isTrue);
      if (inPlace) {
        expect(dir.listSync().map((e) => e.path), [r.scrambledPath]);
      } else {
        expect(dir.existsSync(), isFalse);
      }
      expect(Directory(p.join(root.path, 'cache')).listSync(), isEmpty, reason: 'temp zip removed');

      await VaultService.unlockFile(record: r, vault: vault);
      expect(File(p.join(dir.path, 'x', 'one.jpg')).readAsBytesSync(), List.generate(100000, (i) => i % 251));
      expect(File(p.join(dir.path, 'two.txt')).readAsStringSync(), 'two');
      expect(Directory(p.join(dir.path, 'empty')).existsSync(), isTrue);
      expect(File(r.scrambledPath).existsSync(), isFalse);
    }
  });

  test('a folder holding vault files is refused and left alone', () async {
    final vault = await VaultService.create('correct horse');
    final dir = await Directory(p.join(root.path, 'Mixed')).create();
    final inner = File(p.join(dir.path, 'secret.txt'))..writeAsStringSync('s');
    final r = await VaultService.lockFile(file: inner, vault: vault, inPlace: true);
    File(p.join(dir.path, 'other.txt')).writeAsStringSync('o');
    await expectLater(VaultService.lockDirectory(directory: dir, vault: vault, inPlace: false), throwsException);
    expect(File(r.scrambledPath).existsSync(), isTrue);
    expect(File(p.join(dir.path, 'other.txt')).existsSync(), isTrue);
  });

  test('old PIN vault: upgrade re-encrypts files, retries failures, then forgets the PIN', () async {
    final docs = await Directory(p.join(root.path, 'files')).create();
    final vaultDir = await Directory(p.join(root.path, 'docs', 'vault')).create(recursive: true);
    final data1 = List.generate(20000, (i) => i * 7 % 256);
    final data2 = utf8.encode('short');
    final f1 = p.join(vaultDir.path, 'vault_1.nfv');
    final f2 = p.join(docs.path, '.vault_2.nfv');
    _writeV1(f1, '1234', {'name': 'big.bin', 'path': '/x/big.bin', 'size': data1.length, 'timestamp': '1', 'isFolder': false}, data1);
    _writeV1(f2, '1234', {'name': 's.txt', 'path': p.join(docs.path, 's.txt'), 'size': data2.length, 'timestamp': '2', 'isFolder': false}, data2);
    File(p.join(vaultDir.path, 'metadata.json')).writeAsStringSync(jsonEncode([
      {'id': '1', 'originalName': 'big.bin', 'originalPath': '/x/big.bin', 'scrambledPath': f1, 'size': data1.length, 'lockedAt': 't', 'isInPlace': false},
      {'id': '2', 'originalName': 's.txt', 'originalPath': p.join(docs.path, 's.txt'), 'scrambledPath': f2, 'size': data2.length, 'lockedAt': 't', 'isInPlace': true},
    ]));
    final salt = 'salt';
    SharedPreferences.setMockInitialValues({
      'vault_salt': salt,
      'vault_password_hash': sha256.convert(utf8.encode('1234$salt')).toString(),
    });

    expect(await VaultService.state(), VaultState.legacyPin);
    expect(await VaultService.verifyLegacyPin('0000'), isFalse);
    expect(await VaultService.verifyLegacyPin('1234'), isTrue);

    final vault = await VaultService.upgradeFromPin('1234', 'new passphrase');
    expect(await VaultService.state(), VaultState.passphrase);

    // First run: one file fails and stays in the old format
    failMigrationFor = {f2};
    expect(await VaultService.migrateOldFiles(vault), 1);
    expect(File('$f2.v2').existsSync(), isFalse, reason: 'no leftover temp file');
    expect(File(p.join(vaultDir.path, 'metadata.json')).existsSync(), isFalse, reason: 'list now sealed');
    expect(await VaultService.hasOldFiles(), isTrue);
    await expectLater(VaultService.unlockFile(record: (await VaultService.loadRecords(vault))[1], vault: vault), throwsException);

    // Next unlock: retried and done
    failMigrationFor = {};
    final v2 = await VaultService.unlock('new passphrase');
    expect(await VaultService.migrateOldFiles(v2), 0);
    expect(await VaultService.hasOldFiles(), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((k) => k.startsWith('vault_')), {'vault_key_block'});

    final recs = await VaultService.loadRecords(v2);
    final tmp = await VaultService.decryptTemporary(record: recs[0], vault: v2);
    expect(tmp.readAsBytesSync(), data1);
    final restored = await VaultService.unlockFile(record: recs[1], vault: v2);
    expect(File(restored).readAsBytesSync(), data2);
  });

  test('change passphrase needs the current one and updates every file', () async {
    final vault = await VaultService.create('first passphrase');
    final dir = await Directory(p.join(root.path, 'files')).create();
    final r1 = await VaultService.lockFile(file: File(p.join(dir.path, 'a'))..writeAsStringSync('a'), vault: vault, inPlace: true);
    final r2 = await VaultService.lockFile(file: File(p.join(dir.path, 'b'))..writeAsStringSync('b'), vault: vault, inPlace: false);

    await expectLater(VaultService.changePassphrase(vault, 'wrong', 'second passphrase'), throwsA(isA<WrongPassphraseException>()));
    final updated = await VaultService.changePassphrase(vault, 'first passphrase', 'second passphrase');
    expect(setKeyBlockCalls, unorderedEquals([r1.scrambledPath, r2.scrambledPath]));
    await expectLater(VaultService.unlock('first passphrase'), throwsA(isA<WrongPassphraseException>()));
    expect((await VaultService.unlock('second passphrase')).key, updated.key);
  });

  test('settings lost: the key comes back from the file list', () async {
    final vault = await VaultService.create('correct horse');
    final f = File(p.join(root.path, 'x.txt'))..writeAsStringSync('x');
    await VaultService.lockFile(file: f, vault: vault, inPlace: false);
    SharedPreferences.setMockInitialValues({}); // prefs wiped
    expect(await VaultService.state(), VaultState.passphrase);
    await expectLater(VaultService.create('other'), throwsStateError);
    final back = await VaultService.unlock('correct horse');
    expect((await VaultService.loadRecords(back)).single.originalName, 'x.txt');
  });

  test('restoring never overwrites; crash leftovers are cleaned up', () async {
    final vault = await VaultService.create('correct horse');
    // Sandbox folder; meanwhile a new folder with the same name appeared
    final dir = Directory(p.join(root.path, 'Photos'));
    File(p.join(dir.path, 'a.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old a');
    final r = await VaultService.lockDirectory(directory: dir, vault: vault, inPlace: false);
    File(p.join(dir.path, 'a.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('new a');
    final restored = await VaultService.unlockFile(record: r, vault: vault);
    expect(p.basename(restored), 'Photos (1)');
    expect(File(p.join(restored, 'a.jpg')).readAsStringSync(), 'old a');
    expect(File(p.join(dir.path, 'a.jpg')).readAsStringSync(), 'new a');

    // In place folder that gained a same-named file
    final dir2 = Directory(p.join(root.path, 'Docs'));
    File(p.join(dir2.path, 'n.txt'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old n');
    final r2 = await VaultService.lockDirectory(directory: dir2, vault: vault, inPlace: true);
    File(p.join(dir2.path, 'n.txt')).writeAsStringSync('new n');
    await VaultService.unlockFile(record: r2, vault: vault);
    expect(File(p.join(dir2.path, 'n.txt')).readAsStringSync(), 'new n');
    expect(File(p.join(dir2.path, 'n (1).txt')).readAsStringSync(), 'old n');
    expect(root.listSync(recursive: true).where((e) => p.basename(e.path).startsWith('.vault_restoring')), isEmpty);

    // A restore killed half-way leaves a hidden staging copy: removed on next load
    final f = File(p.join(root.path, 'q.txt'))..writeAsStringSync('q');
    final r3 = await VaultService.lockFile(file: f, vault: vault, inPlace: false);
    final leftover = File(p.join(root.path, '.vault_restoring_${r3.id}.part'))..writeAsStringSync('partial');
    await VaultService.cleanupRestoreLeftovers(await VaultService.loadRecords(vault));
    expect(leftover.existsSync(), isFalse);
  });

  test('folder with a link is refused; only zipped files are deleted', () async {
    final vault = await VaultService.create('correct horse');
    final dir = Directory(p.join(root.path, 'L'));
    File(p.join(dir.path, 'a'))
      ..createSync(recursive: true)
      ..writeAsStringSync('a');
    Link(p.join(dir.path, 'ln')).createSync(p.join(dir.path, 'a'));
    await expectLater(VaultService.lockDirectory(directory: dir, vault: vault, inPlace: false), throwsException);
    expect(File(p.join(dir.path, 'a')).existsSync(), isTrue);
  });

  test('old file missing during migration keeps the PIN', () async {
    final vaultDir = await Directory(p.join(root.path, 'docs', 'vault')).create(recursive: true);
    File(p.join(vaultDir.path, 'metadata.json')).writeAsStringSync(jsonEncode([
      {'id': '1', 'originalName': 'gone', 'originalPath': '/sd/gone', 'scrambledPath': '/sd/.vault_1.nfv', 'size': 1, 'lockedAt': 't', 'isInPlace': true},
    ]));
    SharedPreferences.setMockInitialValues({
      'vault_salt': 's',
      'vault_password_hash': sha256.convert(utf8.encode('1234s')).toString(),
    });
    final vault = await VaultService.upgradeFromPin('1234', 'new passphrase');
    expect(await VaultService.migrateOldFiles(vault), 1);
    expect(await VaultService.hasOldFiles(), isTrue);
  });

  test('the service itself refuses tries during the delay', () async {
    await VaultService.create('correct horse');
    for (var i = 0; i < 5; i++) {
      await VaultService.recordFailure();
    }
    await expectLater(VaultService.unlock('correct horse'), throwsA(isA<VaultLockedException>()));
    await expectLater(VaultService.verifyLegacyPin('1234'), throwsA(isA<VaultLockedException>()));
  });

  test('wrong tries: 4 free, then a growing wait; success resets', () async {
    for (var i = 0; i < 4; i++) {
      expect(await VaultService.recordFailure(), Duration.zero);
    }
    expect(await VaultService.recordFailure(), const Duration(seconds: 30));
    expect(await VaultService.lockoutRemaining(), greaterThan(const Duration(seconds: 25)));
    expect(await VaultService.recordFailure(), const Duration(seconds: 60));
    await VaultService.recordSuccess();
    expect(await VaultService.lockoutRemaining(), Duration.zero);
    expect(await VaultService.recordFailure(), Duration.zero);
  });
}
