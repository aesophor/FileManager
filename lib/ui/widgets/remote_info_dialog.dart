import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../../core/utils.dart';
import '../../models/file_item_model.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/remote/remote_paths.dart';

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
        _Row(label: 'Name', value: item.name),
        _Row(label: 'Location', value: RemotePaths.display(p.dirname(item.path))),
        _Row(
          label: 'Type',
          value: item.isDirectory ? 'Folder' : (lookupMimeType(item.name) ?? (p.extension(item.name).isEmpty ? 'File' : p.extension(item.name).substring(1).toUpperCase())),
        ),
        if (item.isDirectory)
          FutureBuilder<int>(
            future: provider.remoteItemCount(item.path),
            builder: (context, snap) => _Row(
              label: 'Contains',
              value: !snap.hasData ? 'Counting...' : (snap.data! < 0 ? 'Unknown' : '${snap.data} item${snap.data == 1 ? '' : 's'}'),
            ),
          )
        else
          _Row(label: 'Size', value: '${FileUtils.formatBytes(item.size, 2)} (${item.size} bytes)'),
        _Row(label: 'Modified', value: FileUtils.formatDate(item.modified)),
      ]);
    } else {
      final files = items.where((e) => !e.isDirectory);
      final folders = items.length - files.length;
      final total = files.fold<int>(0, (a, b) => a + b.size);
      rows.addAll([
        _Row(label: 'Items Selected', value: '${items.length}'),
        _Row(label: 'Files / Folders', value: '${files.length} / $folders'),
        _Row(label: 'Size of Files', value: FileUtils.formatBytes(total, 2)),
        if (items.isNotEmpty) _Row(label: 'Location', value: RemotePaths.display(p.dirname(items.first.path))),
      ]);
    }
    if (conn != null) {
      rows.add(_Row(label: 'Connection', value: conn.displayName));
    }

    return AlertDialog(
      title: Text(items.length == 1 ? 'Info' : 'Properties', style: const TextStyle(fontWeight: FontWeight.bold)),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: rows),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  final String label;
  final String value;

  const _Row({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onLongPress: () {
        Clipboard.setData(ClipboardData(text: value));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Copied $label to clipboard'), duration: const Duration(seconds: 1)),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurface.withOpacity(0.6))),
            const SizedBox(height: 2),
            Text(value, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}
