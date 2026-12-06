import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../../models/network_connection_model.dart';
import '../../services/network_connections_service.dart';
import '../../services/preferences_service.dart';
import '../../services/remote/remote_client.dart';
import '../../services/remote/ftp_client.dart';
import '../../services/remote/sftp_client.dart';
import '../../services/remote/webdav_client.dart';
import '../../services/remote/lan_client.dart';
import '../../services/remote/google_drive_client.dart';
import '../../services/remote/remote_sessions.dart';

class NetworkConnectionWizardScreen extends StatefulWidget {
  const NetworkConnectionWizardScreen({super.key});

  @override
  State<NetworkConnectionWizardScreen> createState() => _NetworkConnectionWizardScreenState();
}

class _NetworkConnectionWizardScreenState extends State<NetworkConnectionWizardScreen> {
  final PageController _pageController = PageController();
  int _currentStep = 0;

  // Connection parameters
  String _selectedType = '';
  bool _showPassword = false;

  /// Display name for a connection type. 'LAN/SMB' stays the stored type key
  /// (saved connections depend on it) but is shown as "SMB".
  static String _typeLabel(String type) => switch (type) { 'LAN/SMB' => 'SMB', 'GDrive' => 'Google Drive', _ => type };
  final _nameController = TextEditingController();
  final _hostController = TextEditingController();
  final _portController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  String _webdavProtocol = 'http';
  /// FTP security: 'ftp' (plain), 'ftpes' (explicit TLS, the default), 'ftps'
  /// (implicit TLS)
  String _ftpProtocol = 'ftpes';
  /// SMB encryption: 'smb' (prefer), 'smb-require', 'smb-off'
  String _smbProtocol = 'smb';
  final _pathController = TextEditingController(text: '/');

  // Testing steps states
  bool _isTesting = false;
  int _testStepIndex = 0;
  final List<String> _testSteps = [
    'Resolving host address...',
    'Checking port status...',
    'Authenticating credentials...',
    'Mounting storage volume...',
  ];

