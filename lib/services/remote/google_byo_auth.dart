import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:url_launcher/url_launcher.dart';

/// What a browser sign-in with the user's own OAuth client returns.
class ByoTokens {
  final String email;
  final String refreshToken;
  const ByoTokens(this.email, this.refreshToken);
}

/// The user cancelled the sign-in (no message needed).
class ByoAuthCancelled implements Exception {
  const ByoAuthCancelled();
}

class ByoAuthException implements Exception {
  final String message;
  const ByoAuthException(this.message);
  @override
  String toString() => message;
}

/// Google Drive sign-in with the user's own Google Cloud OAuth client ("Desktop
/// app" type), like rclone: the browser signs in and redirects to a one-off
/// server on 127.0.0.1 in this app (PKCE). Works without Play Services and
/// without this app being registered in anyone's Cloud project.
class GoogleByoAuth {
  static const _scope = 'https://www.googleapis.com/auth/drive openid email';
  static const _tokenUrl = 'https://oauth2.googleapis.com/token';

  static String _random(int bytes) {
    final r = Random.secure();
    return base64Url.encode(List<int>.generate(bytes, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  /// The redirect server of the sign-in in progress ([cancel] closes it).
  static HttpServer? _pending;

  /// Stops a sign-in that is waiting for the browser; [signIn] then throws
  /// [ByoAuthCancelled].
  static Future<void> cancel() async => _pending?.close(force: true);

  /// Opens Google's sign-in in the browser and waits (up to 5 minutes) for it.
  static Future<ByoTokens> signIn(String clientId, String clientSecret) async {
    await cancel();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _pending = server;
    final redirect = 'http://127.0.0.1:${server.port}';
    final verifier = _random(48);
    final challenge = base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
    final state = _random(16);
    final url = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
      'client_id': clientId,
      'redirect_uri': redirect,
      'response_type': 'code',
      'scope': _scope,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
      'access_type': 'offline',
      'prompt': 'consent',
      'state': state,
    });

    String code;
    try {
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw const ByoAuthException('No browser to open the Google sign-in page');
      }
      code = await _waitForCode(server, state).timeout(
        const Duration(minutes: 5),
        onTimeout: () => throw const ByoAuthException('Sign-in timed out'),
      );
    } finally {
      if (identical(_pending, server)) _pending = null;
      await server.close(force: true);
    }

    final res = await _post({
      'code': code,
      'client_id': clientId,
      'client_secret': clientSecret,
      'redirect_uri': redirect,
      'grant_type': 'authorization_code',
      'code_verifier': verifier,
    }, exchange: true);
    final refresh = res['refresh_token'] as String?;
    if (refresh == null) throw const ByoAuthException('Google did not return a refresh token');
    return ByoTokens(_emailFromIdToken(res['id_token'] as String?) ?? '', refresh);
  }

  /// The redirect carries ?code=... (or ?error=...); anything else (favicon) gets a 404.
  static Future<String> _waitForCode(HttpServer server, String state) async {
    await for (final req in server) {
      final q = req.uri.queryParameters;
      if (!q.containsKey('code') && !q.containsKey('error')) {
        req.response.statusCode = 404;
        await req.response.close();
        continue;
      }
      // Not our sign-in (another app or an old tab hitting the port): ignore it
      if (q['state'] != state) {
        req.response.statusCode = 400;
        await req.response.close();
        continue;
      }
      final ok = q['code'] != null;
      req.response.headers.contentType = ContentType.html;
      req.response.write('<!doctype html><meta name="viewport" content="width=device-width">'
          '<body style="font-family:sans-serif;padding:24px">'
          '<h2>${ok ? 'Signed in' : 'Sign-in failed'}</h2>'
          '<p>You can go back to File Manager now.</p></body>');
      await req.response.close();
      if (q['error'] != null) {
        throw ByoAuthException(q['error'] == 'access_denied'
            ? 'Access was not granted. If Google said "Access blocked", add this account as a test user of your Cloud project.'
            : 'Google sign-in failed: ${q['error']}');
      }
      return q['code']!;
    }
    throw const ByoAuthCancelled();
  }

  /// A fresh access token from the refresh token.
  static Future<(String, DateTime)> refresh(String clientId, String clientSecret, String refreshToken) async {
    final res = await _post({
      'client_id': clientId,
      'client_secret': clientSecret,
      'refresh_token': refreshToken,
      'grant_type': 'refresh_token',
    });
    if (res['access_token'] is! String) throw const ByoAuthException('Google did not return an access token');
    return (
      res['access_token'] as String,
      DateTime.now().add(Duration(seconds: (res['expires_in'] as num?)?.toInt() ?? 3600)),
    );
  }

  /// Revokes [refreshToken] at Google (connection unmounted / replaced by
  /// another account). Best effort: offline it just stays valid until unused.
  static Future<void> revoke(String refreshToken) async {
    if (refreshToken.isEmpty) return;
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await http.postUrl(Uri.https('oauth2.googleapis.com', '/revoke', {'token': refreshToken}));
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      req.contentLength = 0;
      await (await req.close()).drain<void>();
    } catch (_) {
    } finally {
      http.close(force: true);
    }
  }

  /// [exchange]: the sign-in's code exchange (its invalid_grant means a bad
  /// or reused code, not an expired sign-in).
  static Future<Map<String, dynamic>> _post(Map<String, String> form, {bool exchange = false}) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await http.postUrl(Uri.parse(_tokenUrl));
      final body = utf8.encode(Uri(queryParameters: form).query);
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.contentLength = body.length;
      req.add(body);
      final res = await req.close();
      final text = await utf8.decodeStream(res);
      Map<String, dynamic> json;
      try {
        json = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
      } catch (_) {
        // A proxy / captive portal page instead of Google's JSON
        throw ByoAuthException('Google token request failed (HTTP ${res.statusCode})');
      }
      if (res.statusCode >= 400) {
        final err = json['error'];
        if (err == 'invalid_grant') {
          throw ByoAuthException(exchange
              ? 'Google refused the sign-in. Please try again.'
              : 'Google Drive sign-in expired. Sign in again: Connect to Server > Google Drive.');
        }
        if (err == 'invalid_client') {
          throw const ByoAuthException('Google did not accept the client ID / secret');
        }
        throw ByoAuthException('Google token error: ${json['error_description'] ?? err ?? res.statusCode}');
      }
      return json;
    } finally {
      http.close(force: true);
    }
  }

  static String? _emailFromIdToken(String? idToken) {
    if (idToken == null) return null;
    try {
      final payload = idToken.split('.')[1];
      final json = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(payload)))) as Map<String, dynamic>;
      return json['email'] as String?;
    } catch (_) {
      return null;
    }
  }
}

/// Client secret and refresh token of a "own client" Google Drive connection,
/// kept together in its encrypted password field.
class ByoCredentials {
  final String secret;
  final String refreshToken;
  const ByoCredentials(this.secret, this.refreshToken);

  String encode() => jsonEncode({'secret': secret, 'refresh': refreshToken});

  static ByoCredentials decode(String password) {
    try {
      final m = jsonDecode(password) as Map<String, dynamic>;
      return ByoCredentials('${m['secret'] ?? ''}', '${m['refresh'] ?? ''}');
    } catch (_) {
      return const ByoCredentials('', '');
    }
  }
}
