import 'dart:async';

import '../../models/network_connection_model.dart';
import '../network_connections_service.dart';
import 'ftp_client.dart';
import 'google_byo_auth.dart';
import 'google_drive_client.dart';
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

  /// Completed by [cancelAll]: every running / waiting call stops at once.
  static Completer<void> _cancel = Completer<void>();

  static RemoteClient createClient(NetworkConnectionModel conn) {
    switch (conn.type) {
      case 'FTP':
        return FtpRemoteClient(
          host: conn.host,
          port: conn.port,
          username: conn.username,
          password: conn.password,
          security: FtpSecurity.fromProtocol(conn.protocol),
          // Self-signed certificate: trust on first use, then refuse a different one
          verifyCertificate: (cert) {
            final known = NetworkConnectionsService.hostKey(conn.id);
            if (known == null) {
              NetworkConnectionsService.setHostKey(conn.id, cert);
              return true;
            }
            return known == cert;
          },
        );
      case 'SFTP':
        return SftpRemoteClient(
          host: conn.host,
          port: conn.port,
          username: conn.username,
          password: conn.password,
          // Trust on first use, then refuse a different key
          verifyHostKey: (key) async {
            final known = NetworkConnectionsService.hostKey(conn.id);
            if (known == null) {
              await NetworkConnectionsService.setHostKey(conn.id, key);
              return true;
            }
            return known == key;
          },
        );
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
        return LanClient(
          host: conn.host,
          port: conn.port,
          username: conn.username,
          password: conn.password,
          encryption: LanClient.encryptionFromProtocol(conn.protocol),
        );
      case 'GDrive':
        if (conn.protocol == 'byo') {
          // The user's own OAuth client: id in username, secret + refresh token in
          // the (Keystore-encrypted) password
          final creds = ByoCredentials.decode(conn.password);
          // Unreadable (restored on another phone: the Keystore key is gone)
          if (creds.secret.isEmpty || creds.refreshToken.isEmpty) {
            throw Exception('Set up Google Drive again: Connect to Server > Google Drive');
          }
          String? token;
          var expires = DateTime(0);
          Future<String>? refreshing; // one token request for concurrent callers
          return GoogleDriveClient(
            email: conn.host,
            tokenSource: (fresh) {
              if (!fresh && token != null && expires.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
                return Future.value(token!);
              }
              return refreshing ??= GoogleByoAuth.refresh(conn.username, creds.secret, creds.refreshToken).then((r) {
                token = r.$1;
                expires = r.$2;
                return r.$1;
              }).whenComplete(() => refreshing = null);
            },
          );
        }
        // Added with the removed built-in (Play Services) sign-in
        throw Exception('Set up Google Drive again: Connect to Server > Google Drive');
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
    final cancel = _cancel.future;
    final prev = _locks[conn.id] ?? Future<void>.value();
    final done = Completer<void>();
    _locks[conn.id] = done.future;

    // Waits for [f] unless Cancel is pressed first (the abandoned call keeps
    // running natively and fails once its session is closed).
    Future<R> orCancel<R>(Future<R> f) {
      f.ignore();
      return Future.any([f, cancel.then<R>((_) => throw RemoteCancelledException())]);
    }

    try {
      try {
        await orCancel(prev);
      } on RemoteCancelledException {
        rethrow;
      } catch (_) {}
      try {
        return await orCancel(_clientFor(conn).then(op));
      } on RemoteCancelledException {
        rethrow;
      } catch (e) {
        await _drop(conn.id);
        if (!retry) rethrow;
        return await orCancel(_clientFor(conn).then(op));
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

  /// Cancel: stops every running / waiting call right away and closes all
  /// sessions (a transfer can be stuck reconnecting on a flaky network).
  static void cancelAll() {
    final c = _cancel;
    _cancel = Completer<void>();
    if (!c.isCompleted) c.complete();
    closeAll();
  }

  /// Closes every session. The next call reconnects.
  static Future<void> closeAll() async {
    for (final id in _clients.keys.toList()) {
      await _drop(id);
    }
  }
}

class RemoteCancelledException implements Exception {
  @override
  String toString() => 'Cancelled';
}
