import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'remote_paths.dart';
import 'remote_sessions.dart';
import 'saf_client.dart';

/// Files of a picked folder whose files are on this phone (Termux): opened in
/// place through Android, never copied. Other apps get the file's own content
/// URI (they read and save it directly); the built-in text editor and image
/// viewer read and save its bytes.
class OnPhoneFiles {
  /// [path] is such a file (a virtual path in a folder on this phone).
  static bool handles(String path) => RemotePaths.isOnPhone(path);

  static Future<T> _run<T>(String path, Future<T> Function(SafRemoteClient client, String remotePath) op) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null) throw StateError('Folder not found: $path');
    return RemoteSessions.run(conn, (c) => op(c as SafRemoteClient, RemotePaths.remotePath(path)));
  }

  /// Whole file, held in memory: up to 64 MB (larger: an error).
  static Future<Uint8List> read(String path) => _run(path, (c, rp) => c.readBytes(rp));

  /// Deletes file [path]; throws if it couldn't.
  static Future<void> delete(String path) => _run(path, (c, rp) => c.delete(rp, false));

  /// Copies file [path] to the local file [dest], streamed (any size).
  static Future<void> copyTo(String path, String dest) => _run(path, (c, rp) => c.downloadFile(rp, dest, (_) {}));

  /// UTF-8 text; anything else throws (a FormatException), as a local file's
  /// readAsString does: saved back, replaced characters would corrupt it.
  static Future<String> readString(String path) async => const Utf8Decoder(allowMalformed: false).convert(await read(path));

  static Future<void> write(String path, Uint8List bytes) => _run(path, (c, rp) => c.writeBytes(rp, bytes));

  static Future<void> writeString(String path, String text) => write(path, Uint8List.fromList(utf8.encode(text)));

  /// Files without an extension (Termux's dotfiles, scripts): whether their
  /// content is text, found by [sniff] before they're opened (the viewer
  /// choice can't read a file here synchronously).
  static final Map<String, bool> _looksText = {};
  static bool? looksLikeText(String path) => _looksText[path];

  /// Reads the first 4 KB of [path] (a file without an extension) to tell
  /// text from binary.
  static Future<void> sniff(String path) async {
    if (!handles(path) || p.extension(path).isNotEmpty) return;
    try {
      _looksText[path] = isTextBytes(await _run(path, (c, rp) => c.readBytes(rp, max: 4096)));
    } catch (_) {
      _looksText[path] = false;
    }
  }

  /// The first 4 KB: empty, or no NUL bytes and valid UTF-8 → text.
  static bool isTextBytes(List<int> data) {
    final bytes = data.length > 4096 ? data.sublist(0, 4096) : data;
    if (bytes.isEmpty) return true;
    if (bytes.contains(0)) return false;
    try {
      const Utf8Decoder(allowMalformed: false).convert(bytes.length == 4096 ? wholeChars(bytes) : bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// [bytes] (the start of a file) without a character cut off at its end:
  /// the trailing bytes of an unfinished UTF-8 sequence are dropped.
  static List<int> wholeChars(List<int> bytes) {
    var start = bytes.length - 1;
    // Back to the sequence's first byte (at most 3 continuation bytes)
    while (start > 0 && bytes.length - start < 4 && bytes[start] & 0xC0 == 0x80) {
      start--;
    }
    if (start < 0) return bytes;
    final lead = bytes[start];
    final need = lead & 0x80 == 0 ? 1 : lead & 0xE0 == 0xC0 ? 2 : lead & 0xF0 == 0xE0 ? 3 : lead & 0xF8 == 0xF0 ? 4 : 1;
    return bytes.length - start < need ? bytes.sublist(0, start) : bytes;
  }

  /// Which file [path] is, whatever picked folder it's reached through
  /// (overlapping ones: Termux "~" and "~/proj"): its app and document ID.
  /// Null: unknown (not a file, unreadable).
  static Future<String?> fileId(String path) async {
    try {
      final u = Uri.parse((await intentArgs(path))['safDocUri']!);
      final i = u.pathSegments.indexOf('document');
      return i < 0 || i + 1 >= u.pathSegments.length ? null : '${u.authority}|${u.pathSegments[i + 1]}';
    } catch (_) {
      return null;
    }
  }

  /// Arguments for the native "imageIntent" (Open with, Use as, Edit with):
  /// the app gets the file's own writable content URI.
  static Future<Map<String, String>> intentArgs(String path) =>
      _run(path, (c, rp) async => {'safRootUri': c.rootUri, 'safDocUri': await c.documentUri(rp)});
}
