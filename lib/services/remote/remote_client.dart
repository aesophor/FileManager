import 'dart:async';

class RemoteFileItem {
  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final DateTime modified;
  /// Unix permission bits (0 when the protocol doesn't report them).
  final int mode;

  RemoteFileItem({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.modified,
    this.mode = 0,
  });

  String get formattedSize {
    if (isDirectory) return '';
    if (size <= 0) return '0 B';
    const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
    var i = 0;
    var doubleSize = size.toDouble();
    while (doubleSize >= 1000 && i < suffixes.length - 1) {
      doubleSize /= 1000;
      i++;
    }
    return '${doubleSize.toStringAsFixed(1)} ${suffixes[i]}';
  }
}

/// Capacity of the volume behind a remote folder.
class RemoteSpace {
  final int total;
  final int free;
  const RemoteSpace({required this.total, required this.free});
  int get used => (total - free).clamp(0, total);
}

/// Whether a file name sent by a server is safe to use as one path segment, here
/// and in local paths (downloads join it onto a local folder): a hostile server
/// could send '..' or 'a/../../x' to write outside the target folder.
bool isSafeRemoteName(String name) =>
    name.isNotEmpty && name != '.' && name != '..' && !name.contains('/') && !name.contains('\x00');

abstract class RemoteClient {
  Future<void> connect();
  Future<void> disconnect();
  Future<List<RemoteFileItem>> listDirectory(String path);
  Future<void> createDirectory(String path);
  Future<void> delete(String path, bool isDir);
  /// Renames / moves [from] to [to] on the same server (full remote paths).
  Future<void> rename(String from, String to);
  /// Sets Unix permission bits (SFTP, FTP via SITE CHMOD); throws
  /// UnsupportedError where the protocol has none (SMB, WebDAV).
  Future<void> chmod(String path, int mode);

  /// Why [path] can't be moved off this storage as copy + delete, from what its
  /// last listing showed (a folder: items that listing left out, which deleting
  /// the folder would take along uncopied; a file: one that's only an export).
  /// Null when nothing is in the way. (May look it up first: Google Drive)
  FutureOr<String?> moveProblem(String path);
  /// Total / free space of the volume holding [path], or null when the protocol
  /// can't tell (FTP) or [path] isn't on one volume (the SMB share list).
  Future<RemoteSpace?> getSpace(String path);
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress);
  Future<void> uploadFile(String localPath, String remotePath, Function(double progress) onProgress);
}
