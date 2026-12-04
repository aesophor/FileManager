import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/archive_names.dart';
import 'package:path/path.dart' as p;

void main() {
  test('stripArchiveExtension drops one archive extension', () {
    expect(stripArchiveExtension('backup.zip'), 'backup');
    expect(stripArchiveExtension('Backup.ZIP'), 'Backup');
    expect(stripArchiveExtension('logs.tar.gz'), 'logs');
    expect(stripArchiveExtension('logs.tar.zst'), 'logs');
    expect(stripArchiveExtension('a.7z'), 'a');
    expect(stripArchiveExtension('photos.tgz'), 'photos');
    expect(stripArchiveExtension('notes'), 'notes');
    expect(stripArchiveExtension('report.pdf'), 'report.pdf');
    expect(stripArchiveExtension('.zip'), '.zip');
  });

  test('archiveBaseName strips files, keeps folder names', () {
    final dir = Directory.systemTemp.createTempSync('archive_names');
    addTearDown(() => dir.deleteSync(recursive: true));
    final folder = Directory(p.join(dir.path, 'my.photos'))..createSync();
    File(p.join(dir.path, 'note1.txt')).writeAsStringSync('x');
    File(p.join(dir.path, 'logs.tar.gz')).writeAsStringSync('x');
    expect(archiveBaseName(folder.path), 'my.photos');
    expect(archiveBaseName(p.join(dir.path, 'note1.txt')), 'note1');
    expect(archiveBaseName(p.join(dir.path, 'logs.tar.gz')), 'logs');
  });

  test('nameStemLength puts the cursor before the extension', () {
    expect(nameStemLength('hi.pdf'), 2);
    expect(nameStemLength('logs.tar.gz'), 4);
    expect(nameStemLength('.bashrc'), 7);
    expect(nameStemLength('README'), 6);
    expect(nameStemLength(''), 0);
  });
}
