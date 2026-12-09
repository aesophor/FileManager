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
/// Uploads and downloads run on their own clients ([RemoteLane]), so a long
/// transfer doesn't hold up browsing the same server.
enum RemoteLane { main, upload, download }

class RemoteSessions {
  static final Map<String, RemoteClient> _clients = {};
  static final Map<String, Future<void>> _locks = {};

  /// Times each client key was dropped: a client that was still connecting
  /// then is closed rather than kept (see [_clientFor]).
  static final Map<String, int> _drops = {};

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
            cacheKey: conn.id,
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
  /// [abort]: when it completes (Cancel of the one transfer this call belongs
  /// to), the call stops at once and only its own session is closed; other
  /// transfers keep going.
  static Future<T> run<T>(
    NetworkConnectionModel conn,
    Future<T> Function(RemoteClient client) op, {
    bool retry = false,
    RemoteLane lane = RemoteLane.main,
    Future<void>? abort,
  }) async {
    // One client (and lock) per connection and lane
    final key = lane == RemoteLane.main ? conn.id : '${conn.id}#${lane.name}';
    // A picked folder (SAF): one client for every lane, only the lock is per
    // lane. Its path → document cache also remembers what doesn't exist; a
    // lane with its own would miss what another one just made ("Not found"
    // for a file uploaded into a folder created on the main lane).
    final clientKey = conn.type == 'saf' ? conn.id : key;
    // (Registered before anything else: an [abort] completed before this call
    // is seen by the time the wait for [prev] is over)
    var aborted = false;
    abort?.then((_) => aborted = true);
    final prev = _locks[key] ?? Future<void>.value();
    final done = Completer<void>();
    _locks[key] = done.future;

    // Waits for [f] unless Cancel is pressed first (the abandoned call keeps
    // running natively and fails once its session is closed).
    Future<R> orCancel<R>(Future<R> f) {
      if (abort == null) return f;
      f.ignore();
      return Future.any([f, abort.then<R>((_) => throw RemoteCancelledException())]);
    }

    // (Aborted while connecting: [op] doesn't start on the new session)
    Future<T> start() => _clientFor(conn, clientKey).then((c) {
          if (aborted) throw RemoteCancelledException();
          return op(c);
        });

    var waiting = true; // for the call before this one
    try {
      await orCancel(prev);
      waiting = false;
      // Cancelled already: nothing to connect or close for it
      if (aborted) throw RemoteCancelledException();
      try {
        return await orCancel(start());
      } on RemoteCancelledException {
        // The abandoned call still runs on this lane's session: close it, so it
        // fails and the lane's next call gets a fresh one. Not awaited: a dead
        // server would hold Cancel up
        if (aborted) unawaited(_drop(clientKey));
        rethrow;
      } on _ConnectionChanged {
        rethrow; // (the session is the new connection's, still fine)
      } catch (e) {
        await orCancel(_drop(clientKey));
        if (!retry) rethrow;
        try {
          return await orCancel(start());
        } on RemoteCancelledException {
          if (aborted) unawaited(_drop(clientKey));
          rethrow;
        }
      }
    } finally {
      void release() {
        done.complete();
        if (identical(_locks[key], done.future)) _locks.remove(key);
      }

      // Cancelled while the call before it still runs on the lane's client: the
      // next one waits for that call, not just for this one
      if (waiting) {
        prev.whenComplete(release);
      } else {
        release();
      }
    }
  }

  // Where each client connects (server, account, folder, type)
  static final Map<String, String> _targets = {};
  static String _targetOf(NetworkConnectionModel c) =>
      [c.type, c.host, c.port, c.username, c.rootPath, c.protocol].join('\u0000');

  static Future<RemoteClient> _clientFor(NetworkConnectionModel conn, String key) async {
    // A call that started before its connection was changed (edited, or a
    // settings restore) must not reach the old server again under its id
    final now = NetworkConnectionsService.getConnections().where((c) => c.id == conn.id).firstOrNull;
    if (now != null && _targetOf(now) != _targetOf(conn)) {
      throw _ConnectionChanged();
    }
    final existing = _clients[key];
    if (existing != null) {
      if (_targets[key] == _targetOf(conn)) return existing;
      unawaited(_drop(key)); // (of the connection as it was; a dead server mustn't hold this up)
    }
    final client = createClient(conn);
    final drops = _drops[key];
    await client.connect();
    // Dropped while it connected (Cancel, unmount): kept, it would replace the
    // client of a call started since, which nobody would ever close
    if (_drops[key] != drops) {
      unawaited(client.disconnect().catchError((_) {}));
      throw Exception('Connection closed');
    }
    _clients[key] = client;
    _targets[key] = _targetOf(conn);
    return client;
  }

  static Future<void> _drop(String key) async {
    _drops[key] = (_drops[key] ?? 0) + 1;
    final client = _clients.remove(key);
    if (client == null) return;
    try {
      await client.disconnect();
    } catch (_) {}
  }

  /// Every lane's client of connection [id].
  static Future<void> _dropAll(String id) async {
    // (Also a lane that is still connecting: see [_drops])
    // (All at once: one lane's disconnect hanging doesn't keep the others)
    await Future.wait([for (final lane in RemoteLane.values) _drop(lane == RemoteLane.main ? id : '$id#${lane.name}')]);
  }

  /// Closes the session for a connection (e.g. when it is unmounted / deleted).
  static Future<void> close(String id) {
    GoogleDriveClient.forgetNodes(id); // (even with no client open: the account may change)
    return _dropAll(id);
  }
}

/// A call for a connection that has been changed since it started (edited, or
/// a settings restore): it must not reach the old server.
class _ConnectionChanged implements Exception {
  @override
  String toString() => 'This network connection was changed meanwhile; try again';
}

class RemoteCancelledException implements Exception {
  @override
  String toString() => 'Cancelled';
}
