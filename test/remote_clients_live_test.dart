// Live tests for the FTP / SFTP / WebDAV clients against local test servers
// (tool/remote_test_servers.py: FTP 2121, SFTP 2222, WebDAV 8088, user test / test).
// Skipped by default (dart_test.yaml); start the servers, then:
//   flutter test test/remote_clients_live_test.dart --run-skipped
@Tags(['live'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/remote/ftp_client.dart';
import 'package:nfile/services/remote/remote_client.dart';
import 'package:nfile/services/remote/sftp_client.dart';
import 'package:nfile/services/remote/webdav_client.dart';

void main() {
  final clients = <String, RemoteClient Function()>{
    'FTP': () => FtpRemoteClient(host: '127.0.0.1', port: 2121, username: 'test', password: 'test'),
    'FTP (LIST)': () => FtpRemoteClient(host: '127.0.0.1', port: 2121, username: 'test', password: 'test', forceList: true),
    'FTPES': () => FtpRemoteClient(
          host: '127.0.0.1',
          port: 2990,
          username: 'test',
          password: 'test',
          security: FtpSecurity.explicit,
        ),
    'SFTP': () => SftpRemoteClient(host: '127.0.0.1', port: 2222, username: 'test', password: 'test'),
    'WebDAV': () => WebDavRemoteClient(host: '127.0.0.1', port: 8088, username: 'test', password: 'test'),
  };

  late Directory tmp;
  setUpAll(() => tmp = Directory.systemTemp.createTempSync('remote_live'));
  tearDownAll(() => tmp.deleteSync(recursive: true));

  test('isSafeRemoteName', () {
    for (final ok in ['a.txt', 'a b', '中文', '..a', 'a..', '.hidden', 'a\\b']) {
      expect(isSafeRemoteName(ok), isTrue, reason: ok);
    }
    for (final bad in ['', '.', '..', '../x', 'a/b', '/', 'a\x00b']) {
      expect(isSafeRemoteName(bad), isFalse, reason: bad);
    }
  });

  test('SFTP host key pinning', () async {
    String? pinned;
    SftpRemoteClient make() => SftpRemoteClient(
          host: '127.0.0.1',
          port: 2222,
          username: 'test',
          password: 'test',
          verifyHostKey: (key) {
            if (pinned == null) {
              pinned = key;
              return true;
            }
            return pinned == key;
          },
        );
    final first = make();
    await first.connect();
    await first.disconnect();
    expect(pinned, startsWith('ssh-ed25519 '));
    final again = make();
    await again.connect(); // same key: accepted
    await again.disconnect();
    pinned = 'ssh-ed25519 00:11:22';
    await expectLater(
      make().connect(),
      throwsA(predicate((e) => e.toString().contains('host key) changed'))),
    );
  });

  test('FTP LIST parsing (Unix and Windows)', () {
    final unix = FtpRemoteClient.parseListForTest('''
drwxr-xr-x   4 user staff         128 Dec 02 17:43 docs
-rw-r--r--   1 user staff           6 Jan 05  2024 hello world.txt
lrwxr-xr-x   1 user staff           4 Dec 02 17:43 link -> docs
drwxr-xr-x   2 user staff          64 Dec 02 17:43 .
''');
    expect(unix, [('docs', true, false, 128), ('hello world.txt', false, false, 6), ('link', false, true, 4)]);
    final dos = FtpRemoteClient.parseListForTest('''
01-15-24  10:30AM       <DIR>          My Folder
12-31-23  11:59PM              1234567 big file.zip
''');
    expect(dos, [('My Folder', true, false, 0), ('big file.zip', false, false, 1234567)]);
    expect(FtpRemoteClient.parseListModesForTest('''
drwxr-sr-x   4 user staff         128 Dec 02 17:43 a
-rwSr--r--   1 user staff           6 Jan 05  2024 b
drwxrwxrwt   2 user staff          64 Dec 02 17:43 c
'''), [0x400 | 0x1ed, 0x800 | 0x1a4, 0x200 | 0x1ff]);
  });

  test('FTPES certificate pinning', () async {
    String? pinned;
    FtpRemoteClient make() => FtpRemoteClient(
          host: '127.0.0.1',
          port: 2990,
          username: 'test',
          password: 'test',
          security: FtpSecurity.explicit,
          verifyCertificate: (cert) {
            pinned ??= cert;
            return pinned == cert;
          },
        );
    final first = make();
    await first.connect();
    await first.listDirectory('/'); // data connections use the same check
    await first.disconnect();
    expect(pinned, startsWith('x509-sha256 '));
    pinned = 'x509-sha256 00:11';
    await expectLater(make().connect(), throwsA(predicate((e) => e.toString().contains('certificate changed'))));
  });

  test('WebDAV connection rooted in a subfolder', () async {
    for (final root in ['docs', '/docs', '/docs/', '/中文 資料夾']) {
      final c = WebDavRemoteClient(host: '127.0.0.1', port: 8088, username: 'test', password: 'test', rootPath: root);
      await c.connect();
      final start = root.startsWith('/') ? root : '/$root';
      final names = (await c.listDirectory(start)).map((e) => e.name).toList();
      expect(names, isNotEmpty, reason: root);
      expect(names, isNot(contains(start.split('/').where((x) => x.isNotEmpty).last)), reason: 'lists itself: $root');
      await c.disconnect();
    }
    final bad = WebDavRemoteClient(host: '127.0.0.1', port: 8088, username: 'test', password: 'nope');
    await expectLater(bad.connect(), throwsException);
  });

  for (final MapEntry(key: name, value: make) in clients.entries) {
    group(name, () {
      late RemoteClient c;
      setUp(() async {
        c = make();
        await c.connect();
      });
      tearDown(() => c.disconnect());

      Future<Map<String, RemoteFileItem>> ls(String path) async =>
          {for (final e in await c.listDirectory(path)) e.name: e};

      test('lists root, odd names and unicode', () async {
        final root = await ls('/');
        expect(root.keys, containsAll(['hello.txt', 'docs', '中文 資料夾']));
        expect(root['docs']!.isDirectory, isTrue);
        expect(root['hello.txt']!.isDirectory, isFalse);
        expect(root['hello.txt']!.size, 6);
        expect(root.keys.where((k) => k == '.' || k == '..' || k.contains('/')), isEmpty);
        if (name != 'WebDAV') {
          // (wsgidav doesn't list symlinks)
          expect(root['link-to-docs']?.isDirectory, isTrue, reason: 'symlink to a folder should open as a folder');
        }
        final docs = await ls('/docs');
        expect(docs.keys, containsAll(['a#b?c%d.txt', 'sub dir']));
        expect(docs.containsKey('docs'), isFalse, reason: 'folder must not list itself');
        expect((await ls('/docs/sub dir')).keys, contains('deep.txt'));
        expect((await ls('/中文 資料夾')).keys, contains('檔案.txt'));
        // Listing a folder must not change what the next listing returns
        expect((await ls('/')).keys, contains('hello.txt'));
      });

      test('download odd name', () async {
        final f = File('${tmp.path}/$name-odd.txt');
        await c.downloadFile('/docs/a#b?c%d.txt', f.path, (_) {});
        expect(f.readAsStringSync(), 'odd\n');
      });

      test('mkdir, upload 5 MB, download, rename, recursive delete', () async {
        const dir = '/new dir #1';
        await c.createDirectory(dir);
        await c.createDirectory('$dir/inner');
        expect((await ls('/'))[dir.substring(1)]?.isDirectory, isTrue);

        final data = List<int>.generate(5 * 1024 * 1024 + 123, (_) => Random().nextInt(256));
        final src = File('${tmp.path}/$name-src.bin')..writeAsBytesSync(data);
        var last = 0.0;
        await c.uploadFile(src.path, '$dir/up load.bin', (p) => last = p);
        expect(last, 1.0);
        await c.uploadFile(src.path, '$dir/inner/x.bin', (_) {});
        expect((await ls(dir))['up load.bin']?.size, data.length);

        await c.rename('$dir/up load.bin', '$dir/renamed%.bin');
        final after = await ls(dir);
        expect(after.keys, containsAll(['renamed%.bin', 'inner']));
        expect(after.containsKey('up load.bin'), isFalse);

        final back = File('${tmp.path}/$name-back.bin');
        await c.downloadFile('$dir/renamed%.bin', back.path, (_) {});
        expect(back.readAsBytesSync(), data);

        await c.delete(dir, true);
        final root = await ls('/');
        expect(root.containsKey(dir.substring(1)), isFalse);
        expect(root.keys, containsAll(['hello.txt', 'docs']), reason: 'recursive delete must stay inside the folder');
      });

      test('deleting a symlink to a folder keeps the target', () async {
        if (name == 'WebDAV') return; // no symlinks over WebDAV
        await c.createDirectory('/t');
        await c.uploadFile(File('${tmp.path}/$name-src.bin').existsSync() ? '${tmp.path}/$name-src.bin' : '/etc/hosts', '/t/keep.bin', (_) {});
        // Server-side link /t-link -> t, made here in the servers' folder
        final dir = switch (name) { 'FTPES' => 'ftps', 'FTP (LIST)' => 'ftp', _ => name.toLowerCase() };
        final link = Link('build/remote_test_roots/$dir/t-link');
        if (link.existsSync()) link.deleteSync();
        link.createSync('t');
        final root = await ls('/');
        await c.delete('/t-link', root['t-link']!.isDirectory);
        expect((await ls('/t')).keys, contains('keep.bin'), reason: 'deleting a link must not empty its target');
        await c.delete('/t', true);
      });

      test('permissions: listed and changed', () async {
        if (name == 'WebDAV') {
          await expectLater(c.chmod('/hello.txt', 0x1a4), throwsA(isA<UnsupportedError>()));
          return;
        }
        int modeOf(Map<String, RemoteFileItem> m, String n) => m[n]!.mode & 0x1ff;
        expect(modeOf(await ls('/'), 'hello.txt'), isNot(0), reason: 'listing should carry permissions');
        await c.chmod('/hello.txt', 0x180); // 600
        expect(modeOf(await ls('/'), 'hello.txt'), 0x180);
        await c.chmod('/hello.txt', 0x1a4); // 644
        expect(modeOf(await ls('/'), 'hello.txt'), 0x1a4);
      });

      test('space', () async {
        final s = await c.getSpace('/');
        if (name.startsWith('FTP')) {
          expect(s, isNull);
        }
      });
    });
  }
}
