import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'remote_client.dart';

class _DriveNode {
  final String id;
  final String mimeType;
  final String? md5; // content checksum (files with content only)
  final int? size; // as listed (a Google Docs file: its size on Drive, not its export's)
  const _DriveNode(this.id, this.mimeType, [this.md5, this.size]);
  bool get isFolder => mimeType == GoogleDriveClient._folderMime;
}

/// What a client knows about one Drive: path → item, and when each folder was
/// last listed in full (so a name missing from it doesn't exist there).
class _DriveCache {
  final Map<String, _DriveNode> nodes = {'/': const _DriveNode('root', GoogleDriveClient._folderMime)};
  final Map<String, DateTime> listed = {};

  /// Google Docs files renamed / moved through a client: Drive's modified
  /// time just before and after (Drive changes it though the content stays).
  final Map<String, ({DateTime before, DateTime after})> renamedAt = {};

  /// Bumped by every change made through a client (upload, new folder, rename,
  /// delete): a listing that ran meanwhile may not show it.
  int edits = 0;

  /// Bumped by [clear]: a lookup that ran meanwhile looks again.
  int generation = 0;

  /// Items of the biggest folder listed: the limit stays above it, or working
  /// in that folder would empty the cache at every step.
  int biggestFolder = 0;

  void clear() {
    nodes.removeWhere((k, _) => k != '/');
    listed.clear();
    renamedAt.clear();
    generation++;
  }
}

/// An upload's content was refused for now: start it over after a wait.
class _UploadAgain implements Exception {
  final GoogleDriveException error;
  final Duration? retryAfter;
  _UploadAgain(this.error, this.retryAfter);
}

/// An error response from the Drive API.
class GoogleDriveException implements Exception {
  final int status;
  final String reason; // errors[0].reason, e.g. rateLimitExceeded
  final String message;
  final Duration? retryAfter;
  GoogleDriveException(this.status, this.reason, this.message, [this.retryAfter]);

  /// Google asks to slow down: nothing was done, the same request can be sent again.
  bool get isRateLimit =>
      status == 429 || (status == 403 && (reason == 'rateLimitExceeded' || reason == 'userRateLimitExceeded'));

  /// Google's side failed for now.
  bool get isServerError => status == 500 || status == 502 || status == 503 || status == 504;

  @override
  String toString() => 'Google Drive error $status: $message';
}

