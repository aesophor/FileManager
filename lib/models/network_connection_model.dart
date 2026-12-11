import '../services/remote/remote_paths.dart';

class NetworkConnectionModel {
  final String id;
  final String name;
  final String type;
  final String host;
  final int port;
  final String username;
  final String password;
  final String rootPath;
  final String protocol;

  NetworkConnectionModel({
    required this.id,
    required this.name,
    required this.type,
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    this.rootPath = '/',
    this.protocol = 'http',
  });

  /// Name shown in the UI: the user's name, or e.g. "SMB (192.168.1.10)" when left empty.
  String get displayName {
    if (type == 'saf') return safTitle;
    if (name.trim().isNotEmpty) return name;
    if (type == 'GDrive') return 'Google Drive'; // only one Google Drive at a time
    final label = switch (type) {
      'LAN/SMB' => 'SMB',
      'saf' => 'Folder',
      _ => type,
    };
    return '$label ($host)';
  }

  /// Title where the host / account is shown on a second line: the user's
  /// name, or the type ("SMB", "Google Drive").
  String get shortName {
    if (type == 'saf') return safTitle;
    if (name.trim().isNotEmpty) return name;
    return switch (type) {
      'LAN/SMB' => 'SMB',
      'saf' => 'Folder',
      'GDrive' => 'Google Drive',
      'WebDav' => 'WebDAV',
      _ => type,
    };
  }

  /// Server address, e.g. smb://192.168.1.10 (the account for Google Drive).
  String get address {
    final scheme = switch (type) {
      'LAN/SMB' => 'smb',
      'FTP' => protocol == 'ftpes' || protocol == 'ftps' ? 'ftps' : 'ftp',
      'SFTP' => 'sftp',
      'WebDav' => protocol == 'https' ? 'https' : 'http',
      _ => null,
    };
    if (type == 'saf') return hostLabel;
    return scheme == null ? host : '$scheme://$host';
  }

  /// Host / account line under the name (drawer, cards, storage switcher).
  String get hostLabel => type == 'saf' ? safSubtitle : host;

  // ── Picked folders (SAF): the one title and second line used everywhere ──

  /// App names of providers, by authority (filled by the provider from
  /// Android; null: unknown).
  static final Map<String, String?> appLabels = {};

  bool get _phoneStorageTree => safAuthority(rootPath) == 'com.android.externalstorage.documents';

  /// Title of a picked folder: on phone storage, the folder's name
  /// ("Documents"); in another app's storage, that app ("Termux"; the
  /// folder's name until the app's name is known).
  String get safTitle {
    final folder = name.trim().isNotEmpty ? name : 'Folder';
    if (_phoneStorageTree) return folder;
    return appLabels[safAuthority(rootPath)] ?? folder;
  }

  /// Second line of a picked folder: where its files really are
  /// (/storage/emulated/0/Documents, /data/data/com.termux/files/home), or
  /// its saf:// address when the app doesn't say.
  String get safSubtitle {
    final real = safRealPath;
    if (real != null) return real;
    final m = RegExp(r'/tree/([^/]+)').firstMatch(rootPath);
    if (_phoneStorageTree && m != null) {
      try {
        // "primary:Documents", "home:Notes" (Documents), "F929-FA97:Games"
        final id = Uri.decodeComponent(m.group(1)!);
        final colon = id.indexOf(':');
        if (colon > 0) {
          final vol = id.substring(0, colon);
          final rel = id.substring(colon + 1);
          final base = switch (vol) {
            'primary' => '/storage/emulated/0',
            'home' => '/storage/emulated/0/Documents',
            _ => '/storage/$vol',
          };
          return rel.isEmpty ? base : '$base/$rel';
        }
      } catch (_) {}
    }
    // (Its address as the address bar shows it, "~<id>" on a name clash;
    // a folder no longer saved, e.g. just removed: plain saf://<name>)
    final shown = RemotePaths.display(RemotePaths.rootFor(this));
    return RemotePaths.isRemote(shown) ? 'saf://${name.trim().isNotEmpty ? name : 'folder'}' : shown;
  }

  /// SAF providers of cloud storage apps, by the start of their authority
  /// (an app's authorities start with its package name; debug / beta
  /// builds add a suffix). Android doesn't tell other apps whether a
  /// provider is local (its roots need a system permission). Most apps that
  /// let a folder be picked keep their files on this phone (Termux,
  /// RetroArch, J2ME Loader), so any other is taken as local.
  static const _cloudAuthorityPrefixes = [
    'com.google.android.apps.docs', // Google Drive
    'com.dropbox.',
    'com.microsoft.skydrive', // OneDrive
    'com.nextcloud.',
    'org.nextcloud.',
    'com.owncloud.',
    'org.owncloud.',
    'com.synology.', // Synology Drive, DS file
    'mega.privacy.', // MEGA
    'com.box.',
    'com.pcloud.',
    'com.amazon.drive',
    'com.amazon.clouddrive',
    'com.seafile.',
    'com.mobisystems.mobidrive',
    'com.icedrive.',
    'com.yandex.disk',
    'com.wa2c.android.cifsdocumentsprovider', // SMB shares
    'dev.chenxiaolong.rsaf', // rclone remotes
    'org.cryptomator', // vaults, usually in a cloud
    'me.proton.android.drive',
    'com.android.mtp.', // a camera / phone plugged in over USB
  ];

  static bool _isCloudAuthority(String authority) => _cloudAuthorityPrefixes.any(authority.startsWith);

  /// The provider's name in a tree URI, as written: Dart's Uri lowercases
  /// it, but providers' names may have capitals ("…documentProvider").
  static String safAuthority(String treeUri) {
    final m = RegExp(r'^content://([^/]+)').firstMatch(treeUri);
    return m?.group(1) ?? '';
  }

  /// Where a SAF folder's files really are, when its app names documents by
  /// their path (Termux "/data/data/com.termux/files/home", RetroArch, J2ME
  /// Loader); null otherwise. (A cloud app's "/Photos" is a path on its
  /// server, not on this phone)
  String? get safRealPath {
    if (type != 'saf' || !onPhone) return null;
    final m = RegExp(r'/tree/([^/]+)').firstMatch(rootPath);
    if (m == null) return null;
    try {
      final id = Uri.decodeComponent(m.group(1)!);
      return id.startsWith('/') ? id : null;
    } catch (_) {
      return null;
    }
  }

  /// A SAF folder whose files are on this phone: listed and handled as local
  /// storage. A cloud app's SAF folder is remote storage, like a server.
  bool get onPhone {
    if (type != 'saf') return false;
    final authority = safAuthority(rootPath);
    return authority.isNotEmpty && !_isCloudAuthority(authority);
  }

  /// Listed under Remote Storage: servers, and SAF folders of cloud apps.
  bool get isRemoteStorage => !onPhone;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        'host': host,
        'port': port,
        'username': username,
        'password': password,
        'rootPath': rootPath,
        'protocol': protocol,
      };

  factory NetworkConnectionModel.fromJson(Map<String, dynamic> json) =>
      NetworkConnectionModel(
        id: json['id'] as String,
        name: json['name'] as String,
        type: json['type'] as String,
        host: json['host'] as String,
        port: json['port'] as int,
        username: json['username'] as String,
        password: json['password'] as String,
        rootPath: (json['rootPath'] as String?) ?? '/',
        protocol: (json['protocol'] as String?) ?? 'http',
      );
}
