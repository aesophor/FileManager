import 'package:flutter/material.dart';

import '../../models/network_connection_model.dart';
import 'dialog_header.dart';
import '../../services/network_connections_service.dart';

/// Asks "Unmount `name`?" and removes the saved connection on yes.
/// Used by the drawer's ⏏, the storage switcher and the Home remote cards.
Future<bool> confirmUnmount(BuildContext context, NetworkConnectionModel conn) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      // Same look as New File / Rename (FileActionDialogs)
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: DialogHeader(title: 'Unmount "${conn.displayName}"?', subtitle: 'The connection will be removed from your saved connections.', subtitleMaxLines: null),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text('Unmount'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  await NetworkConnectionsService.deleteConnection(conn.id);
  return true;
}
