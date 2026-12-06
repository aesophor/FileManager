import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/archive_service.dart';
import 'package:path/path.dart' as p;

void main() {
  for (final format in ['zip', 'tar', 'tar.gz']) {
    test('$format keeps empty folders', () async {
      final tmp = Directory.systemTemp.createTempSync('empty_dirs');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final src = Directory(p.join(tmp.path, 'src'))..createSync();
      final dir1 = Directory(p.join(src.path, 'dir1'))..createSync();
      final dir2 = Directory(p.join(src.path, 'dir2'))..createSync();
      Directory(p.join(dir2.path, 'nested')).createSync();
      final out = Directory(p.join(tmp.path, 'out'))..createSync();

      await ArchiveService.createArchive(
        sourcePaths: [dir1.path, dir2.path],
        destinationDir: out.path,
        archiveName: 'a',
        format: format,
        compressionLevel: 6,
        deleteSource: false,
        separateArchives: false,
      );

      final file = File(p.join(out.path, 'a.$format'));
      expect(file.existsSync(), isTrue);
      final bytes = file.readAsBytesSync();
      final archive = switch (format) {
        'zip' => ZipDecoder().decodeBytes(bytes),
        'tar' => TarDecoder().decodeBytes(bytes),
        _ => TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes)),
      };
      final dirs = archive.files.where((f) => !f.isFile).map((f) => f.name.replaceAll(RegExp(r'/$'), '')).toSet();
      expect(dirs, containsAll(['dir1', 'dir2', 'dir2/nested']));
    });
  }
}
