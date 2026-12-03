import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../../core/utils.dart';
import '../../models/file_item_model.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/remote/remote_paths.dart';
import 'info_row.dart';
import 'permissions_dialog.dart';

/// Info for network files / folders (the local Properties dialog reads the
/// file system): name, location, type, size, item count, modified, connection.
class RemoteInfoDialog extends StatelessWidget {
  final List<String> paths;
  final FileManagerProvider provider;

  const RemoteInfoDialog({super.key, required this.paths, required this.provider});

  FileItemModel? _item(String path) {
    for (final f in [...provider.activeTab.currentFiles, ...provider.activeTab.searchResults]) {
      if (f.path == path) return f;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final items = paths.map(_item).whereType<FileItemModel>().toList();
    final conn = paths.isEmpty ? null : RemotePaths.connectionFor(paths.first);
    final rows = <Widget>[];

    if (items.length == 1) {
      final item = items.first;
      rows.addAll([
        InfoRow(label: 'Name', value: item.name, copyable: true),
        InfoRow(label: 'Path', value: RemotePaths.display(item.path), copyable: true),
        InfoRow(
          label: 'Type',
          value: item.isDirectory ? 'Folder' : (lookupMimeType(item.name) ?? (p.extension(item.name).isEmpty ? 'File' : p.extension(item.name).substring(1).toUpperCase())),
        ),
        if (item.isDirectory)
          FutureBuilder<int>(
            future: provider.remoteItemCount(item.path),
            builder: (context, snap) => InfoRow(
              label: 'Contains',
              value: !snap.hasData ? 'Counting...' : (snap.data! < 0 ? 'Unknown' : '${snap.data} item${snap.data == 1 ? '' : 's'}'),
            ),
          )
        else
          InfoRow(label: 'Size', value: '${FileUtils.formatBytes(item.size, 2)} (${item.size} bytes)'),
        InfoRow(label: 'Modified', value: FileUtils.formatDate(item.modified)),
        // SFTP / FTP report Unix permissions; tap to edit them on the server
        if (item.mode != 0)
          StatefulBuilder(
            builder: (rowCtx, setRow) {
              final current = _item(item.path) ?? item;
              final editable = provider.remoteSupportsPermissions(item.path);
              return InfoRow(
                label: 'Permissions',
                value: FileItemModel.modeWithOctal(current.mode, isDirectory: current.isDirectory),
                trailing: editable ? const InfoEditIcon() : null,
                onTap: !editable
                    ? null
                    : () async {
                        final mode = await PermissionsDialog.editRemote(
                          rowCtx,
                          name: current.name,
                          mode: current.mode,
                          isDirectory: current.isDirectory,
                          apply: (m) => provider.remoteChmod(current.path, m),
                        );
                        if (mode != null) setRow(() {});
                      },
              );
            },
          ),
      ]);
    } else {
      final files = items.where((e) => !e.isDirectory);
      final folders = items.length - files.length;
      final total = files.fold<int>(0, (a, b) => a + b.size);
      rows.addAll([
        InfoRow(label: 'Items Selected', value: '${items.length}'),
        InfoRow(label: 'Files / Folders', value: '${files.length} / $folders'),
        InfoRow(label: 'Size of Files', value: FileUtils.formatBytes(total, 2)),
        if (items.isNotEmpty) InfoRow(label: 'Location', value: RemotePaths.display(p.dirname(items.first.path))),
      ]);
    }
    if (conn != null) {
      rows.add(InfoRow(label: 'Connection', value: conn.displayName));
    }

    // Same look as the local Info window (selection_action_bar.dart)
    final theme = Theme.of(context);
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.info_outline, color: theme.colorScheme.primary, size: 28),
          const SizedBox(width: 12),
          const Text('Info', style: TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: rows),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
