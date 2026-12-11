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

  /// Host / account line under the name (drawer): a SAF folder has no host.
  String get hostLabel => type == 'saf' ? (onPhone ? 'Folder' : 'Folder from an app') : host;

  /// SAF providers whose files are on this phone (phone storage, Downloads,
  /// media, a USB camera, apps' own storage). Android doesn't tell other apps
  /// whether a provider is local (its roots need a system permission), so
  /// they're listed here.
  static const _onPhoneAuthorities = {
    'com.android.externalstorage.documents',
    'com.android.providers.downloads.documents',
    'com.android.providers.media.documents',
    'com.android.mtp.documents',
    'com.termux.documents',
    'com.retroarch.aarch64.documents',
    'com.retroarch.documents',
  };

  /// A SAF folder whose files are on this phone: listed and handled as local
  /// storage. Other SAF folders (a cloud app's) are remote storage, like a
  /// server; so is a provider not in the list.
  bool get onPhone => type == 'saf' && _onPhoneAuthorities.contains(Uri.tryParse(rootPath)?.authority);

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
