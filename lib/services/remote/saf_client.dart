import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'remote_client.dart';

/// A folder picked with Android's Storage Access Framework (SD card, USB,
/// another app's storage...), shown in the normal folder view like a network
/// share. The folder view uses POSIX paths ("/photos/2024"); SAF addresses
/// documents by URI, so paths are resolved name by name (cached).
class SafRemoteClient implements RemoteClient {
  final String rootUri;
  static const _channel = MethodChannel('dev.aesophor.filemanager/saf');

  SafRemoteClient({required this.rootUri});

  /// Path → (document URI, folder?). '' is the picked folder itself.
  final Map<String, (String, bool)> _nodes = {'/': ('', true)};

  /// Folder → lower-cased name → path in [_nodes]: case-insensitive lookups
  /// (SD cards and USB drives ignore case) without scanning every entry.
  final Map<String, Map<String, String>> _byLower = {};

  /// Folders whose listing is in [_nodes]: a name missing there doesn't exist
  /// (no need to list again for every new file copied in).
  final Set<String> _listed = {};

  /// Paths whose name the storage chose (it renamed what we asked for, e.g.
  /// "a.txt" next to "A.txt" became "a (1).txt"). A later item asking for that
  /// exact name is a different item: it must not overwrite this one.
  final Set<String> _storageNamed = {};

  void _put(String path, (String, bool) node) {
    _nodes[path] = node;
    if (path != '/') {
      _byLower.putIfAbsent(p.posix.dirname(path), () => {}).putIfAbsent(p.posix.basename(path).toLowerCase(), () => path);
    }
  }

  /// Removes [path] and everything below it from the caches ([keepSelf]: only
  /// what's below, for a fresh listing of [path]).
  void _drop(String path, {bool keepSelf = false}) {
    final below = path == '/' ? '/' : '$path/';
    bool hit(String k) => k != '/' && (k.startsWith(below) || (!keepSelf && k == path));
    // Index entries to re-point at another case variant: only in folders that
    // stay (the folder of a deleted / renamed item), not in ones being dropped
    // (a whole listing): that scan would be quadratic
    final repoint = <(String, String)>[];
    for (final k in _nodes.keys.where(hit).toList()) {
      _nodes.remove(k);
      _storageNamed.remove(k);
      final parent = p.posix.dirname(k);
      final names = _byLower[parent];
      final lower = p.posix.basename(k).toLowerCase();
      if (names?[lower] == k) {
        names!.remove(lower);
        if (parent != path && !parent.startsWith(below)) repoint.add((parent, lower));
      }
    }
    for (final (parent, lower) in repoint) {
      // Another case variant may still be there (case-sensitive storage)
      for (final other in _nodes.keys) {
        if (other != '/' && p.posix.dirname(other) == parent && p.posix.basename(other).toLowerCase() == lower) {
          _byLower[parent]?[lower] = other;
          break;
        }
      }
    }
    _byLower.removeWhere((k, _) => k.startsWith(below) || (!keepSelf && k == path));
    if (keepSelf) _byLower.remove(path);
    _listed.removeWhere((k) => k.startsWith(below) || (!keepSelf && k == path));
  }

  static String _norm(String path) {
    var s = p.posix.normalize(path.isEmpty ? '/' : path);
    if (!s.startsWith('/')) s = '/$s';
    return s;
  }

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<RemoteSpace?> getSpace(String path) async => null;

  /// Per folder: items its last listing left out (unsafe or repeated names).
  final Map<String, int> _leftOut = {};

  @override
  String? moveProblem(String path) {
    final n = _leftOut[_norm(path)] ?? 0;
    return n == 0
        ? null
        : '"${p.posix.basename(path)}" holds $n item${n == 1 ? '' : 's'} with a repeated or unusable name, so it can\'t be moved';
  }

  @override
  Future<void> chmod(String path, int mode) async =>
      throw UnsupportedError("This protocol doesn't have Unix permissions");

  Future<(String, bool)> _resolve(String path) async {
    path = _norm(path);
    final known = _nodes[path];
    if (known != null) return known;
    final parent = p.posix.dirname(path);
    final (_, parentIsDir) = await _resolve(parent);
    if (!parentIsDir) throw SafPathException('Not a folder', parent);
    if (_listed.contains(parent)) throw SafPathException('Not found', path);
    await listDirectory(parent);
    final node = _nodes[path];
    if (node == null) throw SafPathException('Not found', path);
    return node;
  }

