import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/utils.dart';
import '../../models/file_item_model.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/remote/remote_paths.dart';
import 'info_row.dart';
import 'permissions_dialog.dart';
import 'remote_info_dialog.dart';

/// Opens Info for [paths]: network items read from the folder listing, phone
/// files from the file system. Both share [InfoFrame], so they look the same.
class InfoDialog {
  static Future<void> show(BuildContext context, List<String> paths, {List<Widget> extraRows = const []}) {
    final provider = context.read<FileManagerProvider>();
    return showDialog(
      context: context,
      builder: (_) => paths.any(RemotePaths.isRemote)
          ? RemoteInfoDialog(paths: paths, provider: provider)
          : LocalInfoDialog(selectedPaths: paths, provider: provider, extraRows: extraRows),
    );
  }
}

/// The Info window itself: title (with a spinner while [busy]), the rows,
/// and Done.
class InfoFrame extends StatelessWidget {
  final List<Widget> children;
  final bool busy;
  final bool loading;

  const InfoFrame({super.key, required this.children, this.busy = false, this.loading = false});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Text('Info', style: TextStyle(fontWeight: FontWeight.bold)),
          if (busy) ...[
            const Spacer(),
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          ],
        ],
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      content: loading
          ? const Padding(
              padding: EdgeInsets.all(32.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Calculating sizes...', style: TextStyle(color: Colors.grey)),
                ],
              ),
            )
          : SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: children),
            ),
      actions: [
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}

/// Info for files on the phone: reads the file system (sizes and contents are
/// counted in the background). Open it with [InfoDialog.show].
class LocalInfoDialog extends StatefulWidget {
  final List<String> selectedPaths;
  final FileManagerProvider provider;

  /// Extra rows for a single item (e.g. a photo's dimensions)
  final List<Widget> extraRows;

  const LocalInfoDialog({super.key, required this.selectedPaths, required this.provider, this.extraRows = const []});

  @override
  State<LocalInfoDialog> createState() => _LocalInfoDialogState();
}

class _LocalInfoDialogState extends State<LocalInfoDialog> {
  bool _isLoading = true;
  int _totalBytes = 0;
  int _folderCount = 0;
  int _fileCount = 0;
  DateTime? _lastModified;
  String _permissions = '';
  int _mode = 0;
  bool _isDir = false;
  String _mimeType = '';

  @override
  void initState() {
    super.initState();
    _calculateProperties();
  }

  /// Counts sizes in the background: basic info shows right away, and the size /
  /// contents rows update as the scan goes (folder trees can take a while).
  bool _calculating = true;

  Future<void> _editPermissions() async {
    final path = widget.selectedPaths.first;
    final mode = await PermissionsDialog.editAndApply(
      context,
      path: path,
      mode: _mode,
      isDirectory: _isDir,
      useRoot: widget.provider.useRootMode,
    );
    if (mode == null || !mounted) return;
    setState(() {
      _mode = mode;
      _permissions = FileItemModel.modeWithOctal(mode, isDirectory: _isDir);
    });
    // The folder view's permission text reads the cached stat
    widget.provider.updateFileInList(path);
  }

  Future<void> _calculateProperties() async {
    final currentFilesMap = {for (var f in widget.provider.currentFiles) f.path: f};
    final isSingle = widget.selectedPaths.length == 1;

    // Static info first (no scanning needed)
    if (isSingle) {
      final pStr = widget.selectedPaths.first;
      try {
        final type = FileSystemEntity.typeSync(pStr);
        final stat = FileStat.statSync(pStr);
        if (type != FileSystemEntityType.notFound) {
          _lastModified = stat.modified;
          _mode = stat.mode;
          _isDir = type == FileSystemEntityType.directory;
          _permissions = FileItemModel.modeWithOctal(stat.mode, isDirectory: _isDir);
        }
        if (type == FileSystemEntityType.directory || (currentFilesMap[pStr]?.isDirectory ?? false)) {
          _mimeType = 'Folder / Directory';
        } else {
          final ext = pStr.contains('.') ? pStr.substring(pStr.lastIndexOf('.')).toLowerCase() : '';
          _mimeType = ext.isNotEmpty ? 'File ($ext)' : 'File';
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _isLoading = false);

    final sw = Stopwatch()..start();
    void tick() {
      // Throttled progress update
      if (sw.elapsedMilliseconds >= 200) {
        sw.reset();
        if (mounted) setState(() {});
      }
    }

    void addFallback(String path) {
      final item = currentFilesMap[path];
      if (item == null) return;
      if (item.isDirectory) {
        _folderCount++;
      } else {
        _fileCount++;
        _totalBytes += item.size;
      }
    }

    for (final path in widget.selectedPaths) {
      if (!mounted) return;
      try {
        final type = FileSystemEntity.typeSync(path);
        if (type == FileSystemEntityType.directory) {
          _folderCount++;
          try {
            await for (final entity in Directory(path).list(recursive: true, followLinks: false)) {
              if (!mounted) return; // dialog closed: stop scanning
              if (entity is File) {
                _fileCount++;
                try {
                  _totalBytes += await entity.length();
                } catch (_) {}
              } else if (entity is Directory) {
                _folderCount++;
              }
              tick();
            }
          } catch (_) {}
        } else if (type == FileSystemEntityType.file) {
          _fileCount++;
          _totalBytes += File(path).lengthSync();
        } else {
          addFallback(path); // restricted (root / Shizuku) paths
        }
      } catch (_) {
        addFallback(path);
      }
    }

    if (mounted) setState(() => _calculating = false);
  }

  String get _sizeText {
    final text = '${FileUtils.formatBytes(_totalBytes, 2)} ($_totalBytes bytes)';
    return _calculating ? '$text, counting…' : text;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = widget.selectedPaths.length;
    final isSingle = count == 1;
    final nameDisplay = isSingle ? p.basename(widget.selectedPaths.first) : '$count items selected';

    return InfoFrame(
      busy: _calculating && !_isLoading,
      loading: _isLoading,
      children: [
        if (isSingle) ...[
          InfoRow(label: 'Name', value: nameDisplay, copyable: true),
          InfoRow(label: 'Path', value: widget.selectedPaths.first, copyable: true),
          InfoRow(
            label: 'Size',
            value: _sizeText,
          ),
          if (_mimeType == 'Folder / Directory')
            InfoRow(
              label: 'Contains',
              value: '${_folderCount > 0 ? _folderCount - 1 : 0} subfolder(s), $_fileCount file(s)${_calculating ? ', counting…' : ''}',
            ),
          if (_lastModified != null)
            InfoRow(label: 'Modified', value: FileUtils.formatDate(_lastModified!)),
          if (_mimeType.isNotEmpty) InfoRow(label: 'Type', value: _mimeType),
          ...widget.extraRows,
          if (_permissions.isNotEmpty)
            InfoRow(
              label: 'Permissions',
              value: _permissions,
              trailing: const InfoEditIcon(),
              onTap: _editPermissions,
            ),
        ] else ...[
          InfoRow(
            label: 'Items Selected',
            value: '$count items ($_folderCount folder(s), $_fileCount file(s))',
          ),
          InfoRow(
            label: 'Total Size',
            value: _sizeText,
          ),
          const SizedBox(height: 12),
          const Text('Selected Paths:', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceVariant.withOpacity(0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: widget.selectedPaths
                      .map((path) => Padding(
                            padding: const EdgeInsets.only(bottom: 6.0),
                            child: SelectableText(
                              p.basename(path),
                              style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
                            ),
                          ))
                      .toList(),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
