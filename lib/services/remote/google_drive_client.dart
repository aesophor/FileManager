import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'remote_client.dart';

class _DriveNode {
  final String id;
  final String mimeType;
  const _DriveNode(this.id, this.mimeType);
  bool get isFolder => mimeType == GoogleDriveClient._folderMime;
}

/// "My Drive" as a remote folder tree. Drive addresses files by ID, so paths
/// are resolved name by name (cached). Google Docs / Sheets / Slides /
/// Drawings appear as .docx / .xlsx / .pptx / .png and download as exports.
class GoogleDriveClient implements RemoteClient {
  final String email;

  /// Access tokens from the user's own OAuth client ([fresh]: the last one was
  /// refused). It caches and renews them, so it's asked before every request.
  final Future<String> Function(bool fresh) tokenSource;

  /// [cacheKey]: clients with the same key (one connection's upload / download
  /// / browsing clients) share the path → ID cache, so a file deleted, renamed
  /// or replaced through one isn't still the old ID for the others (an upload
  /// would land in a trashed folder, or overwrite the renamed file).
  GoogleDriveClient({required this.email, required this.tokenSource, String? cacheKey})
      : _nodes = cacheKey == null ? _newNodes() : _sharedNodes.putIfAbsent(cacheKey, _newNodes);

  static final Map<String, Map<String, _DriveNode>> _sharedNodes = {};
  static Map<String, _DriveNode> _newNodes() => {'/': const _DriveNode('root', _folderMime)};

  /// Empties the cache shared under [cacheKey] (session closed, account replaced).
  static void forgetNodes(String cacheKey) => _clear(_sharedNodes[cacheKey]);

  static void _clear(Map<String, _DriveNode>? nodes) => nodes?.removeWhere((k, _) => k != '/');

  static const _api = 'https://www.googleapis.com/drive/v3';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3';
  static const _folderMime = 'application/vnd.google-apps.folder';

  /// Google-native type → (export MIME type, extension added to the name).
  static const _exports = {
    'application/vnd.google-apps.document': (
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      '.docx'
    ),
    'application/vnd.google-apps.spreadsheet': (
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      '.xlsx'
    ),
    'application/vnd.google-apps.presentation': (
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      '.pptx'
    ),
    'application/vnd.google-apps.drawing': ('image/png', '.png'),
  };

  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  String? _token;
  final Map<String, _DriveNode> _nodes;

  @override
  Future<void> connect() async {
    _token = await tokenSource(false);
  }

  @override
  Future<void> disconnect() async {
    // (Dropped after an error: like a new client, nothing cached is trusted)
    _clear(_nodes);
    _http.close(force: true);
  }

  static String _norm(String path) {
    var s = p.posix.normalize(path.isEmpty ? '/' : path);
    if (!s.startsWith('/')) s = '/$s';
    return s;
  }

  /// Sends a request with the access token, refreshing it once on 401.
  Future<HttpClientResponse> _send(
    String method,
    Uri url, {
    Object? json,
    Map<String, String> headers = const {},
    Future<void> Function(HttpClientRequest req)? body,
  }) async {
    var fresh = false;
    for (var attempt = 0;; attempt++) {
      _token = await tokenSource(fresh);
      final req = await _http.openUrl(method, url);
      req.headers.set('Authorization', 'Bearer $_token');
      headers.forEach(req.headers.set);
      if (json != null) {
        final bytes = utf8.encode(jsonEncode(json));
        req.headers.contentType = ContentType.json;
        req.contentLength = bytes.length;
        req.add(bytes);
      } else if (body != null) {
        await body(req);
      } else if (method != 'GET') {
        req.contentLength = 0;
      }
      final res = await req.close();
      if (res.statusCode == 401 && attempt == 0 && body == null) {
        await res.drain<void>();
        _token = null;
        fresh = true;
        continue;
      }
      if (res.statusCode >= 400) {
        final text = await utf8.decodeStream(res);
        var msg = text;
        try {
          msg = (jsonDecode(text)['error']['message'] as String?) ?? text;
        } catch (_) {}
        throw Exception('Google Drive error ${res.statusCode}: $msg');
      }
      return res;
    }
  }

