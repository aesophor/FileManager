import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/network_connection_model.dart';
import '../../services/network_connections_service.dart';
import '../../services/remote/google_byo_auth.dart';
import '../../services/remote/remote_sessions.dart';
import '../../providers/file_manager_provider.dart';
import '../widgets/nfile_icon.dart';

/// Saves the Google Drive connection. One Google Drive at a time: signing in
/// again replaces the current one (same id; its cache stays for the same
/// account, and goes for another one).
Future<void> saveGoogleDriveConnection(
  FileManagerProvider provider,
  String email, {
  required String clientId,
  required ByoCredentials byo,
}) async {
  final existing = NetworkConnectionsService.getConnections().where((c) => c.type == 'GDrive').firstOrNull;
  final conn = NetworkConnectionModel(
    id: existing?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
    name: '',
    type: 'GDrive',
    host: email,
    port: 443,
    username: clientId,
    password: byo.encode(),
    rootPath: '/',
    protocol: 'byo',
  );
  // Save first: anything reconnecting meanwhile must get the new credentials
  await NetworkConnectionsService.saveConnection(conn);
  if (existing != null) {
    await RemoteSessions.close(existing.id);
    provider.forgetRemoteState(existing.id);
    // Another account's files under the same id: drop its cached copies and
    // revoke its sign-in
    if (existing.host.toLowerCase() != email.toLowerCase()) {
      await provider.dropRemoteCacheFor(existing.id);
      if (existing.protocol == 'byo') {
        unawaited(GoogleByoAuth.revoke(ByoCredentials.decode(existing.password).refreshToken));
      }
    }
  }
}

/// Google Drive with the user's own Google Cloud OAuth client: a setup guide,
/// the client ID / secret, then a browser sign-in. Pops true once saved.
class GoogleDriveSetupScreen extends StatefulWidget {
  const GoogleDriveSetupScreen({super.key});

  @override
  State<GoogleDriveSetupScreen> createState() => _GoogleDriveSetupScreenState();
}

class _GoogleDriveSetupScreenState extends State<GoogleDriveSetupScreen> {
  final _idController = TextEditingController();
  final _secretController = TextEditingController();
  bool _showSecret = false;
  bool _busy = false;

  /// Bumped by each sign-in, Cancel and leaving the screen: only the latest
  /// attempt may save or reset the button.
  int _attempt = 0;

  static const _steps = <(String, String, String?)>[
    (
      'Create a project and turn on the Drive API',
      'In Google Cloud Console, create a project (or pick one). Then APIs & Services > + Enable APIs and Services > search "Google Drive API" > Enable. It is free; no billing needed.',
      'https://console.cloud.google.com/apis/library/drive.googleapis.com',
    ),
    (
      'Set up the consent screen',
      'Google Auth Platform > Get started. App name: anything (e.g. "My File Manager"). Support email: yours. Audience: External. Contact email: yours. Accept and Create. Leave the logo empty (a logo makes Google ask for verification).',
      'https://console.cloud.google.com/auth/overview',
    ),
    (
      'Add yourself as a test user',
      'Left sidebar > Audience > Test users > + Add users > your Gmail > Save. Keep Publishing status at "Testing". Google will then ask you to sign in again every 7 days.',
      'https://console.cloud.google.com/auth/audience',
    ),
    (
      'Create a "Desktop app" client',
      'Left sidebar > Clients > + Create client > Application type: Desktop app > any name > Create. Copy the Client ID and Client secret into the fields below.',
      'https://console.cloud.google.com/auth/clients',
    ),
    (
      'Sign in',
      'Tap Sign in with Google below. Your browser opens; pick your account. "Google hasn\'t verified this app" is expected (it is your own app): tap Continue, allow Drive access, then come back here.',
      null,
    ),
  ];

  @override
  void initState() {
    super.initState();
    // Signed in this way before: fill in the same client
    final existing = NetworkConnectionsService.getConnections()
        .where((c) => c.type == 'GDrive' && c.protocol == 'byo')
        .firstOrNull;
    if (existing != null) {
      _idController.text = existing.username;
      _secretController.text = ByoCredentials.decode(existing.password).secret;
    }
  }

  @override
  void dispose() {
    _attempt++;
    GoogleByoAuth.cancel(); // leaving the screen ends a pending sign-in
    _idController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    final id = _idController.text.trim();
    final secret = _secretController.text.trim();
    if (!id.endsWith('.apps.googleusercontent.com') || secret.isEmpty) {
      _snack('Enter the Client ID (…apps.googleusercontent.com) and Client secret from step 4');
      return;
    }
    final provider = context.read<FileManagerProvider>();
    final my = ++_attempt;
    setState(() => _busy = true);
    try {
      final tokens = await GoogleByoAuth.signIn(id, secret);
      if (my != _attempt || !mounted) return;
      if (tokens.email.isEmpty) throw const ByoAuthException('Google did not say which account signed in');
      await saveGoogleDriveConnection(provider, tokens.email,
          clientId: id, byo: ByoCredentials(secret, tokens.refreshToken));
      if (!mounted) return;
      _snack('Google Drive (${tokens.email}) added');
      Navigator.pop(context, true);
    } on ByoAuthCancelled {
      // Cancel tapped: nothing to report
    } catch (e) {
      if (mounted) _snack('$e', error: true);
    } finally {
      if (mounted && my == _attempt) setState(() => _busy = false);
    }
  }

  void _snack(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.redAccent : null,
      behavior: SnackBarBehavior.floating,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withOpacity(0.65);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Google Drive: Own Client'),
        leading: IconButton(icon: const NfileIcon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Text(
              'Use your own Google Cloud project, so Google Drive works for any account without this app '
              'being approved by Google. About 10 minutes, once.',
              style: TextStyle(fontSize: 13, color: muted),
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < _steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 12,
                      backgroundColor: theme.colorScheme.primary.withOpacity(0.15),
                      child: Text('${i + 1}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: theme.colorScheme.primary)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_steps[i].$1, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                          const SizedBox(height: 2),
                          Text(_steps[i].$2, style: TextStyle(fontSize: 13, color: muted)),
                          if (_steps[i].$3 != null)
                            TextButton.icon(
                              style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                              icon: const Icon(Icons.open_in_new, size: 16),
                              label: const Text('Open in browser'),
                              onPressed: () => launchUrl(Uri.parse(_steps[i].$3!), mode: LaunchMode.externalApplication),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            TextField(
              controller: _idController,
              decoration: const InputDecoration(
                labelText: 'Client ID',
                hintText: '…apps.googleusercontent.com',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _secretController,
              obscureText: !_showSecret,
              decoration: InputDecoration(
                labelText: 'Client secret',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(_showSecret ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _showSecret = !_showSecret),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Stored encrypted on this phone. A Desktop app client secret is not a real secret '
              '(Google treats it as public), but keep it to yourself anyway.',
              style: TextStyle(fontSize: 11, color: muted),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _signIn,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.login),
              label: Text(_busy ? 'Waiting for the browser…' : 'Sign in with Google'),
            ),
            if (_busy)
              TextButton(
                onPressed: () {
                  _attempt++;
                  GoogleByoAuth.cancel();
                  setState(() => _busy = false);
                },
                child: const Text('Cancel sign-in'),
              ),
          ],
        ),
      ),
    );
  }
}
