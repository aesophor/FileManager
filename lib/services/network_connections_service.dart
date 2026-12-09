import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/network_connection_model.dart';

/// Saved network connections.
///
/// Passwords are encrypted with an AES-256-GCM key held in the Android Keystore
/// (SecretsBridge.kt): the stored JSON has "passwordSealed": "v1:..." instead of
/// "password". Everything is decrypted once in [init] and kept in memory, so
/// [getConnections] stays synchronous.
class NetworkConnectionsService {
  static const String _keyConnections = 'network_connections';
  static const _secrets = MethodChannel('dev.aesophor.filemanager/secrets');
  static SharedPreferences? _prefs;

  /// Decrypted connections, in saved order.
  static List<NetworkConnectionModel>? _cache;

  /// Encrypted password per connection id, as stored.
  static final Map<String, String> _sealed = {};

  /// Bumped whenever a connection is saved or deleted, so lists (Home's
  /// All Storage, the drawer) can rebuild.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  /// Connections whose saved password couldn't be decrypted (restored from
  /// another phone or a reinstall): it has to be entered again.
  static int lockedPasswords = 0;

  static Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    if (_cache != null) return;
    final list = <NetworkConnectionModel>[];
    var migrate = false;
    lockedPasswords = 0;
    loadFailed = false;
    final str = _prefs!.getString(_keyConnections);
    if (str != null && str.isNotEmpty) {
      try {
        for (final e in json.decode(str) as List<dynamic>) {
          final m = Map<String, dynamic>.from(e as Map);
          final sealed = m['passwordSealed'] as String?;
          if (sealed != null) {
            _sealed[m['id'] as String] = sealed;
            // Undecryptable (data restored on another phone): the password has
            // to be entered again
            final password = await _open(sealed);
            if (password == null) lockedPasswords++;
            m['password'] = password ?? '';
          } else if (((m['password'] as String?) ?? '').isNotEmpty) {
            migrate = true; // saved before passwords were encrypted
          }
          m['password'] ??= '';
          list.add(NetworkConnectionModel.fromJson(m));
        }
      } catch (e) {
        loadFailed = true;
        debugPrint('Failed to load network connections: $e');
      }
    }
    _cache = list;
    if (migrate) await _persist();
  }

  /// The connections in settings [values] (a backup about to be restored),
  /// without passwords; throws if they aren't a saved list at all. [partial]: some couldn't be read (as with [loadFailed],
  /// the app then won't have those after loading them).
  static ({List<NetworkConnectionModel> list, bool partial}) parseSaved(Map<String, Object?> values) {
    final list = <NetworkConnectionModel>[];
    final str = values[_keyConnections];
    if (str != null && str is! String) throw Exception('Unexpected value for "$_keyConnections"; is this a settings backup?');
    if (str is! String || str.isEmpty) return (list: list, partial: false);
    try {
      for (final e in json.decode(str) as List<dynamic>) {
        final m = Map<String, dynamic>.from(e as Map)..['password'] = '';
        list.add(NetworkConnectionModel.fromJson(m));
      }
    } catch (_) {
      return (list: list, partial: true);
    }
    return (list: list, partial: false);
  }

  /// The saved list couldn't be read completely: [getConnections] may be
  /// missing some (the cache trim then keeps every connection's folder).
  static bool loadFailed = false;

  static List<NetworkConnectionModel> getConnections() => List.of(_cache ?? const []);

  /// Re-reads the saved connections (after Settings Restore replaced them);
  /// otherwise the next save would write the old in-memory list back over them.
  static Future<void> reload() async {
    _cache = null;
    _sealed.clear();
    await init();
    revision.value++;
  }

  static Future<void> saveConnection(NetworkConnectionModel conn) async {
    await init();
    final current = _cache!;
    final index = current.indexWhere((c) => c.id == conn.id);
    if (index >= 0) {
      current[index] = conn;
    } else {
      current.add(conn);
    }
    _sealed.remove(conn.id); // re-encrypt the (possibly new) password
    await _persist();
    revision.value++;
  }

  /// SFTP host key / FTPS certificate pinned for a connection on first connect
  /// (trust on first use).
  static String? hostKey(String id) => _prefs?.getString('host_key_$id');

  static Future<void> setHostKey(String id, String key) async {
    await init();
    await _prefs?.setString('host_key_$id', key);
  }

  static Future<void> deleteConnection(String id) async {
    await init();
    await _prefs?.remove('host_key_$id');
    _cache!.removeWhere((c) => c.id == id);
    _sealed.remove(id);
    await _persist();
    revision.value++;
  }

  /// Writes the connections with encrypted passwords. A password that can't be
  /// encrypted (no Keystore: tests, desktop) is kept as before rather than lost.
  static Future<void> _persist() async {
    final out = <Map<String, dynamic>>[];
    for (final c in _cache!) {
      final m = c.toJson();
      // An existing sealed password is written back even when it couldn't be
      // decrypted this time, so a Keystore hiccup never erases it
      final sealed = _sealed[c.id] ?? (c.password.isNotEmpty ? await _seal(c.password) : null);
      if (sealed != null) {
        _sealed[c.id] = sealed;
        m.remove('password');
        m['passwordSealed'] = sealed;
      }
      out.add(m);
    }
    await _prefs?.setString(_keyConnections, json.encode(out));
  }

  static Future<String?> _seal(String plain) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _secrets.invokeMethod<String>('seal', {'plain': plain});
    } catch (e) {
      debugPrint('Could not encrypt a connection password: $e');
      return null;
    }
  }

  static Future<String?> _open(String sealed) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _secrets.invokeMethod<String>('open', {'sealed': sealed});
    } catch (e) {
      debugPrint('Could not decrypt a connection password: $e');
      return null;
    }
  }
}
