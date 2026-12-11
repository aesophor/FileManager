import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/remote/google_drive_client.dart';

/// A tiny in-memory Drive API v3: folders, files, resumable uploads, and
/// errors injected on demand.
class FakeDrive {
  late HttpServer server;
  final items = <String, Map<String, dynamic>>{}; // id → {name, mimeType, parent, size}
  final sessions = <String, Map<String, dynamic>>{}; // session id → {meta, fileId, done}
  var nextId = 0;
  final counts = <String, int>{}; // 'list', 'mkdir', 'session', 'put', 'status'

  /// Next requests of a kind fail with (status, reason).
  final failures = <String, List<(int, String)>>{};

  /// PUTs that store the file but still answer 503 (the response got lost).
  var putStoredButFails = 0;

  /// Same for one-request (multipart) uploads and for folder creation.
  var multipartStoredButFails = 0;
  var mkdirStoredButFails = 0;

  /// A listing of this folder id waits for [hold] ([held] completes when it does).
  String? holdParent;
  Completer<void>? hold;
  final held = Completer<void>();

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
    GoogleDriveClient.apiBase = 'http://127.0.0.1:${server.port}/drive/v3';
    GoogleDriveClient.uploadBase = 'http://127.0.0.1:${server.port}/upload/drive/v3';
  }

  List<Map<String, dynamic>> childrenOf(String parent) =>
      items.entries.where((e) => e.value['parent'] == parent).map((e) => {'id': e.key, ...e.value}).toList();

  String _newId() => 'id${nextId++}';

  Future<void> _fail(HttpRequest req, int status, String reason) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode({
      'error': {
        'code': status,
        'message': 'injected $reason',
        'errors': [
          {'reason': reason}
        ]
      }
    }));
    await req.response.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final body = await utf8.decodeStream(req);
    String kind;
    if (req.method == 'GET' && path == '/drive/v3/files') {
      kind = 'list';
    } else if (req.method == 'GET' && path.startsWith('/drive/v3/files/')) {
      kind = 'get';
    } else if (req.method == 'PATCH' && path.startsWith('/drive/v3/files/')) {
      kind = 'patch';
    } else if (req.method == 'DELETE' && path.startsWith('/drive/v3/files/')) {
      kind = 'del';
    } else if (req.method == 'POST' && path == '/drive/v3/files') {
      kind = 'mkdir';
    } else if (path.startsWith('/upload/drive/v3/files') && req.uri.queryParameters['uploadType'] == 'multipart') {
      kind = 'multipart';
    } else if (path.startsWith('/upload/drive/v3/files')) {
      kind = 'session';
    } else if (path.startsWith('/upload/session/')) {
      kind = req.headers.value('content-range')?.startsWith('bytes */') == true ? 'status' : 'put';
    } else {
      kind = 'other';
    }
    counts[kind] = (counts[kind] ?? 0) + 1;
    final queue = failures[kind];
    if (queue != null && queue.isNotEmpty) {
      final (status, reason) = queue.removeAt(0);
      return _fail(req, status, reason);
    }
    final res = req.response;
    res.headers.contentType = ContentType.json;
    switch (kind) {
      case 'list':
        final q = req.uri.queryParameters['q']!;
        if (q.startsWith('trashed = true')) {
          res.write(jsonEncode({
            'files': [
              for (final e in items.entries)
                if (e.value['trashed'] == true)
                  {
                    'id': e.key,
                    'name': e.value['name'],
                    'mimeType': e.value['mimeType'],
                    'size': '${e.value['size'] ?? 0}',
                    'modifiedTime': '2026-01-01T00:00:00Z',
                    'explicitlyTrashed': true,
                  }
            ]
          }));
          break;
        }
        final parent = RegExp(r"'([^']+)' in parents").firstMatch(q)!.group(1)!;
        final notTrashed = q.contains('trashed = false');
        if (parent == holdParent && hold != null) {
          if (!held.isCompleted) held.complete();
          await hold!.future;
        }
        res.write(jsonEncode({
          'files': [
            for (final c in childrenOf(parent))
              if (!notTrashed || c['trashed'] != true) {
                'id': c['id'],
                'name': c['name'],
                'mimeType': c['mimeType'],
                // (Like Drive: often no size for a Google Docs file)
                if (c['size'] != null || !'${c['mimeType']}'.startsWith('application/vnd.google-apps.'))
                  'size': '${c['size'] ?? 0}',
                if (c['quotaBytesUsed'] != null) 'quotaBytesUsed': c['quotaBytesUsed'],
                'modifiedTime': '2026-01-01T00:00:00Z',
                if (c['md5'] != null) 'md5Checksum': c['md5'],
              }
          ]
        }));
      case 'get':
        final id = path.split('/').last;
        if (id == 'root') {
          res.write(jsonEncode({'id': 'root'}));
        } else if (items[id] == null) {
          return _fail(req, 404, 'notFound');
        } else {
          res.write(jsonEncode({
            'id': id,
            'parents': [items[id]!['parent']],
            'trashed': items[id]!['trashed'] == true,
          }));
        }
      case 'patch':
        final id = path.split('/').last;
        final meta = jsonDecode(body) as Map<String, dynamic>;
        final item = items[id]!;
        if (meta.containsKey('trashed')) item['trashed'] = meta['trashed'];
        if (meta.containsKey('name')) item['name'] = meta['name'];
        final add = req.uri.queryParameters['addParents'];
        if (add != null) item['parent'] = add;
        res.write(jsonEncode({'id': id}));
      case 'del':
        items.remove(path.split('/').last);
        res.statusCode = 204;
      case 'mkdir':
        final meta = jsonDecode(body) as Map<String, dynamic>;
        final id = _newId();
        items[id] = {'name': meta['name'], 'mimeType': meta['mimeType'], 'parent': (meta['parents'] as List).first};
        if (mkdirStoredButFails > 0) {
          mkdirStoredButFails--;
          return _fail(req, 503, 'backendError');
        }
        res.write(jsonEncode({'id': id}));
      case 'multipart':
        final boundary = req.headers.contentType!.parameters['boundary']!;
        final parts = body.split('--$boundary');
        String partBody(String part) => part.substring(part.indexOf('\r\n\r\n') + 4, part.length - 2);
        final meta = jsonDecode(partBody(parts[1])) as Map<String, dynamic>;
        final content = partBody(parts[2]);
        final existing = path.length > '/upload/drive/v3/files/'.length ? path.split('/').last : null;
        final id = existing ?? _newId();
        if (existing == null) {
          items[id] = {'name': meta['name'], 'mimeType': 'text/plain', 'parent': (meta['parents'] as List).first};
        }
        items[id]!['size'] = content.length;
        items[id]!['md5'] = md5.convert(utf8.encode(content)).toString();
        if (multipartStoredButFails > 0) {
          multipartStoredButFails--;
          return _fail(req, 503, 'backendError');
        }
        res.write(jsonEncode({'id': id, 'mimeType': 'text/plain'}));
      case 'session':
        final sid = 's${nextId++}';
        final existing = path.length > '/upload/drive/v3/files/'.length ? path.split('/').last : null;
        sessions[sid] = {
          'meta': body.isEmpty ? {} : jsonDecode(body),
          'fileId': existing,
          'done': false,
        };
        res.headers.set('location', 'http://127.0.0.1:${server.port}/upload/session/$sid');
      case 'put':
        final s = sessions[path.split('/').last]!;
        final id = s['fileId'] as String? ?? _newId();
        if (s['fileId'] == null) {
          final meta = s['meta'] as Map<String, dynamic>;
          items[id] = {
            'name': meta['name'],
            'mimeType': 'text/plain',
            'parent': (meta['parents'] as List).first,
          };
        }
        items[id]!['size'] = body.length;
        items[id]!['md5'] = md5.convert(utf8.encode(body)).toString();
        s['fileId'] = id;
        s['done'] = true;
        if (putStoredButFails > 0) {
          putStoredButFails--;
          return _fail(req, 503, 'backendError');
        }
        res.write(jsonEncode({'id': id, 'mimeType': 'text/plain'}));
      case 'status':
        final s = sessions[path.split('/').last]!;
        if (s['done'] == true) {
          res.write(jsonEncode({'id': s['fileId'], 'mimeType': 'text/plain'}));
        } else {
          res.statusCode = 308;
        }
      default:
        res.statusCode = 404;
    }
    await res.close();
  }
}

