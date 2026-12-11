import '../../models/network_connection_model.dart';
import '../network_connections_service.dart';

/// Network folders are shown in the normal folder view under virtual paths:
///
///   /@remote/<connectionId><remote path>   e.g. /@remote/1733000000000/photos/2024
///
/// They are plain POSIX paths, so path.join / dirname / basename, breadcrumbs,
/// selection, pins and scroll memory work unchanged.
class RemotePaths {
  static const prefix = '/@remote';

  static bool isRemote(String path) => path == prefix || path.startsWith('$prefix/');

  static String? connId(String path) {
    if (!isRemote(path)) return null;
    final rest = path.substring(prefix.length);
    final parts = rest.split('/').where((e) => e.isNotEmpty);
    return parts.isEmpty ? null : parts.first;
  }

  /// Path on the server, always starting with '/'.
  static String remotePath(String path) {
    final id = connId(path);
    if (id == null) return '/';
    final rest = path.substring('$prefix/$id'.length);
    return rest.isEmpty ? '/' : rest;
  }

  static String make(String connId, String remotePath) {
    var rp = remotePath.trim();
    while (rp.length > 1 && rp.endsWith('/')) {
      rp = rp.substring(0, rp.length - 1);
    }
    if (rp.isEmpty || rp == '/') return '$prefix/$connId';
    return '$prefix/$connId${rp.startsWith('/') ? rp : '/$rp'}';
  }

  /// Top of a connection in the folder view (Back stops here).
  /// (A SAF folder's rootPath is its tree URI; its paths start at the picked folder.)
  static String rootFor(NetworkConnectionModel conn) => make(conn.id, conn.type == 'saf' ? '/' : conn.rootPath);

  /// Host part of the shown address: the folder's name for a SAF folder, plus
  /// "~<id>" when another SAF folder has the same name (else typed addresses
  /// and the extract dialog could pick the wrong one).
  static String _host(NetworkConnectionModel conn) {
    if (conn.type != 'saf') return conn.host;
    // (The folder's own name, not its title: two folders of one app, e.g.
    // Termux's home and usr, keep distinct addresses)
    String folderOf(NetworkConnectionModel c) => c.name.trim().isNotEmpty ? c.name : 'folder';
    final name = folderOf(conn);
    final clash = NetworkConnectionsService.getConnections()
        .any((c) => c.id != conn.id && c.type == 'saf' && folderOf(c).toLowerCase() == name.toLowerCase());
    return clash ? '$name~${conn.id}' : name;
  }

  static NetworkConnectionModel? connectionFor(String path) {
    final id = connId(path);
    if (id == null) return null;
    for (final c in NetworkConnectionsService.getConnections()) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// [path] is in a SAF folder whose files are on this phone (Termux, phone
  /// storage without all-files access): local storage to the user, reached
  /// through Android.
  static bool isOnPhone(String path) => connectionFor(path)?.onPhone ?? false;

  static String scheme(NetworkConnectionModel conn) => switch (conn.type) {
        'LAN/SMB' => 'smb',
        'FTP' => conn.protocol == 'ftpes' || conn.protocol == 'ftps' ? 'ftps' : 'ftp',
        'SFTP' => 'sftp',
        'WebDav' => conn.protocol == 'https' ? 'davs' : 'dav',
        'GDrive' => 'gdrive',
        _ => conn.type.toLowerCase(),
      };

  /// Human-readable address, e.g. smb://192.168.1.10/photos/2024.
  static String display(String path) {
    final conn = connectionFor(path);
    if (conn == null) return path;
    final rp = remotePath(path);
    return '${scheme(conn)}://${_host(conn)}${rp == '/' ? '' : rp}';
  }

  /// Parses an address typed into the address bar (smb://host/share/dir) back to a
  /// virtual path, using the saved connection with that scheme and host.
  static String? parseDisplay(String input) {
    final m = RegExp(r'^([a-zA-Z]+)://([^/]+)(/.*)?$').firstMatch(input.trim());
    if (m == null) return null;
    final sch = m.group(1)!.toLowerCase();
    final host = m.group(2)!.toLowerCase();
    final rest = m.group(3) ?? '/';
    for (final c in NetworkConnectionsService.getConnections()) {
      if (scheme(c) == sch && _host(c).toLowerCase() == host) {
        return make(c.id, Uri.decodeFull(rest));
      }
    }
    return null;
  }
}
