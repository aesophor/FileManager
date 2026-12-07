import 'dart:convert';
import 'dart:io';
import 'package:xml/xml.dart' as xml;
import 'remote_client.dart';

class WebDavRemoteClient implements RemoteClient {
  @override
  Future<void> chmod(String path, int mode) async =>
      throw UnsupportedError("This protocol doesn't have Unix permissions");

  final String host;
  final int port;
  final String username;
  final String password;
  final String protocol;
  final String rootPath;
  
  late HttpClient _httpClient;

  /// Per folder: entries its last listing left out (unsafe names).
  final Map<String, int> _leftOut = {};

  String _key(String path) {
    var k = path.startsWith('/') ? path : '/$path';
    while (k.length > 1 && k.endsWith('/')) {
      k = k.substring(0, k.length - 1);
    }
    return k;
  }

  @override
  String? moveProblem(String path) {
    final n = _leftOut[_key(path)] ?? 0;
    return n == 0 ? null : '"${path.split('/').last}" holds $n item${n == 1 ? '' : 's'} this app can\'t list, so it can\'t be moved';
  }

  WebDavRemoteClient({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    this.protocol = 'http',
    this.rootPath = '/',
  }) {
    _httpClient = HttpClient();
    _httpClient.connectionTimeout = const Duration(seconds: 15);
  }

  String get _baseUrl {
    var sanitizedHost = host.trim();
    if (sanitizedHost.startsWith('http://')) {
      sanitizedHost = sanitizedHost.substring(7);
    } else if (sanitizedHost.startsWith('https://')) {
      sanitizedHost = sanitizedHost.substring(8);
    }
    if (sanitizedHost.contains('/')) {
      final parts = sanitizedHost.split('/');
      sanitizedHost = parts.first;
    }
    return '$protocol://$sanitizedHost:$port';
  }

  /// Full URL for a server path. Each segment is percent-encoded on its own, so
  /// '#', '?' and '%' in names can't turn into a fragment / query / escape.
  String _url(String path) =>
      _baseUrl + path.split('/').map(Uri.encodeComponent).join('/');

  String _authHeader() {
    if (username.isEmpty && password.isEmpty) return '';
    final bytes = utf8.encode('$username:$password');
    final base64Str = base64.encode(bytes);
    return 'Basic $base64Str';
  }

  @override
  Future<void> connect() async {
    var normalizedRoot = rootPath;
    if (!normalizedRoot.startsWith('/')) {
      normalizedRoot = '/$normalizedRoot';
    }
    if (!normalizedRoot.endsWith('/')) {
      normalizedRoot = '$normalizedRoot/';
    }
    final url = Uri.parse(_url(normalizedRoot));
    final request = await _httpClient.openUrl('PROPFIND', url);
    request.headers.set('Depth', '0');
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    final response = await request.close();
    if (response.statusCode >= 400) {
      await response.drain();
      throw Exception('Failed to connect to WebDAV: ${response.statusCode}');
    }
    await response.drain();
  }

  @override
  Future<void> disconnect() async {
    // force: a transfer still running on it stops (Cancel), instead of going
    // on to its end in the background
    _httpClient.close(force: true);
  }

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    var normalizedPath = path;
    if (!normalizedPath.startsWith('/')) {
      normalizedPath = '/$normalizedPath';
    }
    if (!normalizedPath.endsWith('/') && normalizedPath != '/') {
      normalizedPath = '$normalizedPath/';
    }

    final url = Uri.parse(_url(normalizedPath));
    final request = await _httpClient.openUrl('PROPFIND', url);
    request.headers.set('Depth', '1');
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    
    final response = await request.close();
    if (response.statusCode >= 400) {
      await response.drain();
      throw Exception('WebDAV list error: ${response.statusCode}');
    }

    final body = await response.transform(utf8.decoder).join();
    final document = xml.XmlDocument.parse(body);
    
    // Find response tags under any namespace prefix case-insensitively
    final responses = document.descendants
        .whereType<xml.XmlElement>()
        .where((element) => element.name.local.toLowerCase() == 'response');

