import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/network_connection_model.dart';
import 'dialog_header.dart';
import '../../services/network_connections_service.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/remote/remote_sessions.dart';
import '../../services/remote/google_byo_auth.dart';
import 'package:provider/provider.dart';

/// Asks "Unmount `name`?" and removes the saved connection on yes.
/// Used by the drawer's ⏏, the storage switcher and the Home remote cards.
Future<bool> confirmUnmount(BuildContext context, NetworkConnectionModel conn) async {
  // Read now: the caller (e.g. the drawer) may be gone once the dialog closes
  final provider = context.read<FileManagerProvider>();
  // Changed files not uploaded yet: kept on the phone, said here
  // (A folder on this phone: no local cache files; a cloud app's: like a server)
  final unsent = conn.onPhone ? 0 : await provider.unsentCountFor(conn.id);
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      // Same look as New File / Rename (FileActionDialogs)
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      // A picked folder isn't a connection: it's only taken off the list
      title: conn.type == 'saf'
          ? DialogHeader(
              title: 'Remove "${conn.displayName}"?',
              subtitle: 'This only removes the bookmark. The folder itself will remain in the storage.'
                  // (A cloud app's folder: edits not uploaded yet, as for a server)
                  '${unsent == 0 ? '' : '\n\n$unsent changed file${unsent == 1 ? '' : 's'} not uploaded yet '
                      '${unsent == 1 ? 'stays' : 'stay'} on this phone: save or discard '
                      '${unsent == 1 ? 'it' : 'them'} in Settings › Remote File Cache › Unsent Changes.'}',
              subtitleMaxLines: null)
          : DialogHeader(
              title: 'Unmount "${conn.displayName}"?',
              subtitle: 'The connection will be removed from your saved connections.'
                  '${unsent == 0 ? '' : '\n\n$unsent changed file${unsent == 1 ? '' : 's'} not uploaded yet '
                      '${unsent == 1 ? 'stays' : 'stay'} on this phone: save or discard '
                      '${unsent == 1 ? 'it' : 'them'} in Settings › Remote File Cache › Unsent Changes.'}',
              subtitleMaxLines: null),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(
            // (Remove: red, as Delete's)
            backgroundColor: conn.type == 'saf' ? Colors.red : null,
            foregroundColor: conn.type == 'saf' ? Colors.white : null,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(conn.type == 'saf' ? 'Remove' : 'Unmount'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  await NetworkConnectionsService.deleteConnection(conn.id);
  // SAF folders are listed from the provider: drop it there before returning,
  // so the storage list reopened right after doesn't show it
  if (conn.type == 'saf') await provider.refreshFolderVolumes();
  // Then stop its session, before the cache goes, so a running download can't
  // recreate the folder
  await RemoteSessions.close(conn.id);
  // SAF folder: give back the access Android granted to the picked folder,
  // unless another saved connection uses the same folder (one grant per URI)
  if (conn.type == 'saf' &&
      !NetworkConnectionsService.loadFailed && // can't tell whether another one uses it
      !NetworkConnectionsService.getConnections().any((c) => c.type == 'saf' && c.rootPath == conn.rootPath)) {
    try {
      await const MethodChannel('dev.aesophor.filemanager/saf').invokeMethod('releasePermission', {'rootUri': conn.rootPath});
    } catch (_) {}
  }
  // Google Drive: revoke the sign-in too (best effort, in the background)
  if (conn.type == 'GDrive' && conn.protocol == 'byo') {
    unawaited(GoogleByoAuth.revoke(ByoCredentials.decode(conn.password).refreshToken));
  }
  // Its cached files would never be found again (a re-added server gets a new id)
  await provider.dropRemoteCacheFor(conn.id);
  return true;
}
