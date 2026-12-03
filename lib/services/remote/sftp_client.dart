import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:dartssh2/dartssh2.dart';
import 'remote_client.dart';

class SftpRemoteClient implements RemoteClient {
  final String host;
  final int port;
  final String username;
  final String password;
  
  /// Checks the server's host key ("<type> aa:bb:..", MD5 of the key) before the
  /// password is sent; false aborts the connection. Null accepts any key.
  final FutureOr<bool> Function(String hostKey)? verifyHostKey;

  SSHClient? _sshClient;
  SftpClient? _sftpClient;

  SftpRemoteClient({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    this.verifyHostKey,
  });

  /// "ssh-ed25519 4f:2a:..": the form host keys are pinned in.
  static String hostKeyString(String type, List<int> md5) =>
      '$type ${md5.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':')}';

  @override
  Future<void> connect() async {
    final socket = await SSHSocket.connect(host, port, timeout: const Duration(seconds: 15));
    var rejected = false;
    _sshClient = SSHClient(
      socket,
      username: username,
      onPasswordRequest: () => password,
      onVerifyHostKey: verifyHostKey == null
          ? null
          : (type, fingerprint) async {
              final ok = await verifyHostKey!(hostKeyString(type, fingerprint));
              rejected = !ok;
              return ok;
            },
    );
    try {
      _sftpClient = await _sshClient!.sftp();
    } catch (e) {
      _sshClient?.close();
      _sshClient = null;
      if (rejected) {
        throw Exception(
          "The server's identity (SSH host key) changed since this connection was added. "
          'If the server was reinstalled, unmount the connection and add it again; '
          'otherwise someone may be intercepting the connection.',
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> disconnect() async {
    _sshClient?.close();
    await _sshClient?.done;
    _sshClient = null;
    _sftpClient = null;
  }

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    // List the real path: listing '.' (home) for '/' built wrong child paths
    // whenever the home folder isn't '/'.
    final absolutePath = path.isEmpty ? '/' : path;
    final items = await _sftpClient!.listdir(absolutePath);
    
    final list = <RemoteFileItem>[];
    for (final item in items) {
      if (!isSafeRemoteName(item.filename)) continue;
      final fullPath = path == '/' ? '/${item.filename}' : '$path/${item.filename}';
      var isDir = item.attr.isDirectory;
      var size = item.attr.size ?? 0;
      var mode = item.attr.mode?.value ?? 0;
      // listdir reports links themselves: open a link to a folder as a folder
      if (item.attr.isSymbolicLink) {
        try {
          final target = await _sftpClient!.stat(fullPath);
          isDir = target.isDirectory;
          size = isDir ? 0 : (target.size ?? 0);
          mode = target.mode?.value ?? mode;
        } catch (_) {
          // Broken link: list it as a file
        }
      }

      final modifyTimeSeconds = item.attr.modifyTime;
      final modifiedDate = modifyTimeSeconds != null
          ? DateTime.fromMillisecondsSinceEpoch(modifyTimeSeconds * 1000)
          : DateTime.now();

      list.add(RemoteFileItem(
        name: item.filename,
        path: fullPath,
        isDirectory: isDir,
        size: size,
        modified: modifiedDate,
        mode: mode & 0xfff,
      ));
    }
    return list;
  }

  @override
  Future<void> createDirectory(String path) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    await _sftpClient!.mkdir(path);
  }

  @override
  Future<void> delete(String path, bool isDir) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    if (isDir) {
      // A link to a folder is shown as a folder: remove the link, never what
      // it points to
      final own = await _sftpClient!.stat(path, followLink: false);
      if (own.isSymbolicLink) {
        await _sftpClient!.remove(path);
        return;
      }
      // rmdir only removes empty folders: delete the contents first (listdir
      // reports links as links, so they're removed, not descended into)
      for (final item in await _sftpClient!.listdir(path)) {
        if (!isSafeRemoteName(item.filename)) continue;
        await delete('$path/${item.filename}', item.attr.isDirectory);
      }
      await _sftpClient!.rmdir(path);
    } else {
      await _sftpClient!.remove(path);
    }
  }

  /// Via the statvfs@openssh.com extension (most OpenSSH servers).
  @override
  Future<RemoteSpace?> getSpace(String path) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    final st = await _sftpClient!.statvfs(path.isEmpty ? '/' : path);
    final unit = st.fundamentalBlockSize > 0 ? st.fundamentalBlockSize : st.blockSize;
    if (unit <= 0 || st.totalBlocks <= 0) return null;
    return RemoteSpace(total: unit * st.totalBlocks, free: unit * st.freeBlocksForNonRoot);
  }

  @override
  Future<void> chmod(String path, int mode) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    await _sftpClient!.setStat(path, SftpFileAttrs(mode: SftpFileMode.value(mode & 0xfff)));
  }

  @override
  Future<void> rename(String from, String to) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    await _sftpClient!.rename(from, to);
  }

  @override
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');
    
    final file = await _sftpClient!.open(remotePath);
    final stat = await _sftpClient!.stat(remotePath);
    final totalSize = stat.size ?? 0;
    
    final localFile = File(localPath);
    if (localFile.existsSync()) {
      localFile.deleteSync();
    }
    final sink = localFile.openWrite();
    
    int downloaded = 0;
    try {
      final stream = file.read();
      await for (final chunk in stream) {
        sink.add(chunk);
        downloaded += chunk.length;
        if (totalSize > 0) {
          onProgress(downloaded / totalSize);
        }
      }
    } finally {
      await sink.flush();
      await sink.close();
      await file.close();
    }
  }

  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath,
    Function(double progress) onProgress,
  ) async {
    if (_sftpClient == null) throw Exception('SFTP not connected');

    final localFile = File(localPath);
    if (!localFile.existsSync()) throw Exception('Local file not found: $localPath');

    final totalSize = await localFile.length();

    // Open remote file for writing
    final remoteFile = await _sftpClient!.open(
      remotePath,
      mode: SftpFileOpenMode.create | SftpFileOpenMode.truncate | SftpFileOpenMode.write,
    );

    onProgress(0.0);

    try {
      final writer = remoteFile.write(
        localFile.openRead().map((chunk) => Uint8List.fromList(chunk)),
        onProgress: (bytesWritten) {
          if (totalSize > 0) {
            onProgress((bytesWritten / totalSize).clamp(0.0, 1.0));
          }
        },
      );
      await writer.done;
    } finally {
      await remoteFile.close();
    }

    onProgress(1.0);
  }
}
