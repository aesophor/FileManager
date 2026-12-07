import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'remote_client.dart';

/// How an FTP connection is protected.
enum FtpSecurity {
  /// Plain FTP: password and files in clear text.
  none,

  /// FTPES: connects in plain text on port 21, then upgrades with AUTH TLS.
  explicit,

  /// FTPS: TLS from the first byte, usually port 990.
  implicit;

  /// Stored in NetworkConnectionModel.protocol ('ftp' / 'ftpes' / 'ftps').
  static FtpSecurity fromProtocol(String protocol) => switch (protocol) {
        'ftpes' => FtpSecurity.explicit,
        'ftps' => FtpSecurity.implicit,
        _ => FtpSecurity.none,
      };
}

class FtpException implements Exception {
  final String message;
  FtpException(this.message);
  @override
  String toString() => message;
}

class _Reply {
  final int code;
  final String text;
  _Reply(this.code, this.text);
  bool get ok => code >= 200 && code < 400;
  @override
  String toString() => '$code $text';
}

/// FTP / FTPES / FTPS client.
///
/// Written from scratch instead of using ftpconnect, which sent PROT P (encrypted
/// data) but then opened listings and transfers as plain sockets, so FTPS
/// listings and downloads hung; it also polled for replies every 300 ms, making
/// each command take 0.6-1.8 s, and started in ASCII mode.
///
/// All commands take absolute paths, so the server's working directory doesn't
/// matter (except LIST, which CWDs first).
class FtpRemoteClient implements RemoteClient {
  final String host;
  final int port;
  final String username;
  final String password;
  final FtpSecurity security;

  /// Called for a TLS certificate that isn't signed by a trusted authority (a
  /// NAS's self-signed one) with "x509-sha256 aa:bb:.."; true accepts it. Must
  /// answer synchronously (dart:io's onBadCertificate). Null accepts any.
  final bool Function(String certificate)? verifyCertificate;

  static const _replyTimeout = Duration(seconds: 20);
  static const _connectTimeout = Duration(seconds: 15);

  RawSocket? _sock;
  Socket? _data; // the latest data connection (a transfer may still run on it)
  StreamSubscription<RawSocketEvent>? _sub;
  final _buf = BytesBuilder(copy: false);
  Completer<void>? _wake;
  bool _closed = false;
  bool _tls = false;
  bool _mlsd = false;
  bool _rejectedCert = false;

  /// Tests: list with LIST even when the server supports MLSD.
  final bool forceList;

  FtpRemoteClient({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    this.security = FtpSecurity.none,
    this.verifyCertificate,
    this.forceList = false,
  });

  /// "x509-sha256 4f:2a:..": the form certificates are pinned in.
  static String certificateString(X509Certificate cert) =>
      'x509-sha256 ${sha256.convert(cert.der).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':')}';

  Completer<void> _certRejection = Completer<void>();

  bool _onBadCertificate(X509Certificate cert) {
    final verify = verifyCertificate;
    if (verify == null) return true;
    final ok = verify(certificateString(cert));
    if (!ok) {
      _rejectedCert = true;
      if (!_certRejection.isCompleted) _certRejection.complete();
    }
    return ok;
  }

  /// A TLS handshake whose certificate was refused doesn't always fail on its
  /// own (the upgrade of an existing socket just never completes): stop waiting
  /// as soon as the certificate is rejected.
  Future<T> _tlsGuard<T>(Future<T> handshake) {
    handshake.ignore();
    return Future.any([
      handshake,
      _certRejection.future.then<T>((_) => throw const HandshakeException('certificate rejected')),
    ]);
  }

  // ---------------------------------------------------------------- control

  void _attach(RawSocket s) {
    _sock = s;
    _sub = s.listen(
      (e) {
        if (e == RawSocketEvent.read) {
          final d = s.read();
          if (d != null) _buf.add(d);
        } else if (e == RawSocketEvent.readClosed || e == RawSocketEvent.closed) {
          _closed = true;
        }
        _wake?.complete();
        _wake = null;
      },
      onError: (_) {
        _closed = true;
        _wake?.complete();
        _wake = null;
      },
      onDone: () {
        _closed = true;
        _wake?.complete();
        _wake = null;
      },
    );
  }

