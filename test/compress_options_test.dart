import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/archive_service.dart';
import 'package:nfile/services/background_archive_service.dart';
import 'package:path/path.dart' as p;

/// Runs the background compression job (same code as the Compress dialog) and
/// returns the final status message.
Future<Map<String, dynamic>> runJob(Map<String, dynamic> args) async {
  final port = ReceivePort();
  await Isolate.spawn(BackgroundArchiveService.compressIsolateTaskForTest, {...args, 'sendPort': port.sendPort});
  await for (final m in port) {
    final msg = m as Map<String, dynamic>;
    if (msg['status'] == 'completed' || msg['status'] == 'error') {
      port.close();
      return msg;
    }
  }
  throw StateError('no result');
}

bool has7z() {
  try {
    return Process.runSync('7z', ['i']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// `7z t` with [password]: true when the archive tests OK.
bool sevenZipTest(String archive, String password) =>
    Process.runSync('7z', ['t', '-p$password', archive]).stdout.toString().contains('Everything is Ok');

void main() {
  late Directory tmp;
  late Directory src;
  final rnd = Random(7);
  final big = List<int>.generate(3 * 1024 * 1024, (_) => rnd.nextInt(256));

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('compress_opts');
    src = Directory(p.join(tmp.path, 'src'))..createSync();
    Directory(p.join(src.path, 'a')).createSync();
    File(p.join(src.path, 'a', 'x.txt')).writeAsStringSync('inside a');
    File(p.join(src.path, 'a', 'big.bin')).writeAsBytesSync(big);
    File(p.join(src.path, 'a.txt')).writeAsStringSync('file a');
    File(p.join(src.path, 'b.txt')).writeAsStringSync('file b');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('ZIP password is applied (AES) and required', () async {
    final dest = p.join(tmp.path, 'secret.zip');
    final r = await runJob({
      'sourcePaths': [p.join(src.path, 'a')],
      'destinationPath': dest,
      'format': 'zip',
      'level': 6,
      'deleteSource': false,
      'password': 'pw1',
    });
    expect(r['status'], 'completed');
    final zip = ZipDecoder().decodeBytes(File(dest).readAsBytesSync(), password: 'pw1');
    final x = zip.files.firstWhere((f) => f.name.endsWith('x.txt'));
    expect(String.fromCharCodes(x.content as List<int>), 'inside a');
    expect(zip.files.firstWhere((f) => f.name.endsWith('big.bin')).content, big);
    if (has7z()) {
      expect(sevenZipTest(dest, 'pw1'), isTrue, reason: 'right password');
      expect(sevenZipTest(dest, 'wrong'), isFalse, reason: 'wrong password must fail');
    }
  });

  test('no password: plain ZIP', () async {
    final dest = p.join(tmp.path, 'plain.zip');
    final r = await runJob({
      'sourcePaths': [p.join(src.path, 'a.txt')],
      'destinationPath': dest,
      'format': 'zip',
      'level': 6,
      'deleteSource': false,
      'password': '',
    });
    expect(r['status'], 'completed');
    final zip = ZipDecoder().decodeBytes(File(dest).readAsBytesSync());
    expect(String.fromCharCodes(zip.files.single.content as List<int>), 'file a');
  });

  test('split size cuts the archive into .001, .002, ... and removes stale parts', () async {
    final dest = p.join(tmp.path, 'parts.zip');
    for (var i = 1; i <= 6; i++) {
      File('$dest.00$i').writeAsStringSync('stale');
    }
    final r = await runJob({
      'sourcePaths': [p.join(src.path, 'a')],
      'destinationPath': dest,
      'format': 'zip',
      'level': 0,
      'deleteSource': false,
      'splitSizeMB': 1,
    });
    expect(r['status'], 'completed');
    expect(File(dest).existsSync(), isFalse);
    final parts = [for (var i = 1; i <= 4; i++) File('$dest.00$i')];
    expect(parts.every((f) => f.existsSync()), isTrue);
    expect(parts.take(3).every((f) => f.lengthSync() == 1024 * 1024), isTrue);
    expect(File('$dest.005').existsSync(), isFalse);
    expect(File('$dest.006').existsSync(), isFalse);
    // Joined back, it's the ZIP
    final joined = [for (final f in parts) ...f.readAsBytesSync()];
    final zip = ZipDecoder().decodeBytes(joined);
    expect(zip.files.firstWhere((f) => f.name.endsWith('big.bin')).content, big);
    if (has7z()) {
      final j = File(p.join(tmp.path, 'joined.zip'))..writeAsBytesSync(joined);
      expect(sevenZipTest(j.path, ''), isTrue);
    }
  });

  test('separate archives: one per item, clashing names made unique, sources deleted after', () async {
    final dest = p.join(tmp.path, 'out', 'Archive.zip');
    Directory(p.dirname(dest)).createSync();
    final sources = [p.join(src.path, 'a'), p.join(src.path, 'a.txt'), p.join(src.path, 'b.txt')];
    final r = await runJob({
      'sourcePaths': sources,
      'destinationPath': dest,
      'format': 'zip',
      'level': 6,
      'deleteSource': true,
      'separateArchives': true,
    });
    expect(r['status'], 'completed');
    final names = Directory(p.dirname(dest)).listSync().map((e) => p.basename(e.path)).toSet();
    expect(names, {'a.zip', 'a (2).zip', 'b.zip'});
    final aTxt = ZipDecoder().decodeBytes(File(p.join(p.dirname(dest), 'a (2).zip')).readAsBytesSync());
    expect(aTxt.files.single.name, 'a.txt');
    expect(sources.every((s) => FileSystemEntity.typeSync(s) == FileSystemEntityType.notFound), isTrue);
  });

  test('an error keeps the sources', () async {
    final r = await runJob({
      'sourcePaths': [p.join(src.path, 'a'), p.join(src.path, 'missing')],
      'destinationPath': p.join(tmp.path, 'x.zip'),
      'format': 'nope',
      'level': 6,
      'deleteSource': true,
    });
    expect(r['status'], 'error');
    expect(Directory(p.join(src.path, 'a')).existsSync(), isTrue);
  });

  test('drag & drop path (ArchiveService) applies the password too', () async {
    await ArchiveService.createArchive(
      sourcePaths: [p.join(src.path, 'b.txt')],
      destinationDir: tmp.path,
      archiveName: 'dd',
      format: 'zip',
      compressionLevel: 6,
      password: 'pw2',
      deleteSource: false,
      separateArchives: false,
    );
    final dest = p.join(tmp.path, 'dd.zip');
    final zip = ZipDecoder().decodeBytes(File(dest).readAsBytesSync(), password: 'pw2');
    expect(String.fromCharCodes(zip.files.single.content as List<int>), 'file b');
    if (has7z()) expect(sevenZipTest(dest, 'wrong'), isFalse);
  });
}
