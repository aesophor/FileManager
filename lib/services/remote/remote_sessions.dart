import 'dart:async';

import '../../models/network_connection_model.dart';
import 'ftp_client.dart';
import 'lan_client.dart';
import 'remote_client.dart';
import 'saf_client.dart';
import 'sftp_client.dart';
import 'webdav_client.dart';

/// Keeps one connected client per saved connection and runs operations on it one at
/// a time (the FTP client keeps a working directory, so calls must not overlap).
class RemoteSessions {
  static final Map<String, RemoteClient> _clients = {};
  static final Map<String, Future<void>> _locks = {};

  static RemoteClient createClient(NetworkConnectionModel conn) {
    switch (conn.type) {
      case 'FTP':
        return FtpRemoteClient(host: conn.host, port: conn.port, username: conn.username, password: conn.password);
      case 'SFTP':
        return SftpRemoteClient(host: conn.host, port: conn.port, username: conn.username, password: conn.password);
      case 'WebDav':
        return WebDavRemoteClient(
          host: conn.host,
          port: conn.port,
          username: conn.username,
          password: conn.password,
          protocol: conn.protocol,
          rootPath: conn.rootPath,
        );
      case 'LAN/SMB':
        return LanClient(host: conn.host, port: conn.port, username: conn.username, password: conn.password);
      case 'saf':
        return SafRemoteClient(rootUri: conn.rootPath);
      default:
        throw UnsupportedError('Unknown connection type: ${conn.type}');
    }
  }

  /// Runs [op] with a connected client for [conn]. Calls for the same connection are
  /// serialized. On failure the session is dropped so the next call reconnects;
  /// [retry] repeats an idempotent [op] once on a fresh connection.
  static Future<T> run<T>(
    NetworkConnectionModel conn,
    Future<T> Function(RemoteClient client) op, {
    bool retry = false,
  }) async {
    final prev = _locks[conn.id] ?? Future<void>.value();
    final done = Completer<void>();
    _locks[conn.id] = done.future;
    try {
      try {
        await prev;
      } catch (_) {}
      try {
        return await op(await _clientFor(conn));
      } catch (e) {
        await _drop(conn.id);
        if (!retry) rethrow;
        return await op(await _clientFor(conn));
      }
    } finally {
      done.complete();
      if (identical(_locks[conn.id], done.future)) _locks.remove(conn.id);
    }
  }

  static Future<RemoteClient> _clientFor(NetworkConnectionModel conn) async {
    final existing = _clients[conn.id];
    if (existing != null) return existing;
    final client = createClient(conn);
    await client.connect();
    _clients[conn.id] = client;
    return client;
  }

  static Future<void> _drop(String id) async {
    final client = _clients.remove(id);
    if (client == null) return;
    try {
      await client.disconnect();
    } catch (_) {}
  }

  /// Closes the session for a connection (e.g. when it is unmounted / deleted).
  static Future<void> close(String id) => _drop(id);

  /// Closes every session: aborts transfers that are stuck waiting on a server
  /// (Cancel in the progress dialog). The next call reconnects.
  static Future<void> closeAll() async {
    for (final id in _clients.keys.toList()) {
      await _drop(id);
    }
  }
}