  Future<String> _readLine(DateTime deadline) async {
    while (true) {
      final bytes = _buf.toBytes();
      final nl = bytes.indexOf(10);
      if (nl >= 0) {
        _buf.clear();
        if (nl + 1 < bytes.length) _buf.add(bytes.sublist(nl + 1));
        var line = utf8.decode(bytes.sublist(0, nl), allowMalformed: true);
        if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
        return line;
      }
      if (_closed) throw FtpException('The FTP server closed the connection');
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw FtpException('The FTP server stopped responding');
      final w = _wake = Completer<void>();
      await w.future.timeout(left, onTimeout: () {});
    }
  }

  /// Reads one reply, including multi-line ones ("211-..." up to "211 ...").
  Future<_Reply> _reply() async {
    final deadline = DateTime.now().add(_replyTimeout);
    final first = await _readLine(deadline);
    final code = first.length >= 3 ? int.tryParse(first.substring(0, 3)) : null;
    if (code == null) throw FtpException('Unexpected FTP reply: $first');
    final lines = [first.length > 4 ? first.substring(4) : ''];
    if (first.length > 3 && first[3] == '-') {
      while (true) {
        final l = await _readLine(deadline);
        if (l.startsWith('$code ')) {
          lines.add(l.substring(4));
          break;
        }
        lines.add(l);
      }
    }
    return _Reply(code, lines.join('\n'));
  }