    final list = <RemoteFileItem>[];
    var leftOut = 0;

    for (final element in responses) {
      final hrefElement = element.children
          .whereType<xml.XmlElement>()
          .where((el) => el.name.local.toLowerCase() == 'href')
          .firstOrNull;
      if (hrefElement == null) continue;
      
      // Take the path from absolute hrefs first, then decode each segment:
      // decoding first turns an encoded '#' / '?' / '%' into URL syntax.
      var raw = hrefElement.innerText.trim();
      if (raw.startsWith('http://') || raw.startsWith('https://')) {
        raw = Uri.parse(raw).path;
      }
      String href;
      try {
        href = raw.split('/').map(Uri.decodeComponent).join('/');
      } catch (_) {
        href = raw;
      }
      
      // The folder itself (with or without a trailing slash, any encoding)
      String bare(String x) => x.length > 1 && x.endsWith('/') ? x.substring(0, x.length - 1) : x;
      if (bare(href) == bare(normalizedPath)) continue;

      final propstats = element.children
          .whereType<xml.XmlElement>()
          .where((el) => el.name.local.toLowerCase() == 'propstat');
      
      var isCollection = false;
      var size = 0;
      var modified = DateTime.fromMillisecondsSinceEpoch(0); // unknown (not "now": that changes at every listing)

      for (final propstat in propstats) {
        final resourcetype = propstat.descendants
            .whereType<xml.XmlElement>()
            .where((el) => el.name.local.toLowerCase() == 'resourcetype')
            .firstOrNull;
        if (resourcetype != null) {
          isCollection = resourcetype.descendants
              .whereType<xml.XmlElement>()
              .where((el) => el.name.local.toLowerCase() == 'collection')
              .isNotEmpty;
        }

        final getcontentlength = propstat.descendants
            .whereType<xml.XmlElement>()
            .where((el) => el.name.local.toLowerCase() == 'getcontentlength')
            .firstOrNull;
        if (getcontentlength != null) {
          size = int.tryParse(getcontentlength.innerText) ?? 0;
        }

        final getlastmodified = propstat.descendants
            .whereType<xml.XmlElement>()
            .where((el) => el.name.local.toLowerCase() == 'getlastmodified')
            .firstOrNull;
        if (getlastmodified != null) {
          try {
            modified = HttpDate.parse(getlastmodified.innerText);
          } catch (_) {}
        }
      }

      final name = href.endsWith('/') 
          ? href.substring(0, href.length - 1).split('/').last 
          : href.split('/').last;

      if (!isSafeRemoteName(name)) {
        leftOut++;
        continue;
      }

      list.add(RemoteFileItem(
        name: name,
        path: href,
        isDirectory: isCollection,
        size: size,
        modified: modified,
      ));
    }
    _leftOut[_key(normalizedPath)] = leftOut;
    return list;
  }

  @override
  Future<void> createDirectory(String path) async {
    var normalizedPath = path;
    if (!normalizedPath.startsWith('/')) {
      normalizedPath = '/$normalizedPath';
    }
    final url = Uri.parse(_url(normalizedPath));
    final request = await _httpClient.openUrl('MKCOL', url);
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    final response = await request.close();
    if (response.statusCode >= 400) {
      throw Exception('WebDAV folder create error: ${response.statusCode}');
    }
    await response.drain();
  }

  @override
  Future<void> delete(String path, bool isDir) async {
    // Collections are addressed with a trailing slash; some servers redirect or
    // refuse DELETE on a folder without it
    final url = Uri.parse(_url(isDir && !path.endsWith('/') ? '$path/' : path));
    final request = await _httpClient.openUrl('DELETE', url);
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    final response = await request.close();
    // (207 Multi-Status: some members failed)
    if (response.statusCode >= 400 || response.statusCode == 207) {
      await response.drain();
      throw Exception('WebDAV delete error: ${response.statusCode}');
    }
    await response.drain();
  }

  /// RFC 4331 quota properties; null when the server doesn't report them.
  @override
  Future<RemoteSpace?> getSpace(String path) async {
    final url = Uri.parse(_url(path.isEmpty ? '/' : path));
    final request = await _httpClient.openUrl('PROPFIND', url);
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    request.headers.set('Depth', '0');
    request.headers.contentType = ContentType('application', 'xml', charset: 'utf-8');
    // Fixed length, not chunked: some servers mishandle a chunked PROPFIND body
    // and answer out of step ("unsolicited response")
    final body = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
        '<d:propfind xmlns:d="DAV:"><d:prop><d:quota-available-bytes/><d:quota-used-bytes/></d:prop></d:propfind>');
    request.headers.contentLength = body.length;
    request.add(body);
    final response = await request.close();
    if (response.statusCode >= 400) {
      await response.drain();
      return null;
    }
    final reply = await response.transform(utf8.decoder).join();
    int? value(String name) {
      final m = RegExp('<[^>]*$name[^>]*>\\s*(\\d+)\\s*<', caseSensitive: false).firstMatch(reply);
      return m == null ? null : int.tryParse(m.group(1)!);
    }
    final avail = value('quota-available-bytes');
    final used = value('quota-used-bytes');
    if (avail == null || used == null) return null;
    return RemoteSpace(total: avail + used, free: avail);
  }

  @override
  Future<void> rename(String from, String to) async {
    final url = Uri.parse(_url(from));
    final request = await _httpClient.openUrl('MOVE', url);
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    request.headers.set('Destination', _url(to));
    request.headers.set('Overwrite', 'F');
    final response = await request.close();
    // (207 Multi-Status: some members failed)
    if (response.statusCode >= 400 || response.statusCode == 207) {
      await response.drain();
      throw Exception('WebDAV rename error: ${response.statusCode}');
    }
    await response.drain();
  }

  @override
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress) async {
    final url = Uri.parse(_url(remotePath));
    final request = await _httpClient.openUrl('GET', url);
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    final response = await request.close();
    if (response.statusCode >= 400) {
      await response.drain();
      throw Exception('WebDAV download error: ${response.statusCode}');
    }

    final totalSize = response.contentLength;
    final file = File(localPath);
    if (file.existsSync()) {
      file.deleteSync();
    }
    final sink = file.openWrite();
    int downloaded = 0;
    var unflushed = 0;

    try {
      await for (final chunk in response) {
        sink.add(chunk);
        // Wait for the disk every 4 MB: a slow SD card / USB drive behind a fast
        // network would otherwise queue the whole file in memory
        if ((unflushed += chunk.length) >= 4 << 20) {
          await sink.flush();
          unflushed = 0;
        }
        downloaded += chunk.length;
        if (totalSize > 0) {
          onProgress(downloaded / totalSize);
        }
      }
    } finally {
      await sink.flush();
      await sink.close();
    }
  }

  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath,
    Function(double progress) onProgress,
  ) async {
    final localFile = File(localPath);
    if (!localFile.existsSync()) throw Exception('Local file not found: $localPath');

    final totalSize = await localFile.length();

    var normalizedPath = remotePath;
    if (!normalizedPath.startsWith('/')) normalizedPath = '/$normalizedPath';

    final url = Uri.parse(_url(normalizedPath));
    final request = await _httpClient.openUrl('PUT', url);
    final auth = _authHeader();
    if (auth.isNotEmpty) {
      request.headers.set('Authorization', auth);
    }
    request.headers.contentLength = totalSize;
    request.headers.contentType = ContentType.binary;

    int uploaded = 0;
    onProgress(0.0);

    // addStream waits for the socket to take each chunk; request.add in a loop
    // queued the whole file in memory (large uploads ran the app out of memory)
    await request.addStream(localFile.openRead().map((chunk) {
      uploaded += chunk.length;
      if (totalSize > 0) {
        onProgress((uploaded / totalSize).clamp(0.0, 1.0));
      }
      return chunk;
    }));

    final response = await request.close();
    await response.drain();

    if (response.statusCode >= 400) {
      throw Exception('WebDAV upload error: ${response.statusCode}');
    }
    onProgress(1.0);
  }
}
