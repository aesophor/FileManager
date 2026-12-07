import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'remote_client.dart';

class LanDiscoveredServer {
  final String host;
  final int port;
  final String type; // 'FTP', 'SFTP', 'LAN/SMB', 'WebDav'
  final String name;

  LanDiscoveredServer({
    required this.host,
    required this.port,
    required this.type,
    required this.name,
  });
}

/// Real SMB2/3 client backed by smbj on the Android side (SmbBridge.kt).
///
/// Paths are `/share/dir/file`; `/` lists the server's shares.
class LanClient implements RemoteClient {
  @override
  String? moveProblem(String path) => null; // (deletes child by child: what it didn't list stays)

  @override
  Future<void> chmod(String path, int mode) async =>
      throw UnsupportedError("This protocol doesn't have Unix permissions");

  final String host;
  final int port;
  final String username;
  final String password;

  /// SMB3 encryption: 'prefer' (encrypt when the server can), 'require' (refuse
  /// an unencrypted session) or 'off' (don't ask; the server may still enforce it).
  /// Stored in NetworkConnectionModel.protocol as smb / smb-require / smb-off.
  final String encryption;

  static String encryptionFromProtocol(String protocol) => switch (protocol) {
        'smb-require' => 'require',
        'smb-off' => 'off',
        _ => 'prefer',
      };
  
  static const _channel = MethodChannel('dev.aesophor.filemanager/smb');
  static final Map<int, Function(double progress)> _progressListeners = {};
  static int _nextTransferId = 1;
  static bool _handlerInstalled = false;
  static bool _legacyCleaned = false;

  /// Native session id (see SmbBridge.kt); null while disconnected.
  int? _sessionId;

  LanClient({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    this.encryption = 'prefer',
  });

  static Future<List<String>> getLocalIps() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list();
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
            ips.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return ips;
  }

  static Future<List<LanDiscoveredServer>> scanSubnet({
    required Function(double progress) onProgress,
  }) async {
    final discovered = <LanDiscoveredServer>[];
    final localIps = await getLocalIps();
    
    var baseSubnet = '192.168.1';
    if (localIps.isNotEmpty) {
      final parts = localIps.first.split('.');
      if (parts.length >= 3) {
        baseSubnet = '${parts[0]}.${parts[1]}.${parts[2]}';
      }
    }

    final targetPorts = {
      21: 'FTP',
      22: 'SFTP',
      445: 'LAN/SMB',
      80: 'WebDav',
      8080: 'WebDav',
    };

    const maxIps = 254;
    var scannedCount = 0;
    
    // Scan in parallel batches
    final futures = <Future<void>>[];
    for (var i = 1; i <= maxIps; i++) {
      final ip = '$baseSubnet.$i';
      futures.add(Future(() async {
        for (final entry in targetPorts.entries) {
          final port = entry.key;
          final type = entry.value;
          try {
            final socket = await Socket.connect(ip, port, timeout: const Duration(milliseconds: 150));
            socket.destroy();
            discovered.add(LanDiscoveredServer(
              host: ip,
              port: port,
              type: type,
              name: '$type Server ($ip)',
            ));
          } catch (_) {}
        }
        scannedCount++;
        onProgress(scannedCount / maxIps);
      }));
    }

    await Future.wait(futures);
    return discovered;
  }

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'progress') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        final listener = _progressListeners[args['transferId'] as int];
        final total = (args['total'] as num).toInt();
        if (listener != null && total > 0) {
          listener(((args['done'] as num) / total).clamp(0.0, 1.0).toDouble());
        }
      }
      return null;
    });
  }

  /// The old mock kept a fake file tree in SharedPreferences; drop it.
  static Future<void> _cleanLegacyVirtualFs() async {
    if (_legacyCleaned) return;
    _legacyCleaned = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().where((k) => k.startsWith('smb_virtual_fs_')).toList()) {
        await prefs.remove(key);
      }
    } catch (_) {}
  }

  Future<T?> _call<T>(String method, Map<String, dynamic> args) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw Exception(e.message ?? e.code);
    }
  }

  int get _id {
    final id = _sessionId;
    if (id == null) throw Exception('SMB not connected');
    return id;
  }

  @override
  Future<void> connect() async {
    _installHandler();
    unawaited(_cleanLegacyVirtualFs());
    _sessionId = await _call<int>('connect', {
      'host': host,
      'port': port,
      'username': username,
      'password': password,
      'encryption': encryption,
    });
  }

  @override
  Future<void> disconnect() async {
    final id = _sessionId;
    _sessionId = null;
    if (id != null) await _call<void>('disconnect', {'id': id});
  }

  @override
  Future<List<RemoteFileItem>> listDirectory(String path) async {
    final raw = await _call<List<dynamic>>('list', {'id': _id, 'path': path}) ?? const [];
    final base = path.endsWith('/') ? path : '$path/';
    return raw
        .map((e) => Map<String, dynamic>.from(e as Map))
        .where((m) => isSafeRemoteName(m['name'] as String))
        .map((m) {
      final name = m['name'] as String;
      return RemoteFileItem(
        name: name,
        path: '$base$name',
        isDirectory: m['isDir'] as bool,
        size: (m['size'] as num).toInt(),
        modified: DateTime.fromMillisecondsSinceEpoch((m['mtimeMs'] as num).toInt()),
      );
    }).toList();
  }

  @override
  Future<void> createDirectory(String path) => _call<void>('mkdir', {'id': _id, 'path': path});

  @override
  Future<void> delete(String path, bool isDir) =>
      _call<void>('delete', {'id': _id, 'path': path, 'isDir': isDir});

  @override
  Future<RemoteSpace?> getSpace(String path) async {
    final m = await _call<Map<dynamic, dynamic>>('space', {'id': _id, 'path': path});
    if (m == null) return null;
    return RemoteSpace(total: (m['total'] as num).toInt(), free: (m['free'] as num).toInt());
  }

  @override
  Future<void> rename(String from, String to) =>
      _call<void>('rename', {'id': _id, 'path': from, 'to': to});

  Future<void> _transfer(String method, String remotePath, String localPath,
      Function(double progress) onProgress) async {
    final transferId = _nextTransferId++;
    _progressListeners[transferId] = onProgress;
    try {
      onProgress(0.0);
      await _call<void>(method, {
        'id': _id,
        'path': remotePath,
        'local': localPath,
        'transferId': transferId,
      });
      onProgress(1.0);
    } finally {
      _progressListeners.remove(transferId);
    }
  }

  @override
  Future<void> downloadFile(String remotePath, String localPath, Function(double progress) onProgress) =>
      _transfer('download', remotePath, localPath, onProgress);

  @override
  Future<void> uploadFile(String localPath, String remotePath, Function(double progress) onProgress) =>
      _transfer('upload', remotePath, localPath, onProgress);
}