  Future<Map<String, dynamic>> _json(String method, Uri url, {Object? json}) async {
    final res = await _send(method, url, json: json);
    final text = await utf8.decodeStream(res);
    return text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  Uri _uri(String base, String path, [Map<String, String>? query]) =>
      Uri.parse('$base$path').replace(queryParameters: query);

  /// Children of folder [id], named as shown here (duplicates numbered, '/' replaced).
  Future<List<(String, Map<String, dynamic>)>> _children(String id) async {
    final files = <Map<String, dynamic>>[];
    String? page;
    do {
      final res = await _json(
        'GET',
        _uri(_api, '/files', {
          'q': "'$id' in parents and trashed = false",
          'fields': 'nextPageToken, files(id, name, mimeType, size, modifiedTime)',
          'pageSize': '1000',
          'orderBy': 'folder,name',
          if (page != null) 'pageToken': page,
        }),
      );
      files.addAll((res['files'] as List).cast<Map<String, dynamic>>());
      page = res['nextPageToken'] as String?;
    } while (page != null);

    final used = <String>{};
    final out = <(String, Map<String, dynamic>)>[];
    var leftOut = 0;
    for (final f in files) {
      final mime = f['mimeType'] as String;
      final isFolder = mime == _folderMime;
      final export = _exports[mime];
      // Other Google-native items (Forms, Sites, shortcuts...) have no file content
      if (!isFolder && mime.startsWith('application/vnd.google-apps.') && export == null) {
        leftOut++;
        continue;
      }
      var name = (f['name'] as String).replaceAll('/', '∕');
      if (export != null) name += export.$2;
      if (!isSafeRemoteName(name)) {
        leftOut++;
        continue;
      }
      // Drive allows several items with one name; number the extras
      if (used.contains(name.toLowerCase())) {
        final ext = isFolder ? '' : p.extension(name);
        final stem = name.substring(0, name.length - ext.length);
        var n = 2;
        while (used.contains('$stem ($n)$ext'.toLowerCase())) {
          n++;
        }
        name = '$stem ($n)$ext';
      }
      used.add(name.toLowerCase());
      out.add((name, f));
    }
    _leftOutById[id] = leftOut;
    return out;
  }

  /// Per folder id: items its last listing left out (Forms, Sites, shortcuts...).
  final Map<String, int> _leftOutById = {};

  @override
  String? moveProblem(String path) {
    path = _norm(path);
    final node = _nodes[path];
    if (node == null) return null;
    final name = p.posix.basename(path);
    if (!node.isFolder) {
      return _exports.containsKey(node.mimeType)
          ? '"$name" is a Google Docs file: it can be copied (exported), not moved'
          : null;
    }
    final leftOut = _leftOutById[node.id] ?? 0;
    if (leftOut > 0) {
      return '"$name" holds $leftOut Google item${leftOut == 1 ? '' : 's'} that can\'t be copied (Forms, Sites, shortcuts...), so it can\'t be moved';
    }
    // Google Docs inside: only exports of them would arrive
    final exports = _nodes.entries
        .where((e) => p.posix.dirname(e.key) == path && _exports.containsKey(e.value.mimeType))
        .length;
    if (exports > 0) {
      return '"$name" holds $exports Google Docs file${exports == 1 ? '' : 's'}: they can be copied (exported), not moved';
    }
    return null;
  }

  Future<_DriveNode> _resolve(String path) async {
    path = _norm(path);
    final cached = _nodes[path];
    if (cached != null) return cached;
    final parent = await _resolve(p.posix.dirname(path));
    if (!parent.isFolder) throw FileSystemException('Not a folder', p.posix.dirname(path));
    await listDirectory(p.posix.dirname(path));
    final node = _nodes[path];
    if (node == null) throw FileSystemException('Not found', path);
    return node;
  }

  Future<_DriveNode?> _tryResolve(String path) async {
    try {
      return await _resolve(path);
    } on FileSystemException {
      return null;
    }
  }

  void _forget(String path) {
    path = _norm(path);
    _nodes.removeWhere((k, _) => k == path || k.startsWith('$path/'));
  }

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    path = _norm(path);
    final dir = await _resolve(path);
    final children = await _children(dir.id);
    _nodes.removeWhere((k, _) => k != path && p.posix.dirname(k) == path);
    final items = <RemoteFileItem>[];
    for (final (name, f) in children) {
      final childPath = p.posix.join(path, name);
      final mime = f['mimeType'] as String;
      _nodes[childPath] = _DriveNode(f['id'] as String, mime);
      items.add(RemoteFileItem(
        name: name,
        path: childPath,
        isDirectory: mime == _folderMime,
        size: int.tryParse('${f['size'] ?? 0}') ?? 0,
        modified: DateTime.tryParse('${f['modifiedTime']}')?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0),
      ));
    }
    return items;
  }

  /// The real Drive name for a shown [name] of a file with [mime].
  static String _driveName(String name, String mime) {
    final ext = _exports[mime]?.$2;
    if (ext != null && name.toLowerCase().endsWith(ext)) name = name.substring(0, name.length - ext.length);
    return name.replaceAll('∕', '/');
  }

  @override
  Future<void> createDirectory(String path) async {
    path = _norm(path);
    final parent = await _resolve(p.posix.dirname(path));
    final res = await _json('POST', _uri(_api, '/files', {'fields': 'id'}), json: {
      'name': _driveName(p.posix.basename(path), _folderMime),
      'mimeType': _folderMime,
      'parents': [parent.id],
    });
    _nodes[path] = _DriveNode(res['id'] as String, _folderMime);
  }

  /// Moves to the Drive trash (restorable for 30 days) rather than erasing.
  @override
  Future<void> delete(String path, bool isDir) async {
    final node = await _resolve(path);
    if (node.id == 'root') throw Exception('Cannot delete My Drive');
    await _json('PATCH', _uri(_api, '/files/${node.id}', {'fields': 'id'}), json: {'trashed': true});
    _forget(path);
  }

  @override
  Future<void> rename(String from, String to) async {
    from = _norm(from);
    to = _norm(to);
    final node = await _resolve(from);
    final oldParent = p.posix.dirname(from);
    final newParent = p.posix.dirname(to);
    final query = {'fields': 'id'};
    if (oldParent != newParent) {
      query['addParents'] = (await _resolve(newParent)).id;
      query['removeParents'] = (await _resolve(oldParent)).id;
    }
    await _json('PATCH', _uri(_api, '/files/${node.id}', query),
        json: {'name': _driveName(p.posix.basename(to), node.mimeType)});
    _forget(from);
    _nodes[to] = node;
  }

  @override
  Future<void> chmod(String path, int mode) => throw UnsupportedError('Google Drive has no file permissions');

  @override
  Future<RemoteSpace?> getSpace(String path) async {
    final res = await _json('GET', _uri(_api, '/about', {'fields': 'storageQuota(limit, usage)'}));
    final quota = res['storageQuota'] as Map<String, dynamic>?;
    final limit = int.tryParse('${quota?['limit']}');
    final usage = int.tryParse('${quota?['usage']}') ?? 0;
    if (limit == null) return null; // unlimited
    return RemoteSpace(total: limit, free: (limit - usage).clamp(0, limit));
  }

  @override
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress) async {
    final node = await _resolve(remotePath);
    if (node.isFolder) throw Exception('Is a folder: $remotePath');
    final export = _exports[node.mimeType];
    final url = export != null
        ? _uri(_api, '/files/${node.id}/export', {'mimeType': export.$1})
        : _uri(_api, '/files/${node.id}', {'alt': 'media'});
    final res = await _send('GET', url);
    final total = res.contentLength;
    final file = File(localPath);
    final sink = file.openWrite();
    var done = 0;
    var unflushed = 0;
    try {
      await for (final chunk in res) {
        sink.add(chunk);
        // Wait for the disk every 4 MB: a slow SD card / USB drive behind a fast
        // network would otherwise queue the whole file in memory
        if ((unflushed += chunk.length) >= 4 << 20) {
          await sink.flush();
          unflushed = 0;
        }
        done += chunk.length;
        if (total > 0) onProgress(done / total);
      }
    } finally {
      await sink.flush();
      await sink.close();
    }
    onProgress(1);
  }

  /// Resumable upload; replaces the content of an existing file with that name.
  @override
  Future<void> uploadFile(String localPath, String remotePath, Function(double progress) onProgress) async {
    remotePath = _norm(remotePath);
    final file = File(localPath);
    final size = await file.length();
    final existing = await _tryResolve(remotePath);
    final replace = existing != null && !existing.isFolder && !_exports.containsKey(existing.mimeType);

    final Uri start;
    final Map<String, Object> meta;
    final String method;
    if (replace) {
      method = 'PATCH';
      start = _uri(_upload, '/files/${existing.id}', {'uploadType': 'resumable', 'fields': 'id,mimeType'});
      meta = {};
    } else {
      method = 'POST';
      final parent = await _resolve(p.posix.dirname(remotePath));
      start = _uri(_upload, '/files', {'uploadType': 'resumable', 'fields': 'id,mimeType'});
      meta = {
        'name': _driveName(p.posix.basename(remotePath), ''),
        'parents': [parent.id],
      };
    }
    final session = await _send(method, start, json: meta, headers: {'X-Upload-Content-Length': '$size'});
    await session.drain<void>();
    final location = session.headers.value('location');
    if (location == null) throw Exception('Google Drive did not start the upload');

    final res = await _send('PUT', Uri.parse(location), body: (req) async {
      req.contentLength = size;
      var sent = 0;
      // addStream waits for the socket to take each chunk; req.add in a loop
      // queued the whole file in memory (big uploads ran the app out of memory)
      await req.addStream(file.openRead().map((chunk) {
        sent += chunk.length;
        if (size > 0) onProgress(sent / size);
        return chunk;
      }));
    });
    final created = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    _nodes[remotePath] = _DriveNode(created['id'] as String, '${created['mimeType']}');
    onProgress(1);
  }
}
