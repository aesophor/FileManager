import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ui/widgets/dialog_header.dart';
import 'apk_installer_service.dart';
import 'preferences_service.dart';

/// About › ⋮ › Check for updates / Automatic update: the latest GitHub release
/// of this app, and its APK for this phone's CPU, downloaded and installed.
class UpdateService {
  static const _repo = 'aesophor/file-manager';

  /// A newer release, or null if this is the latest. Throws if it can't tell.
  static Future<({String version, String? apkUrl, int apkSize, String pageUrl})?> _newer() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse('https://api.github.com/repos/$_repo/releases/latest'));
      req.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'FileManager-app');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) throw Exception('GitHub answered ${res.statusCode}');
      final j = jsonDecode(body) as Map<String, dynamic>;
      final latest = (j['tag_name'] as String? ?? '').replaceFirst(RegExp('^v'), '');
      final current = (await PackageInfo.fromPlatform()).version;
      if (!_isNewer(latest, current)) return null;
      // The APK for this CPU ("FileManager-1.4.5-arm64-v8a.apk")
      final abi = switch (Abi.current()) {
        Abi.androidArm64 => 'arm64-v8a',
        Abi.androidArm => 'armeabi-v7a',
        Abi.androidX64 => 'x86_64',
        _ => null,
      };
      final asset = abi == null
          ? null
          : (j['assets'] as List<dynamic>? ?? const [])
              .cast<Map<String, dynamic>>()
              .where((a) => (a['name'] as String? ?? '').endsWith('-$abi.apk'))
              .firstOrNull;
      return (
        version: latest,
        apkUrl: asset?['browser_download_url'] as String?,
        apkSize: (asset?['size'] as num?)?.toInt() ?? 0,
        pageUrl: j['html_url'] as String? ?? 'https://github.com/$_repo/releases/latest',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Whether version [a] ("1.4.10") is newer than [b] ("1.4.9").
  static bool _isNewer(String a, String b) {
    List<int> parts(String v) => v.split(RegExp(r'[.+-]')).map((s) => int.tryParse(s) ?? 0).toList();
    final x = parts(a), y = parts(b);
    for (var i = 0; i < x.length || i < y.length; i++) {
      final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
      if (d != 0) return d > 0;
    }
    return false;
  }

  static bool _checking = false;

  /// Check for updates: says what it found. [quiet] (automatic): says
  /// something only when there is an update.
  static Future<void> check(BuildContext context, {bool quiet = false}) async {
    if (_checking) return;
    _checking = true;
    try {
      void say(String text) => _say(context, text);

      if (!quiet) say('Checking for updates...');
      final ({String version, String? apkUrl, int apkSize, String pageUrl})? update;
      try {
        update = await _newer();
        await PreferencesService.saveLastUpdateCheck(DateTime.now());
      } catch (e) {
        if (!quiet) say('Could not check for updates: ${e.toString().replaceFirst('Exception: ', '')}');
        return;
      }
      if (!context.mounted) return;
      if (update == null) {
        if (!quiet) say('File Manager is up to date');
        return;
      }
      final current = (await PackageInfo.fromPlatform()).version;
      if (!context.mounted) return;
      final install = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: DialogHeader(
            title: 'Update available',
            subtitle: 'File Manager ${update!.version} is out (you have $current).'
                '${update.apkUrl == null ? '' : ' Download${update.apkSize > 0 ? ' ${(update.apkSize / 1048576).toStringAsFixed(0)} MB' : ''} and install it?'}',
            subtitleMaxLines: null,
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Later')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
              child: Text(update.apkUrl == null ? 'Open Release Page' : 'Install'),
            ),
          ],
        ),
      );
      if (install != true || !context.mounted) return;
      final url = update.apkUrl;
      if (url == null) {
        await launchUrl(Uri.parse(update.pageUrl), mode: LaunchMode.externalApplication);
        return;
      }
      final apk = await _download(context, url, update.apkSize);
      if (apk != null && context.mounted) await ApkInstallerService.installApk(context, apk);
    } finally {
      _checking = false;
    }
  }

  /// A message in the style of Home's "Press back again to exit" (replacing
  /// the one shown before, e.g. "Checking for updates...").
  static void _say(BuildContext context, String text) {
    if (!context.mounted) return;
    final theme = Theme.of(context);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text, style: TextStyle(color: theme.colorScheme.onPrimary, fontWeight: FontWeight.w600)),
        backgroundColor: theme.colorScheme.primary,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
  }

  /// Automatic update on: checks at most once a day (app start / back to it).
  static Future<void> autoCheck(BuildContext context) async {
    if (!PreferencesService.getAutoUpdate()) return;
    final last = PreferencesService.getLastUpdateCheck();
    if (last != null && DateTime.now().difference(last) < const Duration(days: 1)) return;
    await check(context, quiet: true);
  }

  /// Downloads the APK at [url] with a progress dialog (Cancel stops it).
  /// Returns its path, or null if cancelled or failed.
  static Future<String?> _download(BuildContext context, String url, int size) async {
    final progress = ValueNotifier<double?>(null);
    var cancelled = false;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    final nav = Navigator.of(context, rootNavigator: true);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const DialogHeader(title: 'Downloading update'),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, v, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v),
            const SizedBox(height: 8),
            Text(v == null ? '' : '${(v * 100).toStringAsFixed(0)}%'),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              client.close(force: true);
            },
            child: const Text('Cancel'),
          ),
        ],
      ),
    ));
    File? out;
    try {
      final dir = Directory(p.join((await getTemporaryDirectory()).path, 'updates'));
      if (await dir.exists()) await dir.delete(recursive: true); // (older downloads)
      await dir.create(recursive: true);
      out = File(p.join(dir.path, p.basename(Uri.parse(url).path)));
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, 'FileManager-app');
      final res = await req.close();
      if (res.statusCode != 200) throw Exception('GitHub answered ${res.statusCode}');
      final total = res.contentLength > 0 ? res.contentLength : size;
      final sink = out.openWrite();
      var got = 0;
      try {
        await for (final chunk in res.timeout(const Duration(seconds: 30))) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) progress.value = got / total;
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && got != total) throw Exception('The download was cut short');
      nav.pop();
      return out.path;
    } catch (e) {
      nav.pop();
      try {
        await out?.delete();
      } catch (_) {}
      if (!cancelled) _say(context, 'Could not download the update: ${e.toString().replaceFirst('Exception: ', '')}');
      return null;
    } finally {
      client.close(force: true); // (progress: the closing dialog may still read it)
    }
  }
}
