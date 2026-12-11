import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/network_connection_model.dart';
import '../../services/network_connections_service.dart';
import '../../services/remote/google_byo_auth.dart';
import '../../services/remote/remote_sessions.dart';
import '../../providers/file_manager_provider.dart';

/// Saves the Google Drive connection. One Google Drive at a time: signing in
/// again replaces the current one (same id; its cache stays for the same
/// account, and goes for another one). [wanted]: false once the sign-in was
/// cancelled meanwhile: nothing is saved, and it returns false.
Future<bool> saveGoogleDriveConnection(
  FileManagerProvider provider,
  String email, {
  required String clientId,
  required ByoCredentials byo,
  bool Function()? wanted,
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
  // Another account under the same id: edits of the old one's files not
  // uploaded yet must never go to the new one (running uploads finish first)
  final otherAccount = existing != null && existing.host.toLowerCase() != email.toLowerCase();
  if (otherAccount) {
    try {
      await provider.waitForUploadsOf(existing.id); // (throws after 30 s)
      if (wanted != null && !wanted()) return false;
      await provider.strandConnectionEdits(existing.id, strict: true);
    } catch (_) {
      // Not switched: don't leave the new sign-in valid
      unawaited(GoogleByoAuth.revoke(byo.refreshToken));
      rethrow;
    }
  } else if (wanted != null && !wanted()) {
    return false;
  }
  // Save first: anything reconnecting meanwhile must get the new credentials
  await NetworkConnectionsService.saveConnection(conn);
  if (existing != null) {
    await RemoteSessions.close(existing.id);
    provider.forgetRemoteState(existing.id);
    // Another account's files under the same id: drop its cached copies and
    // revoke its sign-in
    if (otherAccount) {
      await provider.dropRemoteCacheFor(existing.id);
      if (existing.protocol == 'byo') {
        unawaited(GoogleByoAuth.revoke(ByoCredentials.decode(existing.password).refreshToken));
      }
    }
  }
  return true;
}

/// Google Drive with the user's own Google Cloud OAuth client: the client ID /
/// secret and a browser sign-in, with the setup guide below. Pops true once saved.
/// Step 2 of Connect to Server for Google Drive (shown inside the wizard, so
/// it slides in like the SMB / FTP settings).
class GoogleDriveSetupScreen extends StatefulWidget {
  /// Back button (not while signing in: that's Cancel).
  final VoidCallback onBack;
  /// Signed in and saved.
  final VoidCallback onAdded;
  /// Signing in started / ended (the wizard shows step 3 meanwhile).
  final ValueChanged<bool> onBusyChanged;

  const GoogleDriveSetupScreen({super.key, required this.onBack, required this.onAdded, required this.onBusyChanged});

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
      'Left sidebar > Clients > + Create client > Application type: Desktop app > any name > Create. Copy the Client ID and Client secret into the fields above.',
      'https://console.cloud.google.com/auth/clients',
    ),
    (
      'Sign in',
      'Tap Sign in above. Your browser opens; pick your account. "Google hasn\'t verified this app" is expected (it is your own app): tap Continue, allow Drive access, then come back here.',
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

  void _setBusy(bool busy) {
    setState(() => _busy = busy);
    widget.onBusyChanged(busy);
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
    _setBusy(true);
    try {
      final tokens = await GoogleByoAuth.signIn(id, secret);
      if (my != _attempt || !mounted) {
        // Cancelled after Google issued it: don't leave that sign-in valid
        unawaited(GoogleByoAuth.revoke(tokens.refreshToken));
        return;
      }
      if (tokens.email.isEmpty) throw const ByoAuthException('Google did not say which account signed in');
      final saved = await saveGoogleDriveConnection(provider, tokens.email,
          clientId: id,
          byo: ByoCredentials(secret, tokens.refreshToken),
          // (It may wait for uploads to the account it replaces: Cancel meanwhile)
          wanted: () => my == _attempt && mounted);
      if (!saved) {
        unawaited(GoogleByoAuth.revoke(tokens.refreshToken));
        return;
      }
      if (!mounted) return;
      _snack('"Google Drive (${tokens.email})" added to Remote Storage');
      widget.onAdded();
    } on ByoAuthCancelled {
      // Cancel tapped: nothing to report
    } catch (e) {
      if (mounted && my == _attempt) _snack('$e', error: true);
    } finally {
      if (mounted && my == _attempt) _setBusy(false);
    }
  }

  /// Field label and field look of the other Connect to Server forms (SMB, FTP...).
  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6.0, left: 4.0),
        child: Text(text, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0.2)),
      );

  InputDecoration _fieldDecoration(ThemeData theme, {required String hint, required IconData icon, Widget? suffix}) {
    final isDark = theme.brightness == Brightness.dark;
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.35)),
      prefixIcon: Icon(icon, size: 18, color: theme.colorScheme.onSurface.withOpacity(0.5)),
      suffixIcon: suffix,
      filled: true,
      fillColor: isDark ? const Color(0xFF1E293B) : theme.colorScheme.primary.withOpacity(0.04),
      contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: theme.colorScheme.outline.withOpacity(0.1)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: theme.colorScheme.primary.withOpacity(0.8), width: 1.5),
      ),
    );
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
    return SafeArea(
        child: ListView(
          // Same layout as the SMB / FTP / SFTP settings step
          padding: const EdgeInsets.all(24.0),
          children: [
            Row(
              children: [
                const Icon(Icons.add_to_drive_rounded, size: 30, color: Color(0xFF1A73E8)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Google Drive Settings', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                      Text(
                        'Enter your Google Cloud client to link your Drive.',
                        style: TextStyle(fontSize: 12.5, color: theme.colorScheme.onSurface.withOpacity(0.5)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            _label('Client ID'),
            TextField(
              controller: _idController,
              style: const TextStyle(fontSize: 14),
              decoration: _fieldDecoration(theme, hint: '…apps.googleusercontent.com', icon: Icons.badge_outlined),
            ),
            const SizedBox(height: 18),
            _label('Client Secret'),
            TextField(
              controller: _secretController,
              obscureText: !_showSecret,
              style: const TextStyle(fontSize: 14),
              decoration: _fieldDecoration(
                theme,
                hint: 'GOCSPX-…',
                icon: Icons.lock_outline_rounded,
                suffix: IconButton(
                  icon: Icon(_showSecret ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 20),
                  onPressed: () => setState(() => _showSecret = !_showSecret),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text(
                'Stored encrypted on this phone. A Desktop app client secret is not a real secret '
                '(Google treats it as public), but keep it to yourself anyway.',
                style: TextStyle(fontSize: 11, color: muted),
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: theme.colorScheme.outline.withOpacity(0.3)),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    // While waiting for the browser this cancels the sign-in
                    onPressed: _busy
                        ? () {
                            _attempt++;
                            GoogleByoAuth.cancel();
                            _setBusy(false);
                          }
                        : widget.onBack,
                    child: Text(_busy ? 'Cancel' : 'Back'),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.colorScheme.primary,
                      foregroundColor: theme.colorScheme.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      elevation: 4,
                    ),
                    onPressed: _busy ? null : _signIn,
                    child: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Text('Sign in'),
                              const SizedBox(width: 6),
                              Icon(Icons.arrow_forward_rounded, size: 16, color: Colors.white.withOpacity(0.9)),
                            ],
                          ),
                  ),
                ),
              ],
            ),
            if (_busy)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  'Waiting for the browser. Sign in there, then come back here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: muted),
                ),
              ),

            // How to get the client ID / secret
            const SizedBox(height: 32),
            Text('How to get a Client ID', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
              'Use your own Google Cloud project, so Google Drive works for any account without this app '
              'being approved by Google. About 10 minutes, once.',
              style: TextStyle(fontSize: 12.5, color: muted),
            ),
            const SizedBox(height: 14),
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
          ],
        ),
      );
  }
}
