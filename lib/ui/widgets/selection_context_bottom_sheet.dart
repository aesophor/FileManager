import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../../services/remote/remote_paths.dart';
import 'remote_info_dialog.dart';
import '../../providers/file_manager_provider.dart';
import 'selection_action_bar.dart'; // To access PropertiesModalDialog
import 'file_action_dialogs.dart';
import 'create_archive_dialog.dart';
import 'package:share_plus/share_plus.dart';
import 'batch_rename_dialog.dart';
import '../../services/folder_share_service.dart';

class SelectionContextBottomSheet extends StatelessWidget {
  final FileManagerProvider provider;
  final String targetPath; // The path of the specific item that was long pressed

  const SelectionContextBottomSheet({
    super.key,
    required this.provider,
    required this.targetPath,
  });

  static Future<void> show(BuildContext context, FileManagerProvider provider, String targetPath) {
    try {
      HapticFeedback.mediumImpact();
    } catch (_) {}

    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => SelectionContextBottomSheet(
        provider: provider,
        targetPath: targetPath,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedCount = provider.selectedPaths.length;
    final isSingle = selectedCount == 1;
    final displayTitle = isSingle ? p.basename(targetPath) : '$selectedCount items selected';
    final isFolder = Directory(targetPath).existsSync() || 
        provider.currentFiles.firstWhere((e) => e.path == targetPath, orElse: () => provider.currentFiles.first).isDirectory;

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 24,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(top: 12, bottom: 8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            
            GestureDetector(
              onLongPress: (isSingle && !isFolder)
                  ? () {
                      try {
                        HapticFeedback.mediumImpact();
                      } catch (_) {}
                      // The sheet's context is gone once it closes; network files are
                      // downloaded first, so open with the navigator's context.
                      final navContext = Navigator.of(context).context;
                      Navigator.pop(context);
                      provider.openFile(navContext, targetPath, forceOpenWith: true);
                    }
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Icon(
                        !isSingle 
                            ? Icons.check_box_outlined 
                            : isFolder 
                                ? Icons.folder 
                                : Icons.description_outlined,
                        color: theme.colorScheme.primary,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayTitle,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (isSingle)
                            Text(
                              isFolder ? 'Folder' : 'File (Long press to Open with)',
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurface.withOpacity(0.5),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.cancel_outlined, size: 24),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            
            _buildMenuItem(
              context: context,
              icon: Icons.content_copy,
              label: 'Copy Selected',
              onTap: () {
                Navigator.pop(context);
                provider.copySelected();
                // ScaffoldMessenger.of(context).showSnackBar(
                //   SnackBar(content: Text('Copied $selectedCount item(s)')),
                // );
              },
            ),
            _buildMenuItem(
              context: context,
              icon: Icons.content_cut,
              label: 'Cut Selected',
              onTap: () {
                Navigator.pop(context);
                provider.cutSelected();
                // ScaffoldMessenger.of(context).showSnackBar(
                //   SnackBar(content: Text('Cut $selectedCount item(s)')),
                // );
              },
            ),
            if (isSingle)
              _buildMenuItem(
                context: context,
                icon: Icons.edit_outlined,
                label: 'Rename',
                onTap: () async {
                  Navigator.pop(context);
                  final currentName = p.basename(targetPath);
                  final newName = await FileActionDialogs.showTextInputDialog(
                    context,
                    title: 'Rename',
                    hint: 'Enter new name',
                    initialValue: currentName,
                    actionText: 'Rename',
                  );
                  if (newName != null && newName.isNotEmpty) {
                    await provider.renameFile(targetPath, newName);
                    provider.clearSelection();
                  }
                },
              )
            else
              _buildMenuItem(
                context: context,
                icon: Icons.edit_outlined,
                label: 'Rename',
                onTap: () async {
                  Navigator.pop(context);
                  await BatchRenameDialog.show(context, provider);
                },
              ),
            if (isSingle && !isFolder)
              _buildMenuItem(
                context: context,
                icon: Icons.visibility_outlined,
                label: 'Open with...',
                onTap: () {
                  final navContext = Navigator.of(context).context;
                  Navigator.pop(context);
                  provider.openFile(navContext, targetPath, forceOpenWith: true);
                },
              ),
            _buildMenuItem(
              context: context,
              icon: Icons.folder_zip_outlined,
              label: 'Archive (Compress)',
              onTap: () async {
                // The sheet's context is gone after it closes: use the navigator's
                final navContext = Navigator.of(context).context;
                final targets = provider.selectedPaths.toList();
                Navigator.pop(context);
                final res = await CreateArchiveDialog.show(
                  navContext,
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
                    targetPaths: targets,
                    context: navContext,
                  );
                  provider.clearSelection();
                }
              },
            ),
            _buildMenuItem(
              context: context,
              icon: Icons.share_outlined,
              label: 'Share',
              onTap: () async {
                final navContext = Navigator.of(context).context;
                Navigator.pop(context);
                final selectedPaths = provider.selectedPaths.toList();
                await FolderShareService.sharePaths(navContext, selectedPaths);
              },
            ),
            _buildMenuItem(
              context: context,
              icon: Icons.info_outline,
              label: 'Properties & Info',
              onTap: () {
                final navContext = Navigator.of(context).context;
                Navigator.pop(context);
                showDialog(
                  context: navContext,
                  builder: (context) => provider.selectedPaths.any(RemotePaths.isRemote)
                      ? RemoteInfoDialog(paths: provider.selectedPaths.toList(), provider: provider)
                      : PropertiesModalDialog(
                    selectedPaths: provider.selectedPaths.toList(),
                    provider: provider,
                  ),
                );
              },
            ),
            const Divider(height: 1),
            _buildMenuItem(
              context: context,
              icon: Icons.delete_outline,
              label: 'Delete Selected',
              color: Colors.redAccent,
              onTap: () async {
                Navigator.pop(context);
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
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuItem({
    required BuildContext context,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color? color,
  }) {
    final theme = Theme.of(context);
    final displayColor = color ?? theme.colorScheme.onSurface;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Icon(icon, color: displayColor.withOpacity(0.8), size: 22),
            const SizedBox(width: 16),
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: displayColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
