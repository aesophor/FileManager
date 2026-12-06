import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:path/path.dart' as p;

import 'remote_client.dart';

/// Google sign-in on the phone (Google Play Services) for Drive access.
class GoogleDriveAuth {
  /// OAuth "Web application" client of the FileManager Cloud project. Android
  /// sign-in needs it as the server client ID; no client secret is involved.
  static const _serverClientId = '478018408726-nt6apk5oe68q4bapu0gljv8cqahjm4pd.apps.googleusercontent.com';
  static const scopes = ['https://www.googleapis.com/auth/drive'];

  static Future<void>? _init;

  static Future<void> _ensureInit() =>
      _init ??= GoogleSignIn.instance.initialize(serverClientId: _serverClientId);

  /// Asks the user to pick an account and allow Drive access. Returns the account.
  static Future<GoogleSignInAccount> signIn() async {
    await _ensureInit();
    final account = await GoogleSignIn.instance.authenticate(scopeHint: scopes);
    try {
      await account.authorizationClient.authorizeScopes(scopes);
    } on GoogleSignInException catch (e) {
      // Closing Google's "Access blocked" page (account not a test user of this
      // app) also ends here as canceled
      if (e.code == GoogleSignInExceptionCode.canceled) throw GoogleDriveAccessDenied(account.email);
      rethrow;
    }
    return account;
  }

  /// An access token for [email]'s Drive. Asks Play Services for it directly
  /// (by account email), without the sign-in step: that one opens invisible
  /// Google screens over the app, which offline blocked every tap for 10-15 s.
  /// Google's consent screen shows only when access was revoked / expired.
  static Future<String> token(String email) async {
    await _ensureInit();
    Future<ClientAuthorizationTokenData?> request(bool prompt) =>
        GoogleSignInPlatform.instance.clientAuthorizationTokensForScopes(
          ClientAuthorizationTokensForScopesParameters(
            request: AuthorizationRequestDetails(
              scopes: scopes,
              userId: null,
              email: email,
              promptIfUnauthorized: prompt,
            ),
          ),
        );
    final tokens = await request(false) ?? await request(true);
    if (tokens == null) throw Exception('Google Drive access was not granted');
    return tokens.accessToken;
  }

  static Future<void> clearToken(String token) async {
    try {
      await GoogleSignInPlatform.instance.clearAuthorizationToken(ClearAuthorizationTokenParams(accessToken: token));
    } catch (_) {}
  }
}

/// Drive access wasn't granted after picking [email]: refused on the consent
/// screen, or Google blocked the account (not a test user of this build).
class GoogleDriveAccessDenied implements Exception {
  final String email;
  const GoogleDriveAccessDenied(this.email);
  @override
  String toString() => 'Google Drive access was not granted for $email';
}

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
  GoogleDriveClient({required this.email});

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
  final Map<String, _DriveNode> _nodes = {'/': const _DriveNode('root', _folderMime)};

  @override
  Future<void> connect() async {
    _token = await GoogleDriveAuth.token(email);
  }

  @override
  Future<void> disconnect() async {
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
    for (var attempt = 0;; attempt++) {
      _token ??= await GoogleDriveAuth.token(email);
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
        await GoogleDriveAuth.clearToken(_token!);
        _token = null;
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
    for (final f in files) {
      final mime = f['mimeType'] as String;
      final isFolder = mime == _folderMime;
      final export = _exports[mime];
      // Other Google-native items (Forms, Sites, shortcuts...) have no file content
      if (!isFolder && mime.startsWith('application/vnd.google-apps.') && export == null) continue;
      var name = (f['name'] as String).replaceAll('/', '∕');
      if (export != null) name += export.$2;
      if (!isSafeRemoteName(name)) continue;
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
    return out;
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
    try {
      await for (final chunk in res) {
        sink.add(chunk);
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
      await for (final chunk in file.openRead()) {
        req.add(chunk);
        sent += chunk.length;
        if (size > 0) onProgress(sent / size);
      }
    });
    final created = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    _nodes[remotePath] = _DriveNode(created['id'] as String, '${created['mimeType']}');
    onProgress(1);
  }
}