  Future<void> _write(String line) async {
    final s = _sock;
    if (s == null || _closed) throw FtpException('FTP not connected');
    final data = utf8.encode('$line\r\n');
    var off = 0;
    while (off < data.length) {
      final n = s.write(data, off);
      off += n;
      if (n == 0) await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<_Reply> _cmd(String line) async {
    await _write(line);
    return _reply();
  }

  /// Sends [line] and fails unless the reply code is in [okCodes] (default 2xx).
  Future<_Reply> _expect(String line, [bool Function(int code)? okCodes]) async {
    final r = await _cmd(line);
    final good = okCodes?.call(r.code) ?? (r.code >= 200 && r.code < 300);
    if (!good) {
      final shown = line.startsWith('PASS ') ? 'PASS ***' : line;
      throw FtpException('$shown: ${r.text} (${r.code})');
    }
    return r;
  }

  // ---------------------------------------------------------------- session

  @override
  Future<void> connect() async {
    _closed = false;
    _rejectedCert = false;
    _certRejection = Completer<void>();
    _buf.clear();
    try {
      if (security == FtpSecurity.implicit) {
        _attach(await _tlsGuard(RawSecureSocket.connect(host, port,
            timeout: _connectTimeout, onBadCertificate: _onBadCertificate)));
        _tls = true;
      } else {
        _attach(await RawSocket.connect(host, port, timeout: _connectTimeout));
      }
      final hello = await _reply();
      if (hello.code != 220) throw FtpException('FTP server refused the connection: $hello');

      if (security == FtpSecurity.explicit) {
        var r = await _cmd('AUTH TLS');
        if (r.code != 234) r = await _cmd('AUTH SSL');
        if (r.code != 234 && r.code != 334) {
          throw FtpException('This server doesn\'t support FTPS (explicit TLS): $r');
        }
        // Hand the subscription over to the TLS socket
        final raw = _sock!;
        final secure = await _tlsGuard(RawSecureSocket.secure(raw,
            subscription: _sub, host: host, onBadCertificate: _onBadCertificate));
        _buf.clear();
        _attach(secure);
        _tls = true;
      }
      if (_tls) {
        await _cmd('PBSZ 0');
        await _expect('PROT P');
      }

      var r = await _cmd('USER ${username.isEmpty ? 'anonymous' : username}');
      if (r.code == 331 || r.code == 332) {
        r = await _cmd('PASS ${username.isEmpty && password.isEmpty ? 'anonymous@' : password}');
      }
      if (r.code != 230 && r.code != 202) throw FtpException('FTP login failed: ${r.text}');

      final feat = await _cmd('FEAT');
      final feats = feat.ok ? feat.text.toUpperCase() : '';
      _mlsd = !forceList && (feats.contains('MLSD') || feats.contains('MLST'));
      // Ask MLSD for permissions too (most servers leave unix.mode out by default)
      if (_mlsd && feats.contains('UNIX.MODE')) await _cmd('OPTS MLST type;size;modify;unix.mode;');
      if (feats.contains('UTF8')) await _cmd('OPTS UTF8 ON');
      // Binary: ASCII mode (TYPE A) rewrites line endings and corrupts files
      await _expect('TYPE I');
    } on HandshakeException catch (e) {
      await disconnect();
      if (_rejectedCert) {
        throw FtpException(
          "The server's TLS certificate changed since this connection was added. "
          'If the server got a new certificate, unmount the connection and add it again; '
          'otherwise someone may be intercepting the connection.',
        );
      }
      // e.message is just "Handshake error in client"; the cause is in osError
      // (e.g. WRONG_VERSION_NUMBER = the port doesn't speak this TLS mode)
      final cause = e.osError?.message ?? e.message;
      if (security == FtpSecurity.implicit) {
        throw FtpException(
          'FTPS (implicit TLS) handshake failed on port $port ($cause). '
          'Most servers, Synology included, use FTPES on port 21: choose FTPES instead.',
        );
      }
      throw FtpException('FTPES handshake failed ($cause)');
    } on SocketException catch (e) {
      await disconnect();
      if (security == FtpSecurity.implicit) {
        throw FtpException(
          'Nothing accepts implicit FTPS on $host:$port (${e.osError?.message ?? e.message}). '
          'Most servers, Synology included, use FTPES on port 21: choose FTPES instead.',
        );
      }
      throw FtpException('Could not connect to $host:$port (${e.osError?.message ?? e.message})');
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }

  @override
  Future<void> disconnect() async {
    // A transfer still running (Cancel): it stops now. After QUIT alone the
    // server carries it on to its end
    _data?.destroy();
    _data = null;
    final s = _sock;
    if (s == null) return;
    if (!_closed) {
      try {
        await _write('QUIT');
        await _reply().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    await _sub?.cancel();
    try {
      await s.close();
    } catch (_) {}
    _sock = null;
    _sub = null;
    _closed = true;
  }

  // ---------------------------------------------------------------- data

  /// Opens a passive data connection, sends [command] and returns the data
  /// socket once the server accepted it (TLS-wrapped when the session is).
  Future<Socket> _openData(String command) async {
    int? dataPort;
    final epsv = await _cmd('EPSV');
    if (epsv.code == 229) {
      final m = RegExp(r'\(([^\d])\1\1(\d+)\1\)').firstMatch(epsv.text);
      if (m != null) dataPort = int.parse(m.group(2)!);
    }
    if (dataPort == null) {
      final pasv = await _expect('PASV');
      final m = RegExp(r'(\d+),(\d+),(\d+),(\d+),(\d+),(\d+)').firstMatch(pasv.text);
      if (m == null) throw FtpException('Unexpected PASV reply: $pasv');
      // The address in the reply is often a private one behind NAT: use the
      // control connection's host
      dataPort = int.parse(m.group(5)!) * 256 + int.parse(m.group(6)!);
    }
    final plain = await Socket.connect(host, dataPort, timeout: _connectTimeout);
    try {
      final r = await _cmd(command);
      if (r.code != 125 && r.code != 150) {
        plain.destroy();
        throw FtpException('$command: ${r.text} (${r.code})');
      }
      _data = plain;
      if (!_tls) return plain;
      // The server starts TLS on the data connection after accepting the command
      final Socket secure = await _tlsGuard(SecureSocket.secure(plain, host: host, onBadCertificate: _onBadCertificate));
      return _data = secure;
    } catch (_) {
      plain.destroy();
      rethrow;
    }
  }

  /// Final reply after a transfer (226 / 250).
  Future<void> _finish(String what) async {
    final r = await _reply();
    if (r.code != 226 && r.code != 250) throw FtpException('$what: ${r.text} (${r.code})');
  }

  Future<String> _readAllText(String command) async {
    final data = await _openData(command);
    final bytes = BytesBuilder(copy: false);
    await data.forEach(bytes.add).timeout(const Duration(minutes: 2));
    data.destroy();
    await _finish(command);
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  // ---------------------------------------------------------------- listing

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    final dir = path.isEmpty ? '/' : path;
    final List<_Entry> entries;
    if (_mlsd) {
      entries = _parseMlsd(await _readAllText('MLSD $dir'));
    } else {
      await _expect('CWD $dir');
      entries = _parseList(await _readAllText('LIST -a'));
    }
    final out = <RemoteFileItem>[];
    for (final e in entries) {
      if (!isSafeRemoteName(e.name)) continue;
      final full = dir == '/' ? '/${e.name}' : '$dir/${e.name}';
      var isDir = e.isDir;
      if (e.isLink) {
        // A link opens as a folder when it points to one
        isDir = (await _cmd('CWD $full')).ok;
      }
      out.add(RemoteFileItem(
        name: e.name,
        path: full,
        isDirectory: isDir,
        size: isDir ? 0 : e.size,
        modified: e.modified ?? DateTime.fromMillisecondsSinceEpoch(0),
        mode: e.mode,
      ));
    }
    return out;
  }

  static List<_Entry> _parseMlsd(String text) {
    final out = <_Entry>[];
    for (final line in const LineSplitter().convert(text)) {
      final sp = line.indexOf(' ');
      if (sp < 0) continue;
      final name = line.substring(sp + 1);
      final facts = <String, String>{};
      for (final f in line.substring(0, sp).split(';')) {
        final eq = f.indexOf('=');
        if (eq > 0) facts[f.substring(0, eq).toLowerCase()] = f.substring(eq + 1);
      }
      final type = (facts['type'] ?? '').toLowerCase();
      if (type == 'cdir' || type == 'pdir') continue;
      final isDir = type == 'dir';
      final isLink = type.contains('slink') || type.contains('symlink');
      DateTime? modified;
      final m = facts['modify'];
      if (m != null && m.length >= 14) {
        modified = DateTime.tryParse('${m.substring(0, 8)}T${m.substring(8, 14)}Z')?.toLocal();
      }
      // "0644" / "644"; pyftpdlib writes Python's "0o644"
      final rawMode = (facts['unix.mode'] ?? '').toLowerCase().replaceFirst('0o', '');
      final mode = int.tryParse(rawMode, radix: 8) ?? 0;
      out.add(_Entry(name, isDir, isLink, int.tryParse(facts['size'] ?? '') ?? 0, modified, mode));
    }
    return out;
  }

  /// "rwxr-sr-t" (9 chars after the type) to permission bits, special bits included.
  static int _modeFromLs(String perms) {
    if (perms.length < 9) return 0;
    var m = 0;
    for (var i = 0; i < 9; i++) {
      final c = perms[i];
      if (c != '-' && c != 'S' && c != 'T') m |= 1 << (8 - i);
    }
    if ('sS'.contains(perms[2])) m |= 0x800;
    if ('sS'.contains(perms[5])) m |= 0x400;
    if ('tT'.contains(perms[8])) m |= 0x200;
    return m;
  }

  static const _months = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  /// Tests: (name, isDir, isLink, size) for LIST output.
  static List<(String, bool, bool, int)> parseListForTest(String text) =>
      [for (final e in _parseList(text)) (e.name, e.isDir, e.isLink, e.size)];

  /// Tests: permission bits parsed from LIST output.
  static List<int> parseListModesForTest(String text) => [for (final e in _parseList(text)) e.mode];

  /// Unix "ls -l" lines and Windows / IIS "MM-DD-YY  HH:MMAM  <DIR>  name" lines.
  static List<_Entry> _parseList(String text) {
    final unix = RegExp(
        r'^([\-dlbcps])([rwxsStT\-]{9})\S*\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\w{3})\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4})\s(.+)$');
    final dos = RegExp(r'^(\d{2})-(\d{2})-(\d{2,4})\s+(\d{1,2}):(\d{2})(AM|PM)?\s+(<DIR>|\d+)\s+(.+)$',
        caseSensitive: false);
    final now = DateTime.now();
    final out = <_Entry>[];
    for (final line in const LineSplitter().convert(text)) {
      final u = unix.firstMatch(line);
      if (u != null) {
        var name = u.group(7)!;
        final kind = u.group(1)!;
        if (kind == 'l') {
          final arrow = name.indexOf(' -> ');
          if (arrow > 0) name = name.substring(0, arrow);
        }
        if (name == '.' || name == '..') continue;
        final month = _months[u.group(4)!.toLowerCase()] ?? 1;
        final day = int.parse(u.group(5)!);
        final t = u.group(6)!;
        DateTime modified;
        if (t.contains(':')) {
          final hm = t.split(':');
          modified = DateTime(now.year, month, day, int.parse(hm[0]), int.parse(hm[1]));
          // No year: within the last 6 months, so a future date means last year
          if (modified.isAfter(now.add(const Duration(days: 1)))) {
            modified = DateTime(now.year - 1, month, day, int.parse(hm[0]), int.parse(hm[1]));
          }
        } else {
          modified = DateTime(int.parse(t), month, day);
        }
        out.add(_Entry(name, kind == 'd', kind == 'l', int.tryParse(u.group(3)!) ?? 0, modified,
            _modeFromLs(u.group(2)!)));
        continue;
      }
      final d = dos.firstMatch(line);
      if (d != null) {
        var year = int.parse(d.group(3)!);
        if (year < 100) year += year < 70 ? 2000 : 1900;
        var hour = int.parse(d.group(4)!) % 12;
        if ((d.group(6) ?? '').toUpperCase() == 'PM') hour += 12;
        if (d.group(6) == null) hour = int.parse(d.group(4)!);
        final isDir = d.group(7)!.toUpperCase() == '<DIR>';
        out.add(_Entry(
          d.group(8)!,
          isDir,
          false,
          isDir ? 0 : int.parse(d.group(7)!),
          DateTime(year, int.parse(d.group(1)!), int.parse(d.group(2)!), hour, int.parse(d.group(5)!)),
        ));
      }
    }
    return out;
  }

  // ---------------------------------------------------------------- changes

  @override
  Future<void> createDirectory(String path) async {
    await _expect('MKD $path');
  }

  @override
  Future<void> delete(String path, bool isDir) async {
    if (!isDir) {
      await _expect('DELE $path');
      return;
    }
    // A symlink to a folder can be listed as a plain folder (MLSD type=dir), and
    // descending into it would delete the link target's files. DELE removes a
    // link but always fails on a real folder, so try it first.
    if ((await _cmd('DELE $path')).ok) return;
    for (final e in await listDirectory(path)) {
      await delete(e.path, e.isDirectory);
    }
    await _expect('RMD $path');
  }

  /// FTP has no standard way to ask for free space.
  @override
  Future<RemoteSpace?> getSpace(String path) async => null;

  /// SITE CHMOD: not in the FTP standard, but supported by most Unix servers
  /// (vsftpd, ProFTPD, Pure-FTPd, Synology).
  @override
  String? moveProblem(String path) => null; // (deletes child by child: what it didn't list stays)

  @override
  Future<void> chmod(String path, int mode) async {
    final r = await _cmd('SITE CHMOD ${(mode & 0xfff).toRadixString(8)} $path');
    if (!r.ok) throw FtpException("The server didn't change the permissions: ${r.text} (${r.code})");
  }

  @override
  Future<void> rename(String from, String to) async {
    await _expect('RNFR $from', (c) => c == 350);
    await _expect('RNTO $to');
  }

  // ---------------------------------------------------------------- transfers

  @override
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress) async {
    final sizeReply = await _cmd('SIZE $remotePath');
    final total = sizeReply.code == 213 ? int.tryParse(sizeReply.text.trim()) ?? 0 : 0;
    final file = File(localPath);
    if (file.existsSync()) file.deleteSync();
    onProgress(0.0);
    final data = await _openData('RETR $remotePath');
    final sink = file.openWrite();
    var got = 0;
    var unflushed = 0;
    try {
      await for (final chunk in data) {
        sink.add(chunk);
        // Wait for the disk every 4 MB: a slow SD card / USB drive behind a fast
        // network would otherwise queue the whole file in memory
        if ((unflushed += chunk.length) >= 4 << 20) {
          await sink.flush();
          unflushed = 0;
        }
        got += chunk.length;
        if (total > 0) onProgress((got / total).clamp(0.0, 1.0));
      }
    } finally {
      data.destroy();
      await sink.close();
    }
    await _finish('RETR $remotePath');
    onProgress(1.0);
  }

  @override
  Future<void> uploadFile(String localPath, String remotePath, Function(double progress) onProgress) async {
    final file = File(localPath);
    if (!file.existsSync()) throw FtpException('Local file not found: $localPath');
    final total = await file.length();
    onProgress(0.0);
    final data = await _openData('STOR $remotePath');
    var sent = 0;
    try {
      await data.addStream(file.openRead().map((chunk) {
        sent += chunk.length;
        if (total > 0) onProgress((sent / total).clamp(0.0, 1.0));
        return chunk;
      }));
      await data.flush();
    } finally {
      // Closing the data connection marks the end of the file. close() only
      // shuts the sending side (TLS close_notify), and some servers wait for the
      // connection to end before replying, so tear it down fully after that.
      try {
        await data.close().timeout(const Duration(seconds: 5));
      } catch (_) {}
      data.destroy();
    }
    await _finish('STOR $remotePath');
    onProgress(1.0);
  }
}

class _Entry {
  final String name;
  final bool isDir;
  final bool isLink;
  final int size;
  final DateTime? modified;
  final int mode;
  _Entry(this.name, this.isDir, this.isLink, this.size, this.modified, [this.mode = 0]);
}