  void _forget(String path) => _drop(_norm(path));

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    path = _norm(path);
    final (uri, isDir) = await _resolve(path);
    if (!isDir) throw SafPathException('Not a folder', path);
    final List<dynamic> result = await _channel.invokeMethod('listDirectory', {
      'rootUri': rootUri,
      'pathUri': uri,
    });
    // Fresh listing: drop what was known below this folder
    _drop(path, keepSelf: true);
    final items = <RemoteFileItem>[];
    var leftOut = 0;
    for (final e in result) {
      final map = Map<String, dynamic>.from(e as Map);
      final name = map['name'] as String;
      // Unsafe names, and a second item with the same name (can't be told
      // apart by path), are left out
      final childPath = p.posix.join(path, name);
      if (!isSafeRemoteName(name) || _nodes.containsKey(childPath)) {
        leftOut++;
        continue;
      }
      final childIsDir = map['isDirectory'] as bool;
      _put(childPath, (map['path'] as String, childIsDir));
      items.add(RemoteFileItem(
        name: name,
        path: childPath,
        isDirectory: childIsDir,
        size: (map['size'] as num).toInt(),
        modified: DateTime.fromMillisecondsSinceEpoch((map['modified'] as num).toInt()),
      ));
    }
    _listed.add(path);
    _leftOut[path] = leftOut;
    return items;
  }

  /// The item in [path]'s folder with the same name ignoring case, other than
  /// [except]. Lists the folder first if needed.
  Future<String?> _sameNameIgnoringCase(String path, {String? except}) async {
    final parent = p.posix.dirname(path);
    if (!_listed.contains(parent)) await listDirectory(parent);
    final lower = p.posix.basename(path).toLowerCase();
    final hit = _byLower[parent]?[lower];
    if (hit == null || hit != except) return hit;
    // The index holds one entry per name: look for another case variant
    for (final k in _nodes.keys) {
      if (k != except && k != '/' && p.posix.dirname(k) == parent && p.posix.basename(k).toLowerCase() == lower) return k;
    }
    return null;
  }

  /// Caches what the storage made for a request for [path]. It may have
  /// changed the name (":" to "_", a taken name to "name (1)"): the real path is
  /// cached and [path] points at the same document, so later operations on it
  /// (files copied into a new folder) land there. Returns the real path.
  String _cacheMade(String path, Object? made, bool isDir) {
    final map = Map<String, dynamic>.from(made as Map);
    final node = (map['uri'] as String, isDir);
    final real = p.posix.join(p.posix.dirname(path), map['name'] as String);
    _put(real, node);
    if (real != path) {
      _nodes[path] = node;
      _storageNamed.add(real);
    }
    return real;
  }

  @override
  Future<void> createDirectory(String path) async {
    path = _norm(path);
    final (parentUri, _) = await _resolve(p.posix.dirname(path));
    if (!_listed.contains(p.posix.dirname(path))) await listDirectory(p.posix.dirname(path));
    // Exact name taken: refuse. A case variant ("foo" next to "Foo") is created;
    // on an SD card the storage names it "foo (1)".
    if (_nodes.containsKey(path) && !_storageNamed.contains(path)) throw SafPathException('Already exists', path);
    final made = await _channel.invokeMethod('createDirectory', {
      'rootUri': rootUri,
      'parentUri': parentUri,
      'name': p.posix.basename(path),
    });
    final real = _cacheMade(path, made, true);
    _listed
      ..add(real) // new and empty: nothing to list
      ..add(path);
  }

  @override
  Future<void> delete(String path, bool isDir) async {
    path = _norm(path);
    if (path == '/') throw UnsupportedError("Can't delete the picked folder itself");
    final (uri, _) = await _resolve(path);
    await _channel.invokeMethod('delete', {'rootUri': rootUri, 'uri': uri});
    _forget(path);
  }

  @override
  Future<void> rename(String from, String to) async {
    from = _norm(from);
    to = _norm(to);
    if (from == '/') throw UnsupportedError("Can't rename the picked folder itself");
    final (uri, isDir) = await _resolve(from);
    // SAF renames onto a taken name as "name (1)" instead of failing, and SD
    // cards ignore case; a case-only change of the same item is fine
    if (await _sameNameIgnoringCase(to, except: from) != null) throw SafPathException('Already exists', to);
    final (oldParent, _) = await _resolve(p.posix.dirname(from));
    final (newParent, _) = await _resolve(p.posix.dirname(to));
    final made = await _channel.invokeMethod('rename', {
      'rootUri': rootUri,
      'uri': uri,
      'oldParentUri': oldParent,
      'newParentUri': newParent,
      'newName': p.posix.basename(to),
    });
    _forget(from);
    // The storage may have adjusted the name; the folder view shows the real one
    _cacheMade(to, made, isDir);
  }

  /// The document URI of file [path], for the calls below and for apps it's
  /// handed to (built on the picked folder's grant natively).
  Future<String> documentUri(String path) async {
    final (uri, isDir) = await _resolve(path);
    if (isDir) throw SafPathException('Is a folder', path);
    return uri;
  }

  /// Replace: writes file [from]'s contents over file [to] in place, then
  /// deletes [from] (see the native side: no delete + rename).
  Future<void> overwrite(String from, String to) async {
    final src = await documentUri(from);
    final dest = await documentUri(to);
    final removed = await _channel.invokeMethod<bool>('overwriteDocument', {'rootUri': rootUri, 'srcUri': src, 'destUri': dest});
    // (Not removed: it stays listed, a leftover copy beside the file)
    if (removed != false) _forget(from);
  }

  /// File [path]'s contents, read in place (no copy).
  /// [max]: only the first [max] bytes. A file over 64 MB is refused
  /// (held in memory whole); larger ones are copied with [downloadFile].
  Future<Uint8List> readBytes(String path, {int? max}) async {
    final uri = await documentUri(path);
    final bytes = await _channel.invokeMethod<Uint8List>('readBytes', {'rootUri': rootUri, 'uri': uri, 'max': ?max});
    return bytes ?? Uint8List(0);
  }

  /// Saves [bytes] over file [path] in place.
  Future<void> writeBytes(String path, Uint8List bytes) async {
    final uri = await documentUri(path);
    await _channel.invokeMethod('writeBytes', {'rootUri': rootUri, 'uri': uri, 'bytes': bytes});
  }

  @override
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress) async {
    final (uri, isDir) = await _resolve(remotePath);
    if (isDir) throw SafPathException('Is a folder', remotePath);
    onProgress(0.0);
    await _channel.invokeMethod('downloadFile', {
      'rootUri': rootUri,
      'uri': uri,
      'localPath': localPath,
    });
    onProgress(1.0);
  }

  /// Replaces an existing file of that name, like the other protocols.
  @override
  Future<void> uploadFile(String localPath, String remotePath, Function(double progress) onProgress) async {
    remotePath = _norm(remotePath);
    final (parentUri, _) = await _resolve(p.posix.dirname(remotePath));
    if (!_listed.contains(p.posix.dirname(remotePath))) await listDirectory(p.posix.dirname(remotePath));
    // Only the exact name is overwritten: "a.txt" next to "A.txt" (copied from
    // a case-sensitive place) is a separate file, which the storage keeps
    // (as "a (1).txt" on an SD card)
    // (Not a file the storage named itself earlier: that's another item's)
    final existing = _storageNamed.contains(remotePath) ? null : _nodes[remotePath];
    if (existing != null && existing.$2) throw SafPathException('A folder has that name', remotePath);
    onProgress(0.0);
    // An existing file is overwritten in place (same document; truncated
    // first, like an overwrite on the other protocols)
    final made = await _channel.invokeMethod('uploadFile', {
      'rootUri': rootUri,
      'parentUri': parentUri,
      'localPath': localPath,
      'fileName': p.posix.basename(remotePath),
      if (existing != null) 'existingUri': existing.$1,
    });
    _cacheMade(remotePath, made, false);
    onProgress(1.0);
  }
}

class SafPathException implements Exception {
  final String message;
  final String path;
  const SafPathException(this.message, this.path);
  @override
  String toString() => '$message: $path';
}