/// "My Drive" as a remote folder tree. Drive addresses files by ID, so paths
/// are resolved name by name (cached). Google Docs / Sheets / Slides /
/// Drawings appear as .gdoc / .gsheet / .gslides / .gdraw (as in Google Drive
/// for desktop) and download as .docx / .xlsx / .pptx / .png exports.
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
      : _cache = cacheKey == null ? _DriveCache() : _sharedCaches.putIfAbsent(cacheKey, _DriveCache.new);

  static final Map<String, _DriveCache> _sharedCaches = {};

  /// The Drive ID of [path] as known to the cache shared under [cacheKey]
  /// (listed, downloaded or uploaded through it), or null. Never asks Drive.
  static String? cachedIdOf(String cacheKey, String path) => _sharedCaches[cacheKey]?.nodes[_norm(path)]?.id;

  /// The MD5 checksum of [path]'s content from its last listing, or null
  /// (not listed through that cache, a folder, a Google Docs file).
  static String? cachedMd5Of(String cacheKey, String path) => _sharedCaches[cacheKey]?.nodes[_norm(path)]?.md5;

  /// A Google Docs file just renamed / moved to [path] through that cache's
  /// client: Drive's modified time before and after (taken: read once).
  static ({DateTime before, DateTime after})? takeRenameTimes(String cacheKey, String path) =>
      _sharedCaches[cacheKey]?.renamedAt.remove(_norm(path));

  /// Whether [path] is a Google Docs / Sheets / Slides / Drawings file
  /// (downloaded as an export), as far as that cache knows.
  static bool cachedIsExport(String cacheKey, String path) =>
      _exports.containsKey(_sharedCaches[cacheKey]?.nodes[_norm(path)]?.mimeType);

  /// The name a download of Google Docs file [path] gets ("Notes.gdoc" →
  /// "Notes.docx"), or null: not one. Unknown to that cache (emptied): told
  /// by its name.
  static String? exportNameOf(String cacheKey, String path) {
    final name = p.posix.basename(path);
    final mime = _sharedCaches[cacheKey]?.nodes[_norm(path)]?.mimeType;
    if (mime == null) return exportNameFor(name);
    final export = _exports[mime];
    if (export == null || !name.toLowerCase().endsWith(export.shown)) return null;
    return name.substring(0, name.length - export.shown.length) + export.ext;
  }

  /// By the name only: "Notes.gdoc" → "Google Docs"; null for other names.
  static String? typeNameFor(String name) =>
      _exports.values.where((e) => name.toLowerCase().endsWith(e.shown)).firstOrNull?.type;

  /// By the name only: "Notes.gdoc" → "Notes.docx"; null for other names.
  static String? exportNameFor(String name) {
    final export = _exports.values.where((e) => name.toLowerCase().endsWith(e.shown)).firstOrNull;
    return export == null ? null : name.substring(0, name.length - export.shown.length) + export.ext;
  }

  /// Google Docs file [path]'s page (opens in the Google Docs / Sheets /
  /// Slides app, or the browser), or null: not one.
  Future<String?> webUrl(String path) async {
    final node = await _resolve(path);
    final web = _exports[node.mimeType]?.web;
    return web == null ? null : 'https://docs.google.com/$web/d/${node.id}/edit';
  }

  /// Whether [path] is a Google Docs file as shown: known to that cache, or
  /// (not known: emptied) by its name.
  static bool shownAsExport(String cacheKey, String path) {
    final mime = _sharedCaches[cacheKey]?.nodes[_norm(path)]?.mimeType;
    return mime != null ? _exports.containsKey(mime) : typeNameFor(p.posix.basename(path)) != null;
  }

  /// Empties the cache shared under [cacheKey] (session closed, account replaced).
  static void forgetNodes(String cacheKey) => _sharedCaches[cacheKey]?.clear();

  /// How long a full listing of a folder is trusted to say a name isn't there.
  /// Uploading many files into one folder needs no listing per file; a file
  /// added by someone else within this time can get a second item of that name.
  static const listingTrust = Duration(seconds: 60);

  /// The folder in "/" that shows My Drive's Trash (not a Drive folder).
  static const trashName = 'Trash';
  static const _trashId = '__trash__';

  /// Whether [path] is the Trash folder or inside it.
  static bool isTrashPath(String path) {
    final n = _norm(path);
    return n == '/$trashName' || n.startsWith('/$trashName/');
  }

  static void _noTrashChanges(String path) {
    if (isTrashPath(path)) throw Exception('The Trash can\'t be changed: restore items first');
  }

  /// Most paths remembered (about 150 bytes each, so ~3 MB). Past it all are
  /// forgotten, and folders are listed again as they're needed.
  static int maxCachedPaths = 20000;

  @visibleForTesting
  int get cachedPaths => _nodes.length;

  /// (Only at the start of an operation: never while one is adding a
  /// listing's items)
  void _limitCache() {
    if (_nodes.length > maxCachedPaths + _cache.biggestFolder) _cache.clear();
  }

  /// Retries of a request Google refused for now (rate limit, server error),
  /// waiting 1, 2, 4, 8, 16 s (+ up to 1 s) in between, or what Retry-After says.
  static const maxRetries = 5;

  /// Tests: the wait before retry [attempt] (0-based).
  static Duration Function(int attempt, Duration? retryAfter) backoff = _backoff;

  static final _random = Random();

  static Duration _backoff(int attempt, Duration? retryAfter) {
    if (retryAfter != null) return retryAfter > const Duration(seconds: 60) ? const Duration(seconds: 60) : retryAfter;
    return Duration(milliseconds: (1000 << attempt) + _random.nextInt(1000));
  }

  /// Tests: Drive API base URLs (a local fake server).
  static String apiBase = 'https://www.googleapis.com/drive/v3';
  static String uploadBase = 'https://www.googleapis.com/upload/drive/v3';

  static String get _api => apiBase;
  static String get _upload => uploadBase;
  static const _folderMime = 'application/vnd.google-apps.folder';

  /// Google-native type → its export ([mime], [ext]), the extension added to
  /// its name in a listing ([shown]) and its page on docs.google.com ([web]).
  static const _exports = <String, ({String mime, String ext, String shown, String web, String type})>{
    'application/vnd.google-apps.document': (
      mime: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      ext: '.docx',
      shown: '.gdoc',
      web: 'document',
      type: 'Google Docs',
    ),
    'application/vnd.google-apps.spreadsheet': (
      mime: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      ext: '.xlsx',
      shown: '.gsheet',
      web: 'spreadsheets',
      type: 'Google Spreadsheet',
    ),
    'application/vnd.google-apps.presentation': (
      mime: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      ext: '.pptx',
      shown: '.gslides',
      web: 'presentation',
      type: 'Google Slides',
    ),
    'application/vnd.google-apps.drawing': (mime: 'image/png', ext: '.png', shown: '.gdraw', web: 'drawings', type: 'Google Drawing'),
  };

  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  String? _token;
  final _DriveCache _cache;
  Map<String, _DriveNode> get _nodes => _cache.nodes;

  @override
  Future<void> connect() async {
    _token = await tokenSource(false);
  }

  @override
  Future<void> disconnect() async {
    // (Dropped after an error: like a new client, nothing cached is trusted)
    _cache.clear();
    _http.close(force: true);
  }

  static String _norm(String path) {
    var s = p.posix.normalize(path.isEmpty ? '/' : path);
    if (!s.startsWith('/')) s = '/$s';
    return s;
  }

  /// Sends a request with the access token, refreshing it once on 401.
  /// Rate limits are retried after a wait; server errors too when [idempotent]
  /// (sent twice, it does no more than once). A request with a streamed [body]
  /// isn't retried here: the caller starts it over ([uploadFile]).
  Future<HttpClientResponse> _send(
    String method,
    Uri url, {
    Object? json,
    Map<String, String> headers = const {},
    Future<void> Function(HttpClientRequest req)? body,
    bool idempotent = true,
    bool resendable = false, // [body] can be written again (a token renewal)
  }) async {
    var fresh = false;
    var refreshed = false;
    var retries = 0;
    for (;;) {
      _token = await tokenSource(fresh);
      fresh = false; // (a later retry needn't renew it again)
      final req = await _http.openUrl(method, url);
      req.followRedirects = false; // (an upload's status answer is 308)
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
      if (res.statusCode == 401 && !refreshed && (body == null || resendable)) {
        await res.drain<void>();
        _token = null;
        fresh = true;
        refreshed = true;
        continue;
      }
      if (res.statusCode >= 400) {
        final text = await utf8.decodeStream(res);
        var msg = text;
        var reason = '';
        try {
          final error = jsonDecode(text)['error'] as Map<String, dynamic>;
          msg = (error['message'] as String?) ?? text;
          final errors = error['errors'] as List?;
          if (errors != null && errors.isNotEmpty) reason = '${(errors.first as Map)['reason'] ?? ''}';
        } catch (_) {}
        final e = GoogleDriveException(res.statusCode, reason, msg, _retryAfter(res));
        if (body == null && retries < maxRetries && (e.isRateLimit || (idempotent && e.isServerError))) {
          await Future<void>.delayed(backoff(retries++, e.retryAfter));
          continue;
        }
        throw e;
      }
      return res;
    }
  }

  static Duration? _retryAfter(HttpClientResponse res) {
    final secs = int.tryParse(res.headers.value('retry-after') ?? '');
    return secs == null ? null : Duration(seconds: secs);
  }

  Future<Map<String, dynamic>> _json(String method, Uri url, {Object? json, bool idempotent = true}) async {
    final res = await _send(method, url, json: json, idempotent: idempotent);
    final text = await utf8.decodeStream(res);
    return text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  Uri _uri(String base, String path, [Map<String, String>? query]) =>
      Uri.parse('$base$path').replace(queryParameters: query);

  /// Children of folder [id], named as shown here (duplicates numbered, '/' replaced).
  /// [inTrash]: a folder inside the Trash (its items are trashed too).
  /// [top]: My Drive itself, where the name of the Trash folder is taken (a
  /// real folder of that name is shown numbered, "Trash (2)").
  Future<List<(String, Map<String, dynamic>)>> _children(String id, {bool inTrash = false, bool top = false}) async {
    final files = <Map<String, dynamic>>[];
    String? page;
    do {
      final res = await _json(
        'GET',
        _uri(_api, '/files', {
          'q': id == _trashId
              ? "trashed = true and 'me' in owners"
              : inTrash
                  ? "'$id' in parents"
                  : "'$id' in parents and trashed = false",
          'fields': 'nextPageToken, files(id, name, mimeType, size, quotaBytesUsed, modifiedTime, md5Checksum, explicitlyTrashed)',
          'pageSize': '1000',
          'orderBy': 'folder,name',
          if (page != null) 'pageToken': page,
        }),
      );
      // The Trash: what was trashed itself, not the contents of trashed folders
      files.addAll((res['files'] as List)
          .cast<Map<String, dynamic>>()
          .where((f) => id != _trashId || f['explicitlyTrashed'] != false));
      page = res['nextPageToken'] as String?;
    } while (page != null);

    final used = <String>{if (top) trashName.toLowerCase()};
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
      if (export != null) name += export.shown;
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

  /// A listed item's size. Drive often gives none (or 0) for a Google Docs file:
  /// then the storage it uses (quotaBytesUsed), if Drive gives that.
  static int? _listedSize(Map<String, dynamic> f) {
    final size = int.tryParse('${f['size']}');
    if ((size ?? 0) > 0 || !_exports.containsKey(f['mimeType'])) return size;
    final used = int.tryParse('${f['quotaBytesUsed']}');
    return used != null && used > 0 ? used : null;
  }

  /// Per folder id: items its last listing left out (Forms, Sites, shortcuts...).
  final Map<String, int> _leftOutById = {};

  /// Looked up now, not from the cache: the cache may have been emptied
  /// (size limit), and an unknown item must not pass as "nothing in the way".
  @override
  Future<String?> moveProblem(String path) async {
    path = _norm(path);
    final node = await _tryResolve(path);
    if (node == null) return null; // gone: the move itself fails
    final name = p.posix.basename(path);
    if (!node.isFolder) {
      return _exports.containsKey(node.mimeType)
          ? '"$name" is a Google Docs file: it can be copied (exported), not moved'
          : null;
    }
    final children = await _children(node.id); // (also counts what it leaves out)
    final leftOut = _leftOutById[node.id] ?? 0;
    if (leftOut > 0) {
      return '"$name" holds $leftOut Google item${leftOut == 1 ? '' : 's'} that can\'t be copied (Forms, Sites, shortcuts...), so it can\'t be moved';
    }
    // Google Docs inside: only exports of them would arrive
    final exports = children.where((c) => _exports.containsKey(c.$2['mimeType'])).length;
    if (exports > 0) {
      return '"$name" holds $exports Google Docs file${exports == 1 ? '' : 's'}: they can be copied (exported), not moved';
    }
    return null;
  }

  Future<_DriveNode> _resolve(String path, {bool again = false}) async {
    path = _norm(path);
    final cached = _nodes[path];
    if (cached != null) return cached;
    final folder = p.posix.dirname(path);
    final parent = await _resolve(folder);
    if (!parent.isFolder) throw FileSystemException('Not a folder', folder);
    // Listed in full a moment ago (or created here): not there
    final listed = _cache.listed[folder];
    if (listed != null && DateTime.now().difference(listed) < listingTrust) {
      throw FileSystemException('Not found', path);
    }
    final generation = _cache.generation;
    await listDirectory(folder);
    final node = _nodes[path];
    if (node == null) {
      // Everything was forgotten meanwhile (size limit): look again
      if (_cache.generation != generation && !again) return _resolve(path, again: true);
      throw FileSystemException('Not found', path);
    }
    return node;
  }

  /// Where the item with Drive ID [id] is now, as this client names paths
  /// (the names its listings give), or null: trashed, deleted, not in My
  /// Drive, or not found by the listings.
  Future<String?> pathOfId(String id) async {
    try {
      final rootId = (await _json('GET', _uri(_api, '/files/root', {'fields': 'id'})))['id'] as String;
      final chain = <String>[]; // [id] and its folders up to (not incl.) My Drive
      var current = id;
      for (var depth = 0; current != rootId; depth++) {
        if (depth > 64) return null;
        final f = await _json('GET', _uri(_api, '/files/$current', {'fields': 'parents, trashed'}));
        if (f['trashed'] == true) return null;
        final parents = (f['parents'] as List?)?.cast<String>();
        if (parents == null || parents.isEmpty) return null; // shared with me, other drives
        chain.add(current);
        current = parents.first;
      }
      var path = '/';
      var parent = rootId;
      for (final child in chain.reversed) {
        final hit = (await _children(parent, top: parent == rootId)).where((c) => c.$2['id'] == child).firstOrNull;
        if (hit == null) return null;
        path = p.posix.join(path, hit.$1);
        _nodes[path] = _DriveNode(child, hit.$2['mimeType'] as String);
        parent = child;
      }
      return path;
    } on GoogleDriveException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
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
    bool under(String k) => k == path || k.startsWith('$path/');
    _nodes.removeWhere((k, _) => under(k));
    _cache.listed.removeWhere((k, _) => under(k));
  }

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    path = _norm(path);
    _limitCache();
    final dir = await _resolve(path);
    final started = DateTime.now();
    final edits = _cache.edits;
    final children = await _children(dir.id, inTrash: isTrashPath(path), top: path == '/');
    _cache.biggestFolder = max(_cache.biggestFolder, children.length);
    final fresh = {for (final (name, f) in children) p.posix.join(path, name): f['id'] as String};
    // Changed through another client (upload lane) while this listing ran:
    // what it made may be missing here. Keep what's known, trust nothing.
    final raced = _cache.edits != edits;
    if (!raced) {
      // Gone, or now another item under that name (replaced elsewhere): its
      // contents and listing are stale too
      final stale = _nodes.entries
          .where((e) =>
              e.key != path && e.key != '/$trashName' && p.posix.dirname(e.key) == path && fresh[e.key] != e.value.id)
          .map((e) => e.key)
          .toList();
      stale.forEach(_forget);
      // (Subfolders' own listings stay: same ID, their contents weren't listed again)
      _cache.listed[path] = started;
    }
    final items = <RemoteFileItem>[];
    for (final (name, f) in children) {
      final childPath = p.posix.join(path, name);
      final mime = f['mimeType'] as String;
      final id = f['id'] as String;
      if (_nodes[childPath]?.id != id) _forget(childPath); // (raced: replaced meanwhile)
      final size = _listedSize(f);
      _nodes[childPath] = _DriveNode(id, mime, f['md5Checksum'] as String?, size);
      items.add(RemoteFileItem(
        name: name,
        path: childPath,
        isDirectory: mime == _folderMime,
        size: size ?? 0,
        modified: DateTime.tryParse('${f['modifiedTime']}')?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0),
      ));
    }
    if (path == '/') {
      // My Drive's Trash, as a folder at the top
      _nodes['/$trashName'] = const _DriveNode(_trashId, _folderMime);
      items.add(RemoteFileItem(
          name: trashName, path: '/$trashName', isDirectory: true, size: 0, modified: DateTime.fromMillisecondsSinceEpoch(0)));
    }
    return items;
  }

  /// Takes [path] (in the Trash) out of the Trash, back where it was.
  Future<void> restore(String path) async {
    path = _norm(path);
    if (p.posix.dirname(path) != '/$trashName') throw Exception('Only items at the top of the Trash can be restored');
    final node = await _resolve(path);
    await _json('PATCH', _uri(_api, '/files/${node.id}', {'fields': 'id'}), json: {'trashed': false});
    // Its folder is in the Trash too (trashed after it): it would stay trashed
    // and be listed nowhere; it goes to the top of My Drive instead
    final now = await _json('GET', _uri(_api, '/files/${node.id}', {'fields': 'trashed, parents'}));
    if (now['trashed'] == true) {
      final rootId = (await _json('GET', _uri(_api, '/files/root', {'fields': 'id'})))['id'] as String;
      final parents = ((now['parents'] as List?) ?? const []).join(',');
      await _json('PATCH',
          _uri(_api, '/files/${node.id}', {'fields': 'id', 'addParents': rootId, if (parents.isNotEmpty) 'removeParents': parents}),
          json: {'trashed': false});
    }
    _forget(path);
    _cache.listed.clear(); // (where it went back to isn't known here)
    _cache.edits++;
  }

  /// The real Drive name for a shown [name] of a file with [mime].
  static String _driveName(String name, String mime) {
    final ext = _exports[mime]?.shown;
    if (ext != null && name.toLowerCase().endsWith(ext)) name = name.substring(0, name.length - ext.length);
    return name.replaceAll('∕', '/');
  }

  @override
  Future<void> createDirectory(String path) async {
    path = _norm(path);
    _noTrashChanges(path);
    _limitCache();
    final folder = p.posix.dirname(path);
    final parent = await _resolve(folder);
    Map<String, dynamic> res;
    for (var attempt = 0;; attempt++) {
      try {
        // (Not sent again blindly after a server error: it may have made the
        // folder anyway, and a second send would make a second one)
        res = await _json('POST', _uri(_api, '/files', {'fields': 'id'}), idempotent: false, json: {
          'name': _driveName(p.posix.basename(path), _folderMime),
          'mimeType': _folderMime,
          'parents': [parent.id],
        });
        break;
      } on GoogleDriveException catch (e) {
        if (!e.isServerError || attempt >= maxRetries) rethrow;
        await Future<void>.delayed(backoff(attempt, e.retryAfter));
        // Look first: made before the error came back?
        _cache.listed.remove(folder);
        final there = await _tryResolve(path);
        if (there != null && there.isFolder) {
          _cache.edits++;
          return;
        }
      }
    }
    _nodes[path] = _DriveNode(res['id'] as String, _folderMime);
    _cache.edits++;
    _cache.listed[path] = DateTime.now(); // new: empty
  }

  /// Moves to the Drive trash (restorable for 30 days) rather than erasing.
  @override
  Future<void> delete(String path, bool isDir) async {
    final node = await _resolve(path);
    if (node.id == 'root') throw Exception('Cannot delete My Drive');
    if (node.id == _trashId) throw Exception('The Trash can\'t be deleted');
    if (isTrashPath(path)) {
      // In the Trash: deleted for good. Only the item the list showed (names
      // there are numbered per listing; looked up anew, one could be another)
      if (_nodes[path]?.id != node.id || !_cache.listed.containsKey(p.posix.dirname(path))) {
        throw Exception('Refresh the Trash and try again');
      }
      final res = await _send('DELETE', _uri(_api, '/files/${node.id}', {}));
      await res.drain<void>();
    } else {
      await _json('PATCH', _uri(_api, '/files/${node.id}', {'fields': 'id'}), json: {'trashed': true});
    }
    _forget(path);
    _cache.edits++;
  }

  @override
  Future<void> rename(String from, String to) async {
    from = _norm(from);
    to = _norm(to);
    // Out of the Trash into a folder: restored there. Into or within it: no
    _noTrashChanges(to);
    final node = await _resolve(from);
    if (node.id == _trashId) throw Exception('The Trash can\'t be moved');
    final restoring = isTrashPath(from);
    final oldParent = p.posix.dirname(from);
    final newParent = p.posix.dirname(to);
    final query = {'fields': 'id, modifiedTime'};
    // A Google Docs file: its time right before, to tell its local cache file
    // was current then (see [takeRenameTimes])
    _cache.renamedAt.remove(to);
    DateTime? before;
    if (_exports.containsKey(node.mimeType)) {
      try {
        before = DateTime.tryParse(
            '${(await _json('GET', _uri(_api, '/files/${node.id}', {'fields': 'modifiedTime'})))['modifiedTime']}');
      } catch (_) {}
    }
    if (oldParent != newParent) {
      query['addParents'] = (await _resolve(newParent)).id;
      // (Top of the Trash: not a real folder; its folder is where it was trashed from)
      final from = oldParent == '/$trashName'
          ? (((await _json('GET', _uri(_api, '/files/${node.id}', {'fields': 'parents'})))['parents'] as List?) ?? const [])
              .join(',')
          : (await _resolve(oldParent)).id;
      // (Back into the folder it was trashed from: no move)
      if (from.split(',').contains(query['addParents'])) {
        query.remove('addParents');
      } else if (from.isNotEmpty) {
        query['removeParents'] = from;
      }
    }
    final res = await _json('PATCH', _uri(_api, '/files/${node.id}', query),
        json: {'name': _driveName(p.posix.basename(to), node.mimeType), if (restoring) 'trashed': false});
    _forget(from);
    _nodes[to] = node;
    final after = DateTime.tryParse('${res['modifiedTime']}');
    if (before != null && after != null) _cache.renamedAt[to] = (before: before, after: after);
    _cache.edits++;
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
        ? _uri(_api, '/files/${node.id}/export', {'mimeType': export.mime})
        : _uri(_api, '/files/${node.id}', {'alt': 'media'});
    final res = await _send('GET', url);
    final total = res.contentLength;
    // An export's size isn't known before it's made (no Content-Length):
    // progress that keeps moving, reaching half at the size Drive lists
    final estimate = (node.size ?? 0) > 0 ? node.size! : 1 << 20;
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
        onProgress(total > 0 ? done / total : done / (done + estimate));
      }
    } finally {
      await sink.flush();
      await sink.close();
    }
    onProgress(1);
  }

  /// Resumable upload; replaces the content of an existing file with that name.
  /// Refused for now (rate limit, server error): started over after a wait.
  @override
  Future<void> uploadFile(String localPath, String remotePath, Function(double progress) onProgress) async {
    remotePath = _norm(remotePath);
    _noTrashChanges(remotePath);
    _limitCache();
    for (var retries = 0;; retries++) {
      try {
        await _uploadOnce(localPath, remotePath, onProgress);
        onProgress(1);
        return;
      } on _UploadAgain catch (again) {
        // (Other requests were retried by _send already)
        if (retries >= maxRetries) throw again.error;
        await Future<void>.delayed(backoff(retries, again.retryAfter));
        onProgress(0);
      }
    }
  }

  /// Files up to this size go up in one request (details and content
  /// together, "multipart"); larger ones in a resumable session (2+
  /// requests). Google: multipart is for files of 5 MB or less.
  static int multipartMax = 5000000;

  Future<void> _uploadOnce(String localPath, String remotePath, Function(double progress) onProgress) async {
    final file = File(localPath);
    final size = await file.length();
    final existing = await _tryResolve(remotePath);
    final replace = existing != null && !existing.isFolder && !_exports.containsKey(existing.mimeType);
    if (size <= multipartMax) return _uploadMultipart(file, size, remotePath, replace ? existing : null, onProgress);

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
    // (Starting a session creates nothing yet: safe to send again)
    final session = await _send(method, start, json: meta, headers: {'X-Upload-Content-Length': '$size'});
    await session.drain<void>();
    final location = session.headers.value('location');
    if (location == null) throw Exception('Google Drive did not start the upload');

    HttpClientResponse res;
    try {
      res = await _send('PUT', Uri.parse(location), body: (req) async {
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
    } on GoogleDriveException catch (e) {
      if (!e.isServerError && !e.isRateLimit) rethrow;
      // The file may have arrived whole anyway: ask the session before a
      // second upload makes a second file
      final done = await _finishedUpload(location, size);
      if (done == null) {
        // Unknown whether it arrived (the status answer may have failed too):
        // the retry lists the folder, so it replaces the file if it's there
        _cache.listed.remove(p.posix.dirname(remotePath));
        throw _UploadAgain(e, e.retryAfter);
      }
      res = done;
    }
    final created = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    _nodes[remotePath] = _DriveNode(created['id'] as String, '${created['mimeType']}');
    _cache.edits++;
  }

  /// A small file in one request. [existing]: the file it replaces, or null
  /// (a new file).
  Future<void> _uploadMultipart(
      File file, int size, String remotePath, _DriveNode? existing, Function(double progress) onProgress) async {
    final Uri url;
    final Map<String, Object> meta;
    if (existing != null) {
      url = _uri(_upload, '/files/${existing.id}', {'uploadType': 'multipart', 'fields': 'id,mimeType'});
      meta = {};
    } else {
      final parent = await _resolve(p.posix.dirname(remotePath));
      url = _uri(_upload, '/files', {'uploadType': 'multipart', 'fields': 'id,mimeType'});
      meta = {
        'name': _driveName(p.posix.basename(remotePath), ''),
        'parents': [parent.id],
      };
    }
    final boundary = 'nfile_${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(1 << 30)}';
    final head = utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${jsonEncode(meta)}'
        '\r\n--$boundary\r\nContent-Type: application/octet-stream\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--\r\n');
    HttpClientResponse res;
    try {
      res = await _send(existing != null ? 'PATCH' : 'POST', url,
          // (A new file isn't sent again blindly: see below)
          idempotent: existing != null,
          resendable: true,
          headers: {'Content-Type': 'multipart/related; boundary=$boundary'}, body: (req) async {
        req.contentLength = head.length + size + tail.length;
        req.add(head);
        var sent = 0;
        await req.addStream(file.openRead().map((chunk) {
          sent += chunk.length;
          if (size > 0) onProgress(sent / size);
          return chunk;
        }));
        req.add(tail);
      });
    } on GoogleDriveException catch (e) {
      if (!e.isServerError && !e.isRateLimit) rethrow;
      // Rate limited: nothing was made. A server error: maybe it was. The
      // retry lists the folder first, so it replaces the file if it's there
      // rather than making a second one
      _cache.listed.remove(p.posix.dirname(remotePath));
      throw _UploadAgain(e, e.retryAfter);
    }
    final created = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    _nodes[remotePath] = _DriveNode(created['id'] as String, '${created['mimeType']}');
    _cache.edits++;
  }

  /// The upload session's answer if it holds the whole file (the file exists),
  /// else null (308: incomplete; nothing was created).
  Future<HttpClientResponse?> _finishedUpload(String location, int size) async {
    try {
      final res = await _send('PUT', Uri.parse(location), headers: {'Content-Range': 'bytes */$size'});
      if (res.statusCode == 200 || res.statusCode == 201) return res;
      await res.drain<void>();
    } catch (_) {}
    return null;
  }
}