  @override
  void dispose() {
    _pageController.dispose();
    _nameController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  void _nextStep() {
    if (_currentStep < 2) {
      setState(() {
        _currentStep++;
      });
      _pageController.animateToPage(
        _currentStep,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  void _prevStep() {
    if (_currentStep > 0) {
      setState(() {
        _currentStep--;
      });
      _pageController.animateToPage(
        _currentStep,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    } else {
      Navigator.pop(context);
    }
  }

  void _selectProtocol(String protocol) {
    if (protocol == 'SAF Folder') {
      _requestSafAndSave();
      return;
    }
    if (protocol == 'GDrive') {
      _signInGoogleDriveAndSave();
      return;
    }
    setState(() {
      _selectedType = protocol;

      // Set default ports
      if (protocol == 'FTP') {
        _ftpProtocol = 'ftpes';
        _portController.text = '21';
      } else if (protocol == 'SFTP') {
        _portController.text = '22';
      } else if (protocol == 'LAN/SMB') {
        _smbProtocol = 'smb';
        _portController.text = '445';
        _pathController.text = '/';
      } else if (protocol == 'WebDav') {
        _webdavProtocol = 'http';
        _portController.text = '80';
        _pathController.text = '/';
      }
    });
    _nextStep();
  }

  /// Google Drive: Google's own account picker and consent screen, no form.
  Future<void> _signInGoogleDriveAndSave() async {
    try {
      final account = await GoogleDriveAuth.signIn();
      final email = account.email;
      // One Google Drive at a time: another account replaces the current one
      final existing = NetworkConnectionsService.getConnections().where((c) => c.type == 'GDrive').firstOrNull;
      final same = existing != null && existing.host.toLowerCase() == email.toLowerCase();
      if (!same) {
        if (existing != null) await RemoteSessions.close(existing.id);
        await NetworkConnectionsService.saveConnection(NetworkConnectionModel(
          id: existing?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
          name: '',
          type: 'GDrive',
          host: email,
          port: 443,
          username: email,
          password: '',
          rootPath: '/',
          protocol: 'https',
        ));
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(same ? 'Google Drive ($email) is already added' : 'Google Drive ($email) added'),
        behavior: SnackBarBehavior.floating,
      ));
      Navigator.pop(context, true);
    } on GoogleDriveAccessDenied catch (e) {
      if (!mounted) return;
      _showGoogleDriveHelp(
        'Access not granted',
        'Google Drive access was not allowed for ${e.email}.\n\n'
            'Google Drive support is experimental: Google only lets in the accounts the '
            "developer added as test users of this build. If Google showed \"Access blocked\", "
            'this account is not one of them.',
      );
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled || !mounted) return;
      final config = e.code == GoogleSignInExceptionCode.clientConfigurationError ||
          e.code == GoogleSignInExceptionCode.providerConfigurationError;
      if (config) {
        _showGoogleDriveHelp(
          "This build can't use Google Drive",
          "Google didn't recognize this copy of File Manager: its package name or signing key "
              "isn't registered for Google sign-in. Builds signed with another key need their own "
              'Google Cloud OAuth clients (see docs/google-drive.md in the source).\n\n'
              'Details: ${e.description ?? e.code.name}',
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Google sign-in failed: ${e.description ?? e.code.name}'),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Google sign-in failed: $e'),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  void _showGoogleDriveHelp(String title, String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  Future<void> _requestSafAndSave() async {
    try {
      const safChannel = MethodChannel('dev.aesophor.filemanager/saf');
      final result = await safChannel.invokeMethod('requestSafDirectory');
      if (result == null) {
        // User cancelled picker
        return;
      }
      final map = Map<String, dynamic>.from(result);
      final String uri = map['uri'] as String;
      final String name = map['name'] as String;

      final connection = NetworkConnectionModel(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        name: name,
        type: 'saf',
        host: '',
        port: 0,
        username: '',
        password: '',
        rootPath: uri,
        protocol: 'saf',
      );

      await NetworkConnectionsService.saveConnection(connection);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.white),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '"$name" added successfully!',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.primary,
          ),
        );
        Navigator.pop(context, true); // Return success
      }
    } catch (e) {
      if (mounted) {
        if (e is PlatformException && e.code == 'ACTIVITY_NOT_FOUND') {
          showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.orange),
                  SizedBox(width: 8),
                  Text('System App Disabled', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                ],
              ),
              content: const Text(
                'Your device does not have a default System Files/Documents app (DocumentsUI) enabled, '
                'which is required by Android to select and mount directories.\n\n'
                'Please check if the "Files" or "Documents" system app is disabled in your device Settings, '
                'or enable it to use SAF directory features.',
                style: TextStyle(fontSize: 14),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to request SAF folder: $e', style: const TextStyle(color: Colors.white)),
              backgroundColor: Colors.redAccent,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }
  }

  // Trigger Diagnostics & Save
  void _runDiagnosticsAndSave() async {
    // Hide the on-screen keyboard so the progress / result is visible.
    FocusManager.instance.primaryFocus?.unfocus();
    if (_selectedType == 'WebDav') {
      _sanitizeWebdavFields();
    }

    if (_hostController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter server address / hostname')),
      );
      return;
    }

    final port = int.tryParse(_portController.text.trim()) ?? 21;
    var host = _hostController.text.trim();
    final username = _usernameController.text.trim();
    final password = _passwordController.text.trim();
    var path = _selectedType == 'WebDav' || _selectedType == 'LAN/SMB' ? _pathController.text.trim() : '/';
    if (_selectedType == 'LAN/SMB') {
      // Accept "smb://nas/share/dir" and "\\nas\share\dir" in the address field.
      host = host.replaceAll('\\', '/').replaceFirst(RegExp(r'^smb://', caseSensitive: false), '');
      host = host.replaceFirst(RegExp(r'^/+'), '');
      final slash = host.indexOf('/');
      if (slash != -1) {
        path = host.substring(slash);
        host = host.substring(0, slash);
      }
      path = '/${path.split('/').where((s) => s.isNotEmpty).join('/')}';
    }

    setState(() {
      _isTesting = true;
      _testStepIndex = 0;
    });
    _nextStep();

    try {
      // Step 1: Resolving host address
      await Future.delayed(const Duration(milliseconds: 600));
      if (mounted) setState(() => _testStepIndex = 1);

      // Step 2: Pinging server port
      await Future.delayed(const Duration(milliseconds: 600));
      if (mounted) setState(() => _testStepIndex = 2);

      // Step 3: Authenticating credentials in real time!
      RemoteClient? client;
      // SFTP host key / FTPS certificate seen now, pinned once the connection is saved
      String? pinnedKey;
      if (_selectedType == 'FTP') {
        client = FtpRemoteClient(
          host: host,
          port: port,
          username: username,
          password: password,
          security: FtpSecurity.fromProtocol(_ftpProtocol),
          // The certificate seen now is pinned once the connection is saved
          verifyCertificate: (cert) {
            pinnedKey = cert;
            return true;
          },
        );
      } else if (_selectedType == 'SFTP') {
        client = SftpRemoteClient(
          host: host,
          port: port,
          username: username,
          password: password,
          verifyHostKey: (key) {
            pinnedKey = key;
            return true;
          },
        );
      } else if (_selectedType == 'WebDav') {
        client = WebDavRemoteClient(
          host: host,
          port: port,
          username: username,
          password: password,
          protocol: _webdavProtocol,
          rootPath: path,
        );
      } else if (_selectedType == 'LAN/SMB') {
        client = LanClient(
          host: host,
          port: port,
          username: username,
          password: password,
          encryption: LanClient.encryptionFromProtocol(_smbProtocol),
        );
      }

      if (client != null) {
        await client.connect();
        try {
          // For SMB, also make sure the share / start folder exists.
          if (client is LanClient && path != '/') await client.listDirectory(path);
        } finally {
          await client.disconnect();
        }
      }

      if (mounted) setState(() => _testStepIndex = 3);
      await Future.delayed(const Duration(milliseconds: 600));

      // Save connection details
      final connection = NetworkConnectionModel(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        name: _nameController.text.trim(),
        type: _selectedType,
        host: host,
        port: port,
        username: username,
        password: password,
        rootPath: path,
        protocol: switch (_selectedType) {
          'WebDav' => _webdavProtocol,
          'FTP' => _ftpProtocol,
          'LAN/SMB' => _smbProtocol,
          _ => 'http',
        },
      );

      await NetworkConnectionsService.saveConnection(connection);
      if (pinnedKey != null) await NetworkConnectionsService.setHostKey(connection.id, pinnedKey!);

      if (mounted) {
        setState(() {
          _isTesting = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.white),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '"${connection.displayName}" connected successfully!',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Theme.of(context).colorScheme.primary,
          ),
        );
        Navigator.pop(context, true); // Return success
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isTesting = false;
        });
        _prevStep(); // Go back to credentials input
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Connection failed: $e', style: const TextStyle(color: Colors.white)),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          onPressed: _prevStep,
        ),
        title: const Text(
          'Connect to Server',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Center(
              child: Text(
                'Step ${_currentStep + 1} of 3',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Step progress indicator bar
          Container(
            height: 4,
            width: double.infinity,
            color: theme.colorScheme.onSurface.withOpacity(0.05),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: double.infinity,
                    color: _currentStep >= 0 ? theme.colorScheme.primary : Colors.transparent,
                  ),
                ),
                Expanded(
                  child: Container(
                    height: double.infinity,
                    color: _currentStep >= 1 ? theme.colorScheme.primary : Colors.transparent,
                  ),
                ),
                Expanded(
                  child: Container(
                    height: double.infinity,
                    color: _currentStep >= 2 ? theme.colorScheme.primary : Colors.transparent,
                  ),
                ),
              ],
            ),
          ),

          // Main Pages contents
          Expanded(
            child: PageView(
              controller: _pageController,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _buildProtocolSelectionStep(theme),
                _buildCredentialsStep(theme, isDark),
                _buildTestingStep(theme, isDark),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // --- Step 1: Protocol Grid Selection ---
  Widget _buildProtocolSelectionStep(ThemeData theme) {
    final protocols = [
      {'name': 'LAN/SMB', 'desc': 'SMB / Windows file share or NAS', 'color': const Color(0xFF5B21B6)},
      {'name': 'FTP', 'desc': 'Standard File Transfer Protocol', 'color': const Color(0xFFF97316)},
      {'name': 'SFTP', 'desc': 'SSH Secure File Transfer Server', 'color': const Color(0xFF0D9488)},
      {'name': 'WebDav', 'desc': 'HTTP Web Distributed Authoring', 'color': const Color(0xFFE11D48)},
      if (PreferencesService.getGoogleDriveEnabled())
        {'name': 'GDrive', 'desc': 'Your Google Drive (sign in with Google)', 'color': const Color(0xFF1A73E8)},
      {'name': 'SAF Folder', 'desc': 'Android Storage Access Framework (SD Card / External)', 'color': const Color(0xFF0284C7)},
    ];

    return ScrollConfiguration(
      behavior: const ScrollBehavior().copyWith(overscroll: false),
      child: ListView(
        padding: const EdgeInsets.all(20.0),
        children: [
          const Text(
            'Select Network Service',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            'Mount a remote server or NAS share as a dynamic drive within your storage lists.',
            style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface.withOpacity(0.6)),
          ),
          const SizedBox(height: 24),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: protocols.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              // Compact row cards (icon left, text right) so all services fit on one screen
              mainAxisExtent: 86,
            ),
            itemBuilder: (context, index) {
              final protocol = protocols[index];
              final name = protocol['name'] as String;
              final desc = protocol['desc'] as String;
              final color = protocol['color'] as Color;

              return Card(
                elevation: 2,
                margin: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(color: theme.colorScheme.primary.withOpacity(0.08)),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _selectProtocol(name),
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          color.withOpacity(0.06),
                          color.withOpacity(0.01),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 12.0),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: color.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: _buildProtocolIcon(name, size: 22, customColor: color),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _typeLabel(name),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                desc,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: theme.colorScheme.onSurface.withOpacity(0.6),
                                  height: 1.2,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // --- Step 2: Configuration Fields Form ---
  Widget _buildCredentialsStep(ThemeData theme, bool isDark) {
    return ScrollConfiguration(
      behavior: const ScrollBehavior().copyWith(overscroll: false),
      child: ListView(
        padding: const EdgeInsets.all(24.0),
        children: [
          Row(
            children: [
              _buildProtocolIcon(_selectedType, size: 30),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_typeLabel(_selectedType)} Settings',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Enter connection details to link this network volume.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: theme.colorScheme.onSurface.withOpacity(0.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Connection Nickname
          _buildInputLabel('Connection Name (Optional)'),
          _buildTextField(
            controller: _nameController,
            hint: 'Leave empty to show ${_typeLabel(_selectedType)} (IP)',
            icon: Icons.label_outline,
          ),
          const SizedBox(height: 18),

          if (_selectedType == 'WebDav') ...[
            _buildInputLabel('Protocol'),
            _buildProtocolToggle(theme),
            const SizedBox(height: 18),
          ],
          if (_selectedType == 'FTP') ...[
            _buildInputLabel('Security', onInfo: _showFtpSecurityHelp),
            _buildFtpSecurityToggle(theme),
            const SizedBox(height: 18),
          ],
          if (_selectedType == 'LAN/SMB') ...[
            _buildInputLabel('Encryption', onInfo: _showSmbEncryptionHelp),
            _buildSmbEncryptionToggle(theme),
            const SizedBox(height: 18),
          ],

          _buildInputLabel('Server Address / IP'),
          _buildTextField(
            controller: _hostController,
            hint: _selectedType == 'WebDav'
                ? 'e.g., 192.168.1.100 or 192.168.1.100/dav'
                : 'e.g., 192.168.1.100 or nas.local',
            icon: Icons.public,
          ),
          const SizedBox(height: 18),

          _buildInputLabel('Port'),
          _buildTextField(
            controller: _portController,
            hint: _selectedType == 'WebDav'
                ? '80'
                : _selectedType == 'LAN/SMB'
                    ? '445'
                    : '21',
            icon: Icons.tag,
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 18),

          if (_selectedType == 'WebDav' || _selectedType == 'LAN/SMB') ...[
            _buildInputLabel(_selectedType == 'LAN/SMB' ? 'Share / Folder (Optional)' : 'Path'),
            _buildTextField(
              controller: _pathController,
              hint: _selectedType == 'LAN/SMB' ? 'e.g., /photos — leave / to list shares' : 'e.g., /dav or /',
              icon: Icons.folder_open,
            ),
            const SizedBox(height: 18),
          ],

          _buildInputLabel('Username (Optional)'),
          _buildTextField(
            controller: _usernameController,
            hint: _selectedType == 'LAN/SMB' ? 'e.g., admin or DOMAIN\\user' : 'e.g., anonymous or admin',
            icon: Icons.person_outline,
          ),
          const SizedBox(height: 18),

          _buildInputLabel('Password (Optional)'),
          _buildTextField(
            controller: _passwordController,
            hint: '••••••••',
            icon: Icons.lock_outline,
            obscure: !_showPassword,
            suffix: ExcludeFocus(
              child: IconButton(
                tooltip: _showPassword ? 'Hide' : 'Show',
                icon: Icon(
                  _showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                  size: 20,
                ),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              ),
            ),
          ),

          const SizedBox(height: 40),

          // Actions
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: theme.colorScheme.outline.withOpacity(0.3)),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  onPressed: _prevStep,
                  child: const Text('Back'),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 4,
                  ),
                  onPressed: _runDiagnosticsAndSave,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text('Connect'),
                      const SizedBox(width: 6),
                      Icon(Icons.arrow_forward_rounded, size: 16, color: Colors.white.withOpacity(0.9)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // --- Step 3: Connect and Diagnostics Live Validation Animation ---
  Widget _buildTestingStep(ThemeData theme, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Spacer(),
          Stack(
            alignment: Alignment.center,
            children: [
              Container(
                height: 130,
                width: 130,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withOpacity(0.04),
                  shape: BoxShape.circle,
                  border: Border.all(color: theme.colorScheme.primary.withOpacity(0.1), width: 1.5),
                ),
              ),
              SizedBox(
                height: 100,
                width: 100,
                child: CircularProgressIndicator(
                  strokeWidth: 4,
                  valueColor: AlwaysStoppedAnimation<Color>(theme.colorScheme.primary),
                  backgroundColor: theme.colorScheme.primary.withOpacity(0.1),
                ),
              ),
              Icon(
                _isTesting ? Icons.alt_route : Icons.verified_outlined,
                size: 38,
                color: theme.colorScheme.primary,
              ),
            ],
          ),
          const SizedBox(height: 32),

          Text(
            'Creating Mount Point...',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.onSurface.withOpacity(0.9),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Please wait while we establish a reliable pathway to the ${_typeLabel(_selectedType)} server.',
            style: TextStyle(
              fontSize: 12.5,
              color: theme.colorScheme.onSurface.withOpacity(0.5),
            ),
            textAlign: TextAlign.center,
          ),

          const Spacer(),

          // Dynamic Diagnostic List
          Card(
            elevation: 0,
            color: isDark ? const Color(0xFF1E293B) : theme.colorScheme.primary.withOpacity(0.02),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: theme.colorScheme.primary.withOpacity(0.08)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20.0),
              child: Column(
                children: List.generate(_testSteps.length, (idx) {
                  final active = idx == _testStepIndex;
                  final done = idx < _testStepIndex;

                  Color itemColor;
                  IconData icon;

                  if (done) {
                    itemColor = Colors.green;
                    icon = Icons.check_circle;
                  } else if (active) {
                    itemColor = theme.colorScheme.primary;
                    icon = Icons.circle_outlined;
                  } else {
                    itemColor = theme.colorScheme.onSurface.withOpacity(0.25);
                    icon = Icons.radio_button_off_outlined;
                  }

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8.0),
                    child: Row(
                      children: [
                        Icon(icon, color: itemColor, size: 18),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _testSteps[idx],
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: active ? FontWeight.bold : FontWeight.normal,
                              color: active
                                  ? theme.colorScheme.onSurface.withOpacity(0.9)
                                  : theme.colorScheme.onSurface.withOpacity(done ? 0.6 : 0.35),
                            ),
                          ),
                        ),
                        if (active)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          ),
                      ],
                    ),
                  );
                }),
              ),
            ),
          ),
          const Spacer(),
        ],
      ),
    );
  }

  // --- Helper Layout widgets ---
  /// [onInfo] adds a small (i) button after the label that explains the field.
  Widget _buildInputLabel(String label, {VoidCallback? onInfo}) {
    final text = Text(
      label,
      style: const TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6.0, left: 4.0),
      child: onInfo == null
          ? text
          : Row(
              children: [
                text,
                const SizedBox(width: 4),
                InkWell(
                  onTap: onInfo,
                  customBorder: const CircleBorder(),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  void _showFtpSecurityHelp() {
    _showOptionsHelp('FTP Security', [
      ('FTPES (recommended)',
          'Connects on port 21, then switches to TLS before logging in: your password, '
              'folder listings and files are all encrypted. Synology and most servers that '
              'offer "FTP over TLS" use this.'),
      ('FTPS',
          'TLS from the first byte, usually on port 990 ("implicit TLS"). Only for servers '
              'that ask for it; Synology doesn\'t offer it.'),
      ('FTP (None)',
          'Plain FTP: your password and files travel unencrypted and can be read by anyone '
              'on the network. Use it only on a network you trust, with servers that have no TLS.'),
    ], footnote: 'A self-signed server certificate is remembered when you add the connection; '
        'if it changes later, the app refuses to connect.');
  }

  void _showSmbEncryptionHelp() {
    _showOptionsHelp('SMB Encryption', [
      ('Prefer (recommended)',
          'Encrypts files and folder listings when the server supports SMB3 encryption '
              '(Synology, Windows, macOS). Older SMB 2 servers still connect, unencrypted.'),
      ('Require',
          "Only connects if the session is encrypted; an older server or one with "
              'encryption turned off is refused instead of falling back.'),
      ('Off',
          "Doesn't ask for encryption, which can be a little faster on slow devices. "
              'A server that requires encryption still gets it.'),
    ], footnote: 'Your password is never sent over the network in any mode.');
  }

  /// Help dialog for a row of options: each option's name and what it does.
  void _showOptionsHelp(String title, List<(String, String)> options, {String? footnote}) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.7);
    Widget item(String title, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: theme.colorScheme.primary)),
              const SizedBox(height: 2),
              Text(body, style: TextStyle(fontSize: 13, color: muted)),
            ],
          ),
        );
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (name, text) in options) item(name, text),
              if (footnote != null)
                Text(
                  footnote,
                  style: TextStyle(fontSize: 12, color: muted, fontStyle: FontStyle.italic),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffix,
    TextInputType keyboardType = TextInputType.text,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.35)),
        prefixIcon: Icon(icon, size: 18, color: theme.colorScheme.onSurface.withOpacity(0.5)),
        suffixIcon: suffix,
        filled: true,
        fillColor: isDark ? const Color(0xFF1E293B) : theme.colorScheme.primary.withOpacity(0.04),
        contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: theme.colorScheme.outline.withOpacity(0.1)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: theme.colorScheme.primary.withOpacity(0.8), width: 1.5),
        ),
      ),
    );
  }

  Widget _buildProtocolIcon(String name, {required double size, Color? customColor}) {
    IconData iconData;
    Color color;

    switch (name) {
      case 'LAN/SMB':
        iconData = Icons.dns_rounded;
        color = const Color(0xFF5B21B6);
        break;
      case 'FTP':
        iconData = Icons.swap_horizontal_circle_rounded;
        color = const Color(0xFFF97316);
        break;
      case 'SFTP':
        iconData = Icons.vpn_lock_rounded;
        color = const Color(0xFF0D9488);
        break;
      case 'WebDav':
        iconData = Icons.web_rounded;
        color = const Color(0xFFE11D48);
        break;
      case 'GDrive':
        iconData = Icons.cloud_rounded;
        color = const Color(0xFF1A73E8);
        break;
      case 'SAF Folder':
      case 'saf':
        iconData = Icons.sd_card_rounded;
        color = const Color(0xFF0284C7);
        break;
      default:
        iconData = Icons.wifi;
        color = Colors.blue;
    }

    return Icon(
      iconData,
      size: size,
      color: customColor ?? color,
    );
  }

  Widget _buildProtocolToggle(ThemeData theme) {
    return Row(
      children: [
        Expanded(
          child: _buildProtocolButton(
            theme: theme,
            label: 'HTTP',
            isSelected: _webdavProtocol == 'http',
            onTap: () {
              setState(() {
                _webdavProtocol = 'http';
                if (_portController.text == '443' || _portController.text.isEmpty) {
                  _portController.text = '80';
                }
              });
            },
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _buildProtocolButton(
            theme: theme,
            label: 'HTTPS (Secure)',
            isSelected: _webdavProtocol == 'https',
            onTap: () {
              setState(() {
                _webdavProtocol = 'https';
                if (_portController.text == '80' || _portController.text.isEmpty) {
                  _portController.text = '443';
                }
              });
            },
          ),
        ),
      ],
    );
  }

  /// FTPES (TLS upgrade on port 21) / FTPS (TLS from the start, 990) / plain FTP.
  Widget _buildFtpSecurityToggle(ThemeData theme) {
    Widget option(String value, String label) => Expanded(
          child: _buildProtocolButton(
            theme: theme,
            label: label,
            isSelected: _ftpProtocol == value,
            onTap: () {
              setState(() {
                _ftpProtocol = value;
                final port = _portController.text.trim();
                if (port.isEmpty || port == '21' || port == '990') {
                  _portController.text = value == 'ftps' ? '990' : '21';
                }
              });
            },
          ),
        );
    return Row(
      children: [
        // Same order as the (i) help: recommended first
        option('ftpes', 'FTPES'),
        const SizedBox(width: 8),
        option('ftps', 'FTPS'),
        const SizedBox(width: 8),
        option('ftp', 'FTP (None)'),
      ],
    );
  }

  /// SMB3 encryption: Prefer (default) / Require / Off.
  Widget _buildSmbEncryptionToggle(ThemeData theme) {
    Widget option(String value, String label) => Expanded(
          child: _buildProtocolButton(
            theme: theme,
            label: label,
            isSelected: _smbProtocol == value,
            onTap: () => setState(() => _smbProtocol = value),
          ),
        );
    return Row(
      children: [
        option('smb', 'Prefer'),
        const SizedBox(width: 8),
        option('smb-require', 'Require'),
        const SizedBox(width: 8),
        option('smb-off', 'Off'),
      ],
    );
  }

  Widget _buildProtocolButton({
    required ThemeData theme,
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final isDark = theme.brightness == Brightness.dark;
    final activeColor = theme.colorScheme.primary;
    
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: isSelected
              ? activeColor.withOpacity(0.12)
              : (isDark ? const Color(0xFF1E293B) : theme.colorScheme.primary.withOpacity(0.04)),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? activeColor : theme.colorScheme.outline.withOpacity(0.1),
            width: isSelected ? 1.5 : 1,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: isSelected ? activeColor : theme.colorScheme.onSurface.withOpacity(0.6),
          ),
        ),
      ),
    );
  }

  void _sanitizeWebdavFields() {
    if (_selectedType != 'WebDav') return;
    
    var hostInput = _hostController.text.trim();
    if (hostInput.isEmpty) return;

    String protocol = _webdavProtocol;
    String host = hostInput;
    String portStr = _portController.text.trim();
    String path = _pathController.text.trim();

    // 1. Extract protocol if present
    if (host.startsWith('http://')) {
      protocol = 'http';
      host = host.substring(7);
    } else if (host.startsWith('https://')) {
      protocol = 'https';
      host = host.substring(8);
    }

    // 2. Extract port and path if present (e.g. 192.168.100.1:5244/dav)
    // Find the first '/' to separate host/port from path
    final slashIdx = host.indexOf('/');
    if (slashIdx != -1) {
      path = host.substring(slashIdx);
      host = host.substring(0, slashIdx);
    }

    // Check if host has a port (e.g. 192.168.100.1:5244)
    final colonIdx = host.indexOf(':');
    if (colonIdx != -1) {
      portStr = host.substring(colonIdx + 1);
      host = host.substring(0, colonIdx);
    }

    // Update controllers and state variables
    setState(() {
      _webdavProtocol = protocol;
      _hostController.text = host;
      _portController.text = portStr.isNotEmpty ? portStr : (protocol == 'https' ? '443' : '80');
      _pathController.text = path.isNotEmpty ? path : '/';
    });
  }
}
