import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_zstd/just_zstd.dart';
import 'package:nfile/services/archive_service.dart';
import 'package:nfile/services/background_archive_service.dart';
import 'package:nfile/services/native_archive_service.dart';
import 'package:path/path.dart' as p;

// Archives are written natively (libarchive, Android only): here the channel is
// faked, so these cover what Dart decides (jobs, names, options, when the
// sources go) and that the Dart readers open what libarchive writes (made with
// the host's bsdtar, which is libarchive too).

bool hasBsdtar() {
  try {
    return Process.runSync('bsdtar', ['--version']).stdout.toString().contains('libarchive');
  } catch (_) {
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.aesophor.filemanager/archive');

  late Directory tmp;
  late Directory src;
  // create calls seen by the fake channel; [failOn]: destination that fails
  final calls = <Map<String, dynamic>>[];
  String? failOn;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('compress_opts');
    src = Directory(p.join(tmp.path, 'src'))..createSync();
    Directory(p.join(src.path, 'a')).createSync();
    File(p.join(src.path, 'a', 'x.txt')).writeAsStringSync('inside a');
    File(p.join(src.path, 'a.txt')).writeAsStringSync('file a');
    File(p.join(src.path, 'b.txt')).writeAsStringSync('file b');
    calls.clear();
    failOn = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'create') return null;
      final args = Map<String, dynamic>.from(call.arguments as Map);
      calls.add(args);
      if (args['path'] == failOn) throw PlatformException(code: 'WRITE_FAILED', message: 'disk full');
      File(args['path'] as String).writeAsStringSync('archive');
      return [args['path']];
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    tmp.deleteSync(recursive: true);
  });

  test('every format the dialog offers is written natively', () {
    for (final f in ['zip', '7z', 'tar', 'tar.gz', 'tar.bz2', 'tar.lz4', 'tar.zst']) {
      expect(NativeArchiveService.canCreate(f), isTrue, reason: f);
    }
    expect(NativeArchiveService.canCreate('rar'), isFalse);
  });

  test('one archive: format, level, password and split size reach the writer', () async {
    await ArchiveService.createArchive(
      sourcePaths: [p.join(src.path, 'a'), p.join(src.path, 'b.txt')],
      destinationDir: tmp.path,
      archiveName: 'dd',
      format: 'zip',
      compressionLevel: 6,
      password: 'pw2',
      splitSizeMB: 3,
      deleteSource: false,
      separateArchives: false,
    );
    expect(calls, hasLength(1));
    expect(calls.single['path'], p.join(tmp.path, 'dd.zip'));
    expect(calls.single['sources'], [p.join(src.path, 'a'), p.join(src.path, 'b.txt')]);
    expect(calls.single['format'], 'zip');
    expect(calls.single['level'], 6);
    expect(calls.single['password'], 'pw2');
    expect(calls.single['splitBytes'], 3 * 1024 * 1024);
    expect(Directory(p.join(src.path, 'a')).existsSync(), isTrue);
  });

  test('a password only goes with ZIP; no password or split: null', () async {
    await ArchiveService.createArchive(
      sourcePaths: [p.join(src.path, 'b.txt')],
      destinationDir: tmp.path,
      archiveName: 't',
      format: 'tar.gz',
      compressionLevel: 9,
      password: 'ignored',
      deleteSource: false,
      separateArchives: false,
    );
    await ArchiveService.createArchive(
      sourcePaths: [p.join(src.path, 'b.txt')],
      destinationDir: tmp.path,
      archiveName: 'z',
      format: 'zip',
      compressionLevel: 0,
      password: '',
      splitSizeMB: 0,
      deleteSource: false,
      separateArchives: false,
    );
    expect(calls[0]['format'], 'tar.gz');
    expect(calls[0]['password'], isNull);
    expect(calls[1]['password'], isNull);
    expect(calls[1]['splitBytes'], isNull);
  });

  test('separate archives: one per item, clashing names made unique, sources deleted after', () async {
    final out = Directory(p.join(tmp.path, 'out'))..createSync();
    final sources = [p.join(src.path, 'a'), p.join(src.path, 'a.txt'), p.join(src.path, 'b.txt')];
    await ArchiveService.createArchive(
      sourcePaths: sources,
      destinationDir: out.path,
      archiveName: 'Archive',
      format: 'zip',
      compressionLevel: 6,
      deleteSource: true,
      separateArchives: true,
    );
    expect(calls.map((c) => p.basename(c['path'] as String)), ['a.zip', 'a (2).zip', 'b.zip']);
    expect(calls.map((c) => c['sources']), [
      [sources[0]],
      [sources[1]],
      [sources[2]],
    ]);
    expect(sources.every((s) => FileSystemEntity.typeSync(s) == FileSystemEntityType.notFound), isTrue);
  });

  test('an archive that fails keeps every source', () async {
    final out = Directory(p.join(tmp.path, 'out'))..createSync();
    final sources = [p.join(src.path, 'a.txt'), p.join(src.path, 'b.txt')];
    failOn = p.join(out.path, 'b.zip');
    await expectLater(
      ArchiveService.createArchive(
        sourcePaths: sources,
        destinationDir: out.path,
        archiveName: 'Archive',
        format: 'zip',
        compressionLevel: 6,
        deleteSource: true,
        separateArchives: true,
      ),
      throwsA(isA<NativeArchiveException>().having((e) => e.message, 'message', 'disk full')),
    );
    expect(sources.every((s) => File(s).existsSync()), isTrue);
  });

  test('an unknown format fails before anything is written or deleted', () async {
    await expectLater(
      ArchiveService.createArchive(
        sourcePaths: [p.join(src.path, 'a')],
        destinationDir: tmp.path,
        archiveName: 'x',
        format: 'nope',
        compressionLevel: 6,
        deleteSource: true,
        separateArchives: false,
      ),
      throwsUnsupportedError,
    );
    expect(calls, isEmpty);
    expect(Directory(p.join(src.path, 'a')).existsSync(), isTrue);
  });

  test('compress jobs: one archive unless separate with several items', () {
    final dest = p.join(tmp.path, 'Archive.7z');
    final one = [p.join(src.path, 'a')];
    expect(BackgroundArchiveService.compressJobs(one, dest, '7z', true), [(one, dest)]);
    final two = [p.join(src.path, 'a'), p.join(src.path, 'b.txt')];
    expect(BackgroundArchiveService.compressJobs(two, dest, '7z', false), [(two, dest)]);
    expect(BackgroundArchiveService.compressJobs(two, dest, 'tar.gz', true).map((j) => p.basename(j.$2)),
        ['a.tar.gz', 'b.tar.gz']);
  });

  test('Compress never writes onto an existing file (it may be a source)', () {
    final dir = Directory.systemTemp.createTempSync('jobs_exist');
    addTearDown(() => dir.deleteSync(recursive: true));
    final backup = File(p.join(dir.path, 'backup.zip'))..writeAsStringSync('x');
    // backup.zip compressed as "backup" ZIP: not backup.zip itself
    expect(BackgroundArchiveService.compressJobs([backup.path], p.join(dir.path, 'backup.zip'), 'zip', false).single.$2,
        p.join(dir.path, 'backup (2).zip'));
    // Separate archives: x.zip among the sources, and two clashing names
    final y = File(p.join(dir.path, 'y.txt'))..writeAsStringSync('y');
    final yDir = Directory(p.join(dir.path, 'y'))..createSync();
    expect(
        BackgroundArchiveService.compressJobs([backup.path, y.path, yDir.path], p.join(dir.path, 'A.zip'), 'zip', true)
            .map((j) => p.basename(j.$2)),
        ['backup (2).zip', 'y.zip', 'y (2).zip']);
    // Split parts of an older archive (z.zip.001, ...) count as taken too
    File(p.join(dir.path, 'z.zip.001')).writeAsStringSync('z');
    expect(p.basename(BackgroundArchiveService.compressJobs([y.path], p.join(dir.path, 'z.zip'), 'zip', false).single.$2),
        'z (2).zip');
  });

  test('TAR.ZST is read natively', () {
    expect(NativeArchiveService.handles('/x/Logs.TAR.ZST'), isTrue);
    expect(NativeArchiveService.handles('/x/logs.tzst'), isTrue);
    expect(NativeArchiveService.handles('/x/logs.tar.gz'), isFalse);
    expect(NativeArchiveService.handles('/x/logs.zst'), isFalse);
    expect(NativeArchiveService.baseName('logs.tar.zst'), 'logs.tar');
    expect(NativeArchiveService.baseName('logs.tzst'), 'logs');
  });

  test('a TAR.ZST the old Dart encoder wrote (not real zstd) stays with the Dart reader', () {
    final tar = TarEncoder().encode(Archive()..addFile(ArchiveFile('big.bin', 300000, List<int>.filled(300000, 7))));
    for (final content in [tar, <int>[]]) {
      final old = File(p.join(tmp.path, 'old.tar.zst'))
        ..writeAsBytesSync(const ZstdEncoder().encodeBytes(Uint8List.fromList(content)));
      expect(NativeArchiveService.isLegacyZst(old.path), isTrue);
      expect(NativeArchiveService.handles(old.path), isFalse);
    }
    // `printf 'hello\n' | zstd`
    final real = File(p.join(tmp.path, 'real.tar.zst'))
      ..writeAsBytesSync([
        0x28, 0xb5, 0x2f, 0xfd, 0x04, 0x58, 0x31, 0x00, 0x00, 0x68, //
        0x65, 0x6c, 0x6c, 0x6f, 0x0a, 0x53, 0x88, 0xbd, 0x91,
      ]);
    expect(NativeArchiveService.isLegacyZst(real.path), isFalse);
    expect(NativeArchiveService.handles(real.path), isTrue);
    // The old encoder's header byte (0x60) alone doesn't make it one: the
    // length has to fit its layout too
    final real60 = File(p.join(tmp.path, 'real60.tzst'))
      ..writeAsBytesSync([0x28, 0xb5, 0x2f, 0xfd, 0x60, 0x00, 0x01, 0x54, 0x00, 0x00, 0x10, 0x00, 0x00, 0x01, 0x00, 0xfb]);
    expect(NativeArchiveService.isLegacyZst(real60.path), isFalse);
    expect(NativeArchiveService.handles(real60.path), isTrue);
  });

  group('ZIP password', () {
    Archive sample() => Archive()
      ..addFile(ArchiveFile('big.txt', 4000, List<int>.filled(4000, 65)))
      ..addFile(ArchiveFile('s.txt', 5, utf8.encode('hello')));

    String content(Archive a, String name) => utf8.decode(a.findFile(name)!.content as List<int>);

    test('ASCII', () {
      final bytes = ZipEncoder(password: 'pw1').encode(sample())!;
      final zip = ArchiveService.decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), 'pw1');
      expect(content(zip, 's.txt'), 'hello');
      final wrong = ArchiveService.decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), 'nope');
      expect(() => wrong.findFile('s.txt')!.content, throwsException);
    });

    test('non-ASCII: UTF-8 (libarchive, 7-Zip) and the old one-byte-per-unit form', () {
      const password = 'pä中';
      // What libarchive derives the key from: the UTF-8 bytes
      final asUtf8 = ZipEncoder(password: String.fromCharCodes(utf8.encode(password))).encode(sample())!;
      // What older versions of the app wrote
      final legacy = ZipEncoder(password: password).encode(sample())!;
      for (final bytes in [asUtf8, legacy]) {
        // (A copy: the decoder decrypts in place)
        final zip = ArchiveService.decodeZip((d, pw) => d.decodeBytes([...bytes], password: pw), password);
        expect(content(zip, 's.txt'), 'hello');
        expect(zip.findFile('big.txt')!.content, List<int>.filled(4000, 65));
        // Streamed from a file, as extraction does
        final f = File(p.join(tmp.path, 'p.zip'))..writeAsBytesSync(bytes);
        final input = InputFileStream(f.path);
        final streamed = ArchiveService.decodeZip((d, pw) => d.decodeBuffer(input..reset(), password: pw), password);
        final out = OutputStream();
        streamed.findFile('big.txt')!.writeContent(out);
        expect(out.getBytes(), List<int>.filled(4000, 65));
        input.closeSync();
      }
      final wrong = ArchiveService.decodeZip((d, pw) => d.decodeBytes(asUtf8, password: pw), 'pä文');
      expect(() => wrong.findFile('s.txt')!.content, throwsException);
    });
  });

  group('the Dart readers open what libarchive writes', () {
    late Directory tree;
    final longName = '${'long-' * 30}name.txt'; // > 100 bytes: needs a pax header

    setUp(() {
      tree = Directory(p.join(tmp.path, 'tree'))..createSync();
      Directory(p.join(tree.path, 'd', 'empty')).createSync(recursive: true);
      File(p.join(tree.path, 'd', '中文 檔案.txt')).writeAsStringSync('utf8');
      File(p.join(tree.path, 'd', longName)).writeAsStringSync('long');
      File(p.join(tree.path, 'd', 'zero')).writeAsBytesSync([]);
    });

    void check(Archive a) {
      final names = {for (final f in a.files) f.name.replaceAll(RegExp(r'/$'), ''): f};
      expect(names.keys, containsAll(['d', 'd/empty', 'd/中文 檔案.txt', 'd/$longName', 'd/zero']));
      expect(names['d/empty']!.isFile, isFalse);
      expect(utf8.decode(names['d/中文 檔案.txt']!.content as List<int>), 'utf8');
      expect(utf8.decode(names['d/$longName']!.content as List<int>), 'long');
      expect(names['d/zero']!.size, 0);
    }

    ProcessResult bsdtar(List<String> args) => Process.runSync('bsdtar', args, workingDirectory: tree.path);

    test('pax tar: long and UTF-8 names, empty folders', () {
      final dest = p.join(tmp.path, 'o.tar');
      expect(bsdtar(['--format', 'pax', '--no-xattrs', '--no-mac-metadata', '-cf', dest, 'd']).exitCode, 0);
      check(TarDecoder().decodeBytes(File(dest).readAsBytesSync()));
    }, skip: hasBsdtar() ? false : 'no bsdtar');

    test('tar.gz', () {
      final dest = p.join(tmp.path, 'o.tar.gz');
      expect(bsdtar(['--format', 'pax', '--no-xattrs', '--no-mac-metadata', '-czf', dest, 'd']).exitCode, 0);
      check(TarDecoder().decodeBytes(GZipDecoder().decodeBytes(File(dest).readAsBytesSync())));
    }, skip: hasBsdtar() ? false : 'no bsdtar');

    test('zip: deflate with data descriptors, UTF-8 names', () {
      final dest = p.join(tmp.path, 'o.zip');
      expect(bsdtar(['--format', 'zip', '-cf', dest, 'd']).exitCode, 0);
      check(ZipDecoder().decodeBytes(File(dest).readAsBytesSync()));
    }, skip: hasBsdtar() ? false : 'no bsdtar');

    test('zip: WinZip AES-256 with a non-ASCII password', () {
      final dest = p.join(tmp.path, 'e.zip');
      final r = bsdtar(['--format', 'zip', '--options', 'zip:encryption=aes256', '--passphrase', 'pä中', '-cf', dest, 'd']);
      if (r.exitCode != 0) {
        markTestSkipped('this bsdtar has no AES: ${r.stderr}');
        return;
      }
      final bytes = File(dest).readAsBytesSync();
      check(ArchiveService.decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), 'pä中'));
      final wrong = ArchiveService.decodeZip((d, pw) => d.decodeBytes(bytes, password: pw), 'nope');
      expect(() => wrong.findFile('d/中文 檔案.txt')!.content, throwsException);
    }, skip: hasBsdtar() ? false : 'no bsdtar');
  });
}
