import 'dart:io';
import 'package:flutter/material.dart';
import '../../models/file_item_model.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../../services/remote/remote_paths.dart';
import 'remote_info_dialog.dart';
import '../../providers/file_manager_provider.dart';
import '../../core/utils.dart';
import '../../services/pin_service.dart';
import 'file_action_dialogs.dart';
import 'create_archive_dialog.dart';
import 'file_operation_progress_dialog.dart';
import 'package:share_plus/share_plus.dart';
import 'batch_rename_dialog.dart';
import '../../services/folder_share_service.dart';

class SelectionActionBar extends StatelessWidget {
  final FileManagerProvider provider;

  const SelectionActionBar({super.key, required this.provider});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedCount = provider.selectedPaths.length;
    final hasClipboard = provider.hasClipboard;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.08),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _ActionButton(
              icon: Icons.content_copy,
              label: 'Copy',
              hideLabel: provider.hideActionText,
              onTap: () {
                provider.copySelected();
                // ScaffoldMessenger.of(context).showSnackBar(
                //   SnackBar(content: Text('Copied $selectedCount item(s)')),
                // );
              },
            ),
            _ActionButton(
              icon: Icons.content_cut,
              label: 'Cut',
              hideLabel: provider.hideActionText,
              onTap: () {
                provider.cutSelected();
                // ScaffoldMessenger.of(context).showSnackBar(
                //   SnackBar(content: Text('Cut $selectedCount item(s)')),
                // );
              },
            ),
            _ActionButton(
              icon: Icons.delete_outline,
              label: 'Delete',
              color: Colors.redAccent,
              hideLabel: provider.hideActionText,
              onTap: () async {
                final confirm = await FileActionDialogs.showConfirmDialog(
                  context,
                  title: 'Delete Selected',
                  content: 'Are you sure you want to delete $selectedCount item(s)? This cannot be undone.',
                );
                if (confirm) {
                  await provider.deleteSelected();
                }
              },
            ),
            _ActionButton(
              icon: Icons.edit_outlined,
              label: 'Rename',
              hideLabel: provider.hideActionText,
              onTap: () async {
                if (selectedCount == 1) {
                  final path = provider.selectedPaths.first;
                  final currentName = p.basename(path);
                  final newName = await FileActionDialogs.showTextInputDialog(
                    context,
                    title: 'Rename',
                    hint: 'Enter new name',
                    initialValue: currentName,
                    actionText: 'Rename',
                  );
                  if (newName != null && newName.isNotEmpty) {
                    await provider.renameFile(path, newName);
                    provider.clearSelection();
                  }
                } else if (selectedCount > 1) {
                  await BatchRenameDialog.show(context, provider);
                }
              },
            ),
            _ActionButton(
              icon: Icons.info_outline,
              label: 'Properties',
              hideLabel: provider.hideActionText,
              onTap: () => _showPropertiesModal(context, provider),
            ),
            PopupMenuButton<String>(
              icon: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.more_vert, size: 24),
                  if (!provider.hideActionText) ...[
                    const SizedBox(height: 4),
                    const Text('More', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500)),
                  ],
                ],
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              position: PopupMenuPosition.under,
              elevation: 8,
              onSelected: (action) async {
                if (action == 'archive') {
                  final res = await CreateArchiveDialog.show(
                    context,
                    initialName: p.basename(provider.currentPath).isEmpty ? 'archive' : p.basename(provider.currentPath),
                    isMultiSelection: selectedCount > 1,
                  );
                  if (res != null) {
                    await provider.createArchive(
                      archiveName: res.archiveName,
                      format: res.format,
                      compressionLevel: res.compressionLevel,
                      password: res.password,
                      splitSizeMB: res.splitSizeMB,
                      deleteSource: res.deleteSource,
                      separateArchives: res.separateArchives,
                      targetPaths: provider.selectedPaths.toList(),
                      context: context,
                    );
                  }
                } else if (action == 'paste') {
                  FileOperationProgressDialog.show(context, provider);
                  await provider.pasteFile(context);
                  provider.clearSelection();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Pasted items successfully')),
                    );
                  }
                } else if (action == 'select_all') {
                  provider.selectAll();
                } else if (action == 'share') {
                  final selectedPaths = provider.selectedPaths.toList();
                  await FolderShareService.sharePaths(context, selectedPaths);
                } else if (action == 'pin_to_top') {
                  final selected = provider.selectedPaths.toList();
                  final allPinned = selected.every((p) => PinService.isPinned(p));
                  for (final path in selected) {
                    if (allPinned) {
                      await PinService.unpin(path);
                    } else {
                      await PinService.pin(path);
                    }
                  }
                  provider.refreshDirectoryView();
                  provider.clearSelection();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(allPinned ? 'Unpinned selected item(s)' : 'Pinned selected item(s) to top'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                }
              },
              itemBuilder: (context) {
                final selected = provider.selectedPaths.toList();
                final allPinned = selected.isNotEmpty && selected.every((p) => PinService.isPinned(p));
                return [
                        const PopupMenuItem(
                    value: 'archive',
                    child: Row(
                      children: [
                        Icon(Icons.folder_zip_outlined, size: 20),
                        SizedBox(width: 12),
                        Text('Archive', style: TextStyle(fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ),
                  if (hasClipboard)
                    const PopupMenuItem(
                      value: 'paste',
                      child: Row(
                        children: [
                          Icon(Icons.content_paste, size: 20),
                          SizedBox(width: 12),
                          Text('Paste Here', style: TextStyle(fontWeight: FontWeight.w500)),
                        ],
                      ),
                    ),
                        const PopupMenuItem(
                    value: 'share',
                    child: Row(
                      children: [
                        Icon(Icons.share_outlined, size: 20),
                        SizedBox(width: 12),
                        Text('Share', style: TextStyle(fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'select_all',
                    child: Row(
                      children: [
                        Icon(Icons.check_box_outlined, size: 20),
                        SizedBox(width: 12),
                        Text('Select All', style: TextStyle(fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'pin_to_top',
                    child: Row(
                      children: [
                        Icon(
                          allPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                          size: 20,
                          color: allPinned ? Colors.orange : null,
                        ),
                        const SizedBox(width: 12),
                        Text(allPinned ? 'Unpin from Top' : 'Pin to Top', style: const TextStyle(fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ),
                ];
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showPropertiesModal(BuildContext context, FileManagerProvider provider) {
    final selectedPaths = provider.selectedPaths.toList();
    if (selectedPaths.isEmpty) return;

    showDialog(
      context: context,
      builder: (context) => selectedPaths.any(RemotePaths.isRemote)
          ? RemoteInfoDialog(paths: selectedPaths, provider: provider)
          : PropertiesModalDialog(selectedPaths: selectedPaths, provider: provider),
    );
  }
}

class PropertiesModalDialog extends StatefulWidget {
  final List<String> selectedPaths;
  final FileManagerProvider provider;

  const PropertiesModalDialog({super.key, required this.selectedPaths, required this.provider});

  @override
  State<PropertiesModalDialog> createState() => PropertiesModalDialogState();
}

class PropertiesModalDialogState extends State<PropertiesModalDialog> {
  bool _isLoading = true;
  int _totalBytes = 0;
  int _folderCount = 0;
  int _fileCount = 0;
  DateTime? _lastModified;
  String _permissions = '';
  String _mimeType = '';

  @override
  void initState() {
    super.initState();
    _calculateProperties();
  }

  /// Counts sizes in the background: basic info shows right away, and the size /
  /// contents rows update as the scan goes (folder trees can take a while).
  bool _calculating = true;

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
          _permissions = FileItemModel.modeWithOctal(stat.mode, isDirectory: type == FileSystemEntityType.directory);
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

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.info_outline, color: theme.colorScheme.primary, size: 28),
          const SizedBox(width: 12),
          const Text('Properties', style: TextStyle(fontWeight: FontWeight.bold)),
          if (_calculating && !_isLoading) ...[
            const Spacer(),
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          ],
        ],
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      content: _isLoading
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isSingle) ...[
                    _CopyablePropertyRow(label: 'Name', value: nameDisplay),
                    _CopyablePropertyRow(label: 'Path', value: widget.selectedPaths.first),
                    _CopyablePropertyRow(
                      label: 'Size',
                      value: _sizeText,
                    ),
                    if (_mimeType == 'Folder / Directory')
                      _CopyablePropertyRow(
                        label: 'Contains',
                        value: '${_folderCount > 0 ? _folderCount - 1 : 0} subfolder(s), $_fileCount file(s)${_calculating ? ', counting…' : ''}',
                      ),
                    if (_lastModified != null)
                      _CopyablePropertyRow(label: 'Modified', value: FileUtils.formatDate(_lastModified!)),
                    if (_mimeType.isNotEmpty) _CopyablePropertyRow(label: 'Type', value: _mimeType),
                    if (_permissions.isNotEmpty) _CopyablePropertyRow(label: 'Permissions', value: _permissions),
                  ] else ...[
                    _CopyablePropertyRow(
                      label: 'Items Selected',
                      value: '$count items ($_folderCount folder(s), $_fileCount file(s))',
                    ),
                    _CopyablePropertyRow(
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
              ),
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

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final bool hideLabel;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.hideLabel = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final displayColor = color ?? theme.colorScheme.onSurface;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: displayColor, size: 24),
            if (!hideLabel) ...[
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: displayColor,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CopyablePropertyRow extends StatelessWidget {
  final String label;
  final String value;

  const _CopyablePropertyRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    if (value.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: InkWell(
        onTap: () {
          Clipboard.setData(ClipboardData(text: value));
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Copied $label to clipboard'), duration: const Duration(seconds: 1)),
          );
        },
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6.0, horizontal: 8.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Text(
                  label,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: theme.colorScheme.primary),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 7,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        value,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                        softWrap: true,
                      ),
                    ),
                    // Keep long values (paths) off the copy icon
                    const SizedBox(width: 12),
                    Icon(Icons.content_copy, size: 14, color: theme.colorScheme.onSurface.withOpacity(0.4)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
