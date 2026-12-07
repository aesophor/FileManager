import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:path/path.dart' as p;
import '../../providers/file_manager_provider.dart';
import '../../services/archive_service.dart';
import 'create_archive_dialog.dart';
import 'choice_button.dart';
import 'dialog_header.dart';
import 'package:nfile/services/archive_names.dart';

class DragDropActionDialog extends StatefulWidget {
  final List<String> sourcePaths;
  final String initialTargetPath;
  final BuildContext parentContext;

  const DragDropActionDialog({
    super.key,
    required this.sourcePaths,
    required this.initialTargetPath,
    required this.parentContext,
  });

  static Future<void> show({
    required BuildContext context,
    required List<String> sourcePaths,
    required String initialTargetPath,
  }) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => DragDropActionDialog(
        sourcePaths: sourcePaths,
        initialTargetPath: initialTargetPath,
        parentContext: context,
      ),
    );
  }

  @override
  State<DragDropActionDialog> createState() => _DragDropActionDialogState();
}

class _DragDropActionDialogState extends State<DragDropActionDialog> {
  String get _dest => widget.initialTargetPath;

  // Already in that folder: nothing to move
  bool get _canMove => !widget.sourcePaths.every((path) => p.dirname(path) == _dest);

  /// The action Confirm runs: 'move', 'copy' or 'archive'
  late String _action = _canMove ? 'move' : 'copy';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final provider = context.watch<FileManagerProvider>();
    final count = widget.sourcePaths.length;
    final itemName = count == 1 ? p.basename(widget.sourcePaths.first) : '$count items';

    Widget choice(String action, String label, {bool enabled = true}) => Expanded(
          child: ChoiceButton(
            selected: _action == action,
            onTap: enabled ? () => setState(() => _action = action) : null,
            child: Text(label),
          ),
        );

    // Same look as File Already Exists
    return AlertDialog(
      title: DialogHeader(title: 'Drag & Drop', subtitle: itemName),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      content: SizedBox(
        width: MediaQuery.of(context).size.width * 0.9,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'To ${provider.displayLocation(_dest)}',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurface.withOpacity(0.7)),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                choice('move', 'Move', enabled: _canMove),
                const SizedBox(width: 8),
                choice('copy', 'Copy'),
                const SizedBox(width: 8),
                choice('archive', 'Archive'),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _executeAction(provider, _action),
                  child: const Text('Confirm'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _executeAction(FileManagerProvider provider, String action) async {
    Navigator.pop(context);

    final stableContext = widget.parentContext;

    if (action == 'move') {
      for (final path in widget.sourcePaths) {
        if (stableContext.mounted) {
          await provider.moveItem(stableContext, path, _dest, showToast: false);
        }
      }
      provider.clearSelection();
    } else if (action == 'copy') {
      for (final path in widget.sourcePaths) {
        if (stableContext.mounted) {
          await provider.copyItem(stableContext, path, _dest, showToast: false);
        }
      }
      provider.clearSelection();
    } else if (action == 'archive') {
      final isSingle = widget.sourcePaths.length == 1;
      final initialName = isSingle ? archiveBaseName(widget.sourcePaths.first) : 'Archive';
      if (!stableContext.mounted) return;
      final res = await CreateArchiveDialog.show(stableContext,
          initialName: initialName, isMultiSelection: !isSingle, itemCount: widget.sourcePaths.length);

      if (res != null) {
        provider.activeTab.isLoading = true;
        provider.notifyListeners();

        try {
          await ArchiveService.createArchive(
            sourcePaths: widget.sourcePaths,
            destinationDir: _dest,
            archiveName: res.archiveName,
            format: res.format,
            compressionLevel: res.compressionLevel,
            password: res.password,
            splitSizeMB: res.splitSizeMB,
            deleteSource: res.deleteSource,
            separateArchives: res.separateArchives,
          );
          
          if (stableContext.mounted) {
            ScaffoldMessenger.of(stableContext).showSnackBar(
              SnackBar(
                content: Text('Archive "${res.archiveName}.${res.format}" created successfully!'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        } catch (e) {
          debugPrint('Error creating drag-drop archive: $e');
          if (stableContext.mounted) {
            ScaffoldMessenger.of(stableContext).showSnackBar(
              SnackBar(
                content: Text('Failed to create archive: $e', style: const TextStyle(color: Colors.white)),
                backgroundColor: Colors.redAccent,
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }

        provider.clearSelection();
        await provider.loadDirectory(provider.currentPath, showLoading: false);
      }
    }
  }
}
