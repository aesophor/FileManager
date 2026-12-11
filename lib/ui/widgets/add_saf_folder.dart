import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../models/network_connection_model.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/network_connections_service.dart';

/// Picks a folder with Android's folder picker (SAF) and saves it; it's then
/// listed under Local Storage when its files are on this phone, else (a cloud
/// app's) under Remote Storage. Used by Local Storage's Add Folder (Home,
/// drawer, storage switcher). Returns whether a folder was added.
Future<bool> addSafFolder(BuildContext context) async {
  try {
    const safChannel = MethodChannel('dev.aesophor.filemanager/saf');
    final result = await safChannel.invokeMethod('requestSafDirectory');
    if (result == null) {
      // User cancelled picker
      return false;
    }
    final map = Map<String, dynamic>.from(result);
    final String uri = map['uri'] as String;
    final String name = map['name'] as String;

    // Already added (the same folder picked again, also through another
    // picker root: "Documents" vs Internal storage › Documents): not listed
    // twice. Compared by address, else by where its files really are
    final picked = NetworkConnectionModel(
        id: '', name: name, type: 'saf', host: '', port: 0, username: '', password: '', rootPath: uri, protocol: 'saf');
    final pickedAt = picked.hostLabel;
    final existing = NetworkConnectionsService.getConnections()
        .where((c) => c.type == 'saf' && (c.rootPath == uri || (pickedAt.startsWith('/') && c.hostLabel == pickedAt)))
        .firstOrNull;
    if (existing != null) {
      // A different address: the access just granted for it isn't needed
      if (!NetworkConnectionsService.getConnections().any((c) => c.type == 'saf' && c.rootPath == uri)) {
        try {
          await safChannel.invokeMethod('releasePermission', {'rootUri': uri});
        } catch (_) {}
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
            '"${existing.displayName}" is already in ${existing.onPhone ? 'Local' : 'Remote'} Storage',
            overflow: TextOverflow.ellipsis,
          ),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return false;
    }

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
    // Listed under Local Storage from the provider: ready before the
    // storage list reopens
    if (context.mounted) await context.read<FileManagerProvider>().refreshFolderVolumes();

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle, color: Theme.of(context).colorScheme.onPrimary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '"${connection.displayName}" added to ${connection.onPhone ? 'Local' : 'Remote'} Storage',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Theme.of(context).colorScheme.onPrimary),
                ),
              ),
            ],
          ),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Theme.of(context).colorScheme.primary,
        ),
      );
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      if (e is PlatformException && e.code == 'ACTIVITY_NOT_FOUND') {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text('System App Disabled'),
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
    return false;
  }
}