void main() {
  late FakeDrive drive;
  late GoogleDriveClient client;
  late Directory tmp;
  final waits = <Duration>[];

  setUp(() async {
    drive = FakeDrive();
    await drive.start();
    waits.clear();
    GoogleDriveClient.backoff = (attempt, retryAfter) {
      waits.add(retryAfter ?? Duration(seconds: 1 << attempt));
      return Duration.zero;
    };
    client = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok');
    await client.connect();
    tmp = await Directory.systemTemp.createTemp('drive_test');
  });

  tearDown(() async {
    await client.disconnect();
    await drive.server.close(force: true);
    await tmp.delete(recursive: true);
  });

  Future<String> localFile(String name, String text) async {
    final f = File('${tmp.path}/$name');
    await f.writeAsString(text);
    return f.path;
  }

  test('many files into a new folder: no listing per file', () async {
    await client.createDirectory('/out');
    for (var i = 0; i < 200; i++) {
      await client.uploadFile(await localFile('f$i.txt', 'x' * i), '/out/f$i.txt', (_) {});
    }
    final out = drive.items.entries.firstWhere((e) => e.value['name'] == 'out').key;
    expect(drive.childrenOf(out).length, 200);
    // One listing of / to find the parent of /out, none per file
    expect(drive.counts['list'] ?? 0, lessThanOrEqualTo(1));
    expect(drive.counts['multipart'], 200); // one request per file
    expect(drive.counts['session'], isNull);
  });

  test('existing folder: listed once, then names are known', () async {
    await client.createDirectory('/a');
    client = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok'); // fresh cache
    await client.connect();
    for (var i = 0; i < 50; i++) {
      await client.uploadFile(await localFile('g$i.txt', 'y'), '/a/g$i.txt', (_) {});
    }
    expect(drive.counts['list'], 2); // / and /a
  });

  test('an existing name is replaced, not duplicated', () async {
    await client.createDirectory('/r');
    await client.uploadFile(await localFile('one.txt', 'v1'), '/r/same.txt', (_) {});
    await client.uploadFile(await localFile('two.txt', 'version2'), '/r/same.txt', (_) {});
    final r = drive.items.entries.firstWhere((e) => e.value['name'] == 'r').key;
    final kids = drive.childrenOf(r);
    expect(kids.length, 1);
    expect(kids.first['size'], 'version2'.length);
  });

  test('rate limit (403 userRateLimitExceeded, 429) is retried', () async {
    drive.failures['mkdir'] = [(403, 'userRateLimitExceeded'), (429, 'rateLimitExceeded')];
    drive.failures['multipart'] = [(429, 'rateLimitExceeded')];
    await client.createDirectory('/rl');
    await client.uploadFile(await localFile('a.txt', 'a'), '/rl/a.txt', (_) {});
    expect(drive.items.values.where((v) => v['name'] == 'rl').length, 1);
    expect(drive.items.values.where((v) => v['name'] == 'a.txt').length, 1);
    expect(waits.length, 3);
  });

  test('other 403 (no permission) is not retried', () async {
    drive.failures['mkdir'] = [(403, 'insufficientFilePermissions')];
    await expectLater(client.createDirectory('/x'), throwsA(isA<GoogleDriveException>()));
    expect(waits, isEmpty);
    expect(drive.counts['mkdir'], 1);
  });

  test('folder create after a server error: looked up, then sent again', () async {
    drive.failures['mkdir'] = [(503, 'backendError')];
    await client.createDirectory('/x');
    expect(drive.items.values.where((v) => v['name'] == 'x').length, 1);
    expect(drive.counts['mkdir'], 2);
  });

  test('folder made but its answer lost (503): not made twice', () async {
    drive.mkdirStoredButFails = 1;
    await client.createDirectory('/x2');
    expect(drive.items.values.where((v) => v['name'] == 'x2').length, 1);
    expect(drive.counts['mkdir'], 1);
    await client.uploadFile(await localFile('in.txt', 'i'), '/x2/in.txt', (_) {}); // and usable
    expect(drive.items.values.where((v) => v['name'] == 'in.txt').length, 1);
  });

  test('small file stored but its answer lost (503): replaced, no second file', () async {
    await client.createDirectory('/q');
    drive.multipartStoredButFails = 1;
    await client.uploadFile(await localFile('q.txt', 'qq'), '/q/q.txt', (_) {});
    expect(drive.items.values.where((v) => v['name'] == 'q.txt').length, 1);
    expect(drive.counts['multipart'], 2); // the retry found it and replaced it
  });

  test('files over the limit go up in a resumable session', () async {
    final before = GoogleDriveClient.multipartMax;
    GoogleDriveClient.multipartMax = 3;
    addTearDown(() => GoogleDriveClient.multipartMax = before);
    await client.createDirectory('/big2');
    await client.uploadFile(await localFile('s.txt', 'abc'), '/big2/s.txt', (_) {}); // 3 bytes: one request
    await client.uploadFile(await localFile('l.txt', 'abcd'), '/big2/l.txt', (_) {}); // 4: session
    expect(drive.counts['multipart'], 1);
    expect(drive.counts['session'], 1);
  });

  test('listing is retried on a server error', () async {
    await client.createDirectory('/l');
    drive.failures['list'] = [(500, 'backendError'), (503, 'backendError')];
    client = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok');
    await client.connect();
    final items = await client.listDirectory('/');
    expect(items.map((e) => e.name), contains('l'));
    expect(waits.length, 2);
  });

  test('upload content refused (503): started over, one file', () async {
    final before = GoogleDriveClient.multipartMax;
    GoogleDriveClient.multipartMax = 0; // (resumable sessions)
    addTearDown(() => GoogleDriveClient.multipartMax = before);
    await client.createDirectory('/u');
    drive.failures['put'] = [(503, 'backendError')];
    await client.uploadFile(await localFile('b.txt', 'bbb'), '/u/b.txt', (_) {});
    expect(drive.items.values.where((v) => v['name'] == 'b.txt').length, 1);
    expect(drive.counts['session'], 2);
    expect(drive.counts['status'], 1);
  });

  test('upload stored but its answer lost (503): session says done, no second file', () async {
    final before = GoogleDriveClient.multipartMax;
    GoogleDriveClient.multipartMax = 0; // (resumable sessions)
    addTearDown(() => GoogleDriveClient.multipartMax = before);
    await client.createDirectory('/v');
    drive.putStoredButFails = 1;
    await client.uploadFile(await localFile('c.txt', 'ccc'), '/v/c.txt', (_) {});
    expect(drive.items.values.where((v) => v['name'] == 'c.txt').length, 1);
    expect(drive.counts['session'], 1);
    expect(drive.counts['put'], 1);
  });

  test('gives up after the retries', () async {
    drive.failures['mkdir'] = List.filled(10, (429, 'rateLimitExceeded'), growable: true);
    await expectLater(client.createDirectory('/z'), throwsA(isA<GoogleDriveException>()));
    expect(drive.counts['mkdir'], GoogleDriveClient.maxRetries + 1);
  });

  test('listDirectory always asks Drive (sees files added elsewhere)', () async {
    await client.createDirectory('/e');
    final e = drive.items.entries.firstWhere((x) => x.value['name'] == 'e').key;
    drive.items['ext'] = {'name': 'ext.txt', 'mimeType': 'text/plain', 'parent': e, 'size': 3};
    expect(await client.listDirectory('/e'), hasLength(1)); // a listing refreshes it
  });

  test('upload status unknown: the retry lists the folder again', () async {
    final before = GoogleDriveClient.multipartMax;
    GoogleDriveClient.multipartMax = 0; // (resumable sessions)
    addTearDown(() => GoogleDriveClient.multipartMax = before);
    await client.createDirectory('/s');
    final listsBefore = drive.counts['list'] ?? 0;
    drive.failures['put'] = [(503, 'backendError')];
    drive.failures['status'] = List.filled(GoogleDriveClient.maxRetries + 1, (503, 'backendError'), growable: true);
    await client.uploadFile(await localFile('d.txt', 'ddd'), '/s/d.txt', (_) {});
    expect(drive.counts['list'], listsBefore + 1);
    expect(drive.items.values.where((v) => v['name'] == 'd.txt').length, 1);
  });

  test('size limit: the cache is emptied, names are looked up again (no duplicates)', () async {
    final before = GoogleDriveClient.maxCachedPaths;
    GoogleDriveClient.maxCachedPaths = 20;
    addTearDown(() => GoogleDriveClient.maxCachedPaths = before);
    await client.createDirectory('/big');
    for (var round = 0; round < 2; round++) {
      for (var i = 0; i < 60; i++) {
        await client.uploadFile(await localFile('b$i.txt', 'r$round'), '/big/b$i.txt', (_) {});
        // (A listing adds its whole folder at once: up to one folder over)
        expect(client.cachedPaths, lessThanOrEqualTo(GoogleDriveClient.maxCachedPaths + 60 + 2));
      }
    }
    expect(drive.counts['list'], greaterThan(2)); // emptied, and /big listed again
    final big = drive.items.entries.firstWhere((e) => e.value['name'] == 'big').key;
    expect(drive.childrenOf(big).length, 60); // second round replaced, not duplicated
    expect((await client.listDirectory('/big')).length, 60);
  });

  test('move check looks Google Docs up even when the cache was emptied', () async {
    await client.createDirectory('/m');
    final m = drive.items.entries.firstWhere((e) => e.value['name'] == 'm').key;
    drive.items['doc1'] = {'name': 'notes', 'mimeType': 'application/vnd.google-apps.document', 'parent': m};
    client = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok'); // nothing cached
    await client.connect();
    expect(await client.moveProblem('/m'), contains('Google Docs'));
    final names = (await client.listDirectory('/m')).map((e) => e.name).toList();
    client = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok');
    await client.connect();
    expect(await client.moveProblem('/m/${names.single}'), contains('Google Docs'));
  });

  test('Google Docs files: listed as .gdoc / .gsheet / .gslides, exported under their export name, page link', () async {
    await client.createDirectory('/g');
    final g = drive.items.entries.firstWhere((e) => e.value['name'] == 'g').key;
    drive.items['doc1'] = {'name': 'notes', 'mimeType': 'application/vnd.google-apps.document', 'parent': g};
    drive.items['sh1'] = {'name': 'budget', 'mimeType': 'application/vnd.google-apps.spreadsheet', 'parent': g};
    drive.items['sl1'] = {'name': 'talk', 'mimeType': 'application/vnd.google-apps.presentation', 'parent': g};
    final c = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok', cacheKey: 'gdoc');
    addTearDown(() => GoogleDriveClient.forgetNodes('gdoc'));
    await c.connect();
    drive.items['doc1']!['quotaBytesUsed'] = '1234'; // (no size: Drive gives none for many Docs)
    drive.items['sl1']!['size'] = 0; // (or 0)
    drive.items['sl1']!['quotaBytesUsed'] = '99';
    final listed = await c.listDirectory('/g');
    final names = listed.map((e) => e.name).toSet();
    expect(names, {'notes.gdoc', 'budget.gsheet', 'talk.gslides'});
    expect(listed.firstWhere((e) => e.name == 'notes.gdoc').size, 1234);
    expect(listed.firstWhere((e) => e.name == 'budget.gsheet').size, 0); // neither: 0
    expect(listed.firstWhere((e) => e.name == 'talk.gslides').size, 99);
    expect(GoogleDriveClient.exportNameOf('gdoc', '/g/notes.gdoc'), 'notes.docx');
    expect(GoogleDriveClient.exportNameOf('gdoc', '/g/budget.gsheet'), 'budget.xlsx');
    expect(GoogleDriveClient.exportNameOf('gdoc', '/g/talk.gslides'), 'talk.pptx');
    expect(await c.webUrl('/g/notes.gdoc'), 'https://docs.google.com/document/d/doc1/edit');
    expect(await c.webUrl('/g/budget.gsheet'), 'https://docs.google.com/spreadsheets/d/sh1/edit');
    // Renamed: Drive gets the name without the extension
    await c.rename('/g/notes.gdoc', '/g/plan.gdoc');
    expect(drive.items['doc1']!['name'], 'plan');
    // Not cached (emptied): told by the name; any other file: none
    GoogleDriveClient.forgetNodes('gdoc');
    expect(GoogleDriveClient.exportNameOf('gdoc', '/g/plan.gdoc'), 'plan.docx');
    await c.uploadFile(await localFile('a.txt', 'x'), '/g/a.txt', (_) {});
    expect(GoogleDriveClient.exportNameOf('gdoc', '/g/a.txt'), isNull);
  });

  test('cache emptied by another client while a listing is under way', () async {
    final before = GoogleDriveClient.maxCachedPaths;
    addTearDown(() => GoogleDriveClient.maxCachedPaths = before);
    await client.createDirectory('/d');
    await client.uploadFile(await localFile('f.txt', 'v1'), '/d/f.txt', (_) {});
    final d = drive.items.entries.firstWhere((e) => e.value['name'] == 'd').key;
    // Two clients of one connection (e.g. upload and main lanes): one cache
    final a = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok', cacheKey: 'race');
    final b = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok', cacheKey: 'race');
    addTearDown(() => GoogleDriveClient.forgetNodes('race'));
    await a.connect();
    await b.connect();
    await b.listDirectory('/'); // /d known, its contents not
    drive.holdParent = d;
    drive.hold = Completer<void>();
    final upload = a.uploadFile(await localFile('f2.txt', 'version2'), '/d/f.txt', (_) {});
    await drive.held.future; // a is listing /d
    GoogleDriveClient.maxCachedPaths = -1000000; // any operation now empties the cache
    await b.listDirectory('/'); // emptied mid-listing
    GoogleDriveClient.maxCachedPaths = before;
    drive.hold!.complete();
    await upload;
    final kids = drive.childrenOf(d);
    expect(kids.length, 1); // replaced, not a second f.txt
    expect(kids.single['size'], 'version2'.length);
    expect(await a.moveProblem('/d/f.txt'), isNull); // still found after the emptying
  });

  test('pathOfId: a file moved and renamed elsewhere is found; trashed or deleted is null', () async {
    await client.createDirectory('/x');
    await client.createDirectory('/y');
    await client.createDirectory('/y/z');
    await client.uploadFile(await localFile('w.txt', 'w'), '/x/w.txt', (_) {});
    final id = GoogleDriveClient.cachedIdOf('k', '/x/w.txt') ?? drive.items.entries.firstWhere((e) => e.value['name'] == 'w.txt').key;
    expect(await client.pathOfId(id), '/x/w.txt');
    // Elsewhere: moved into /y/z and renamed
    final z = drive.items.entries.firstWhere((e) => e.value['name'] == 'z').key;
    drive.items[id]!['parent'] = z;
    drive.items[id]!['name'] = 'v.txt';
    expect(await client.pathOfId(id), '/y/z/v.txt');
    drive.items[id]!['trashed'] = true;
    expect(await client.pathOfId(id), isNull);
    drive.items.remove(id);
    expect(await client.pathOfId(id), isNull);
  });

  test('listing gives each file MD5 (to tell a rename from an edit)', () async {
    final a = GoogleDriveClient(email: 'a@b', tokenSource: (_) async => 'tok', cacheKey: 'md5');
    addTearDown(() => GoogleDriveClient.forgetNodes('md5'));
    await a.connect();
    await a.createDirectory('/h');
    await a.uploadFile(await localFile('h.txt', 'hash me'), '/h/h.txt', (_) {});
    await a.listDirectory('/h');
    expect(GoogleDriveClient.cachedMd5Of('md5', '/h/h.txt'), md5.convert(utf8.encode('hash me')).toString());
    expect(GoogleDriveClient.cachedIdOf('md5', '/h/h.txt'), isNotNull);
  });

  test('Trash: listed at the top; delete trashes, restore brings back, delete there is for good', () async {
    await client.createDirectory('/t');
    await client.createDirectory('/u');
    await client.uploadFile(await localFile('a.txt', 'a'), '/t/a.txt', (_) {});
    await client.uploadFile(await localFile('b.txt', 'b'), '/t/b.txt', (_) {});
    await client.uploadFile(await localFile('c.txt', 'c'), '/t/c.txt', (_) {});
    final trash = '/${GoogleDriveClient.trashName}';
    expect((await client.listDirectory('/')).map((e) => e.name), contains(GoogleDriveClient.trashName));
    expect(await client.listDirectory(trash), isEmpty);
    for (final n in ['a', 'b', 'c']) {
      await client.delete('/t/$n.txt', false);
    }
    expect(await client.listDirectory('/t'), isEmpty);
    expect((await client.listDirectory(trash)).map((e) => e.name).toSet(), {'a.txt', 'b.txt', 'c.txt'});
    // Restore: back where it was
    await client.restore('$trash/a.txt');
    expect((await client.listDirectory('/t')).map((e) => e.name), ['a.txt']);
    // Moved out of the Trash: restored into that folder
    await client.rename('$trash/b.txt', '/u/b.txt');
    expect((await client.listDirectory('/u')).map((e) => e.name), ['b.txt']);
    // Delete in the Trash: gone for good (only what the last listing showed)
    await expectLater(client.delete('$trash/c.txt', false), throwsException); // (restores made the list stale)
    await client.listDirectory(trash);
    await client.delete('$trash/c.txt', false);
    expect(drive.items.values.where((v) => v['name'] == 'c.txt'), isEmpty);
    expect(await client.listDirectory(trash), isEmpty);
    // Nothing goes into the Trash
    await expectLater(client.uploadFile(await localFile('d.txt', 'd'), '$trash/d.txt', (_) {}), throwsException);
    await expectLater(client.createDirectory('$trash/x'), throwsException);
  });

  test('a real folder named like the Trash folder is shown numbered', () async {
    // (Made elsewhere: in the app the name is the Trash folder's)
    drive.items['realTrash'] = {'name': 'Trash', 'mimeType': 'application/vnd.google-apps.folder', 'parent': 'root'};
    final names = (await client.listDirectory('/')).map((e) => e.name).toList();
    expect(names.where((n) => n == GoogleDriveClient.trashName).length, 1);
    expect(names, contains('Trash (2)'));
    final real = drive.items.entries.firstWhere((e) => e.value['name'] == 'Trash').key;
    expect(await client.pathOfId(real), '/Trash (2)');
  });

  test('a subfolder replaced elsewhere: its old contents are forgotten', () async {
    await client.createDirectory('/p');
    await client.createDirectory('/p/a');
    await client.uploadFile(await localFile('k.txt', 'k'), '/p/a/k.txt', (_) {});
    // Elsewhere: /p/a trashed and a new, empty /p/a made
    final p = drive.items.entries.firstWhere((x) => x.value['name'] == 'p').key;
    final oldA = drive.items.entries.firstWhere((x) => x.value['name'] == 'a').key;
    drive.items.remove(oldA);
    drive.items['newA'] = {'name': 'a', 'mimeType': 'application/vnd.google-apps.folder', 'parent': p};
    await client.listDirectory('/p');
    await client.uploadFile(await localFile('k2.txt', 'kk'), '/p/a/k.txt', (_) {});
    final inNew = drive.childrenOf('newA');
    expect(inNew.length, 1); // uploaded into the new folder, not PATCHed into the old file
  });
}
