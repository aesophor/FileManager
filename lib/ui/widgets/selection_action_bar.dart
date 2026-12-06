import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../../providers/file_manager_provider.dart';
import '../../services/pin_service.dart';
import 'file_action_dialogs.dart';
import 'create_archive_dialog.dart';
import 'file_operation_progress_dialog.dart';
import 'batch_rename_dialog.dart';
import 'info_dialog.dart';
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
                  content: FileActionDialogs.deleteMessage(provider.selectedPaths),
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
              label: 'Info',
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
                  // Hidden: it ended in the background, maybe much later; what is
                  // selected by then isn't this paste's
                  if (!await provider.pasteFile(context)) return;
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

    InfoDialog.show(context, selectedPaths);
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
