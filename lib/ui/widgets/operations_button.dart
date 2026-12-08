import 'package:flutter/material.dart';

import '../../providers/file_manager_provider.dart';
import '../../services/operations_tracker.dart';
import 'context_menu.dart';

/// Folder view toolbar: copies, moves, compressions, extractions and uploads
/// in progress (or waiting) that involve this folder's storage. Tap for a
/// dropdown with each one's progress; finished ones drop off it. Tapping a
/// hidden one brings back its full-screen progress.
class OperationsButton extends StatelessWidget {
  final FileManagerProvider provider;
  const OperationsButton({super.key, required this.provider});

  @override
  Widget build(BuildContext context) {
    final tracker = OperationsTracker.instance;
    final storage = provider.storageKeyFor(provider.currentPath);
    return ValueListenableBuilder<List<OngoingOperation>>(
      valueListenable: tracker.operations,
      builder: (context, all, _) {
        final mine = tracker.forStorage(all, storage);
        return IconButton(
          tooltip: 'Operations',
          icon: Badge(
            isLabelVisible: mine.isNotEmpty,
            label: Text('${mine.length}'),
            child: const Icon(Icons.swap_vert_rounded),
          ),
          onPressed: () => _open(context, storage),
        );
      },
    );
  }

  void _open(BuildContext context, String storage) {
    final tracker = OperationsTracker.instance;
    final button = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final origin = button.localToGlobal(Offset(0, button.size.height), ancestor: overlay);

    // Tap a hidden one: back to its full-screen progress
    void onTap(BuildContext menuContext, OngoingOperation op) {
      if (op.canOpen?.call() != true) return;
      Navigator.pop(menuContext);
      if (context.mounted) op.open?.call(context);
    }

    showMenu<void>(
      context: context,
      // At the right edge of the screen (left > right: the menu is right-aligned)
      position: RelativeRect.fromLTRB(overlay.size.width - 8, origin.dy, 8, 0),
      shape: ContextMenu.shape,
      elevation: ContextMenu.elevation,
      constraints: const BoxConstraints(minWidth: 260, maxWidth: 320),
      items: [
        PopupMenuItem<void>(
          enabled: false,
          padding: EdgeInsets.zero,
          child: ValueListenableBuilder<List<OngoingOperation>>(
            valueListenable: tracker.operations,
            builder: (menuContext, all, _) => _List(
              ops: tracker.forStorage(all, storage),
              onTap: (op) => onTap(menuContext, op),
            ),
          ),
        ),
      ],
    );
  }
}

class _List extends StatelessWidget {
  final List<OngoingOperation> ops;
  final void Function(OngoingOperation) onTap;
  const _List({required this.ops, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    if (ops.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(Icons.done_all_rounded, size: 20, color: muted),
            const SizedBox(width: 12),
            Text('No operations in progress', style: TextStyle(color: muted)),
          ],
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 360),
      // (Not a ListView: the menu sizes itself by its content's intrinsic width)
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final op in ops)
              _Row(key: ValueKey(op.id), op: op, onTap: op.open != null ? () => onTap(op) : null),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final OngoingOperation op;
  final VoidCallback? onTap;
  const _Row({super.key, required this.op, this.onTap});

  static const _icons = {
    OperationKind.copy: Icons.content_copy_rounded,
    OperationKind.move: Icons.drive_file_move_outline,
    OperationKind.compress: Icons.archive_outlined,
    OperationKind.extract: Icons.unarchive_outlined,
    OperationKind.upload: Icons.cloud_upload_outlined,
  };

  static const _verbs = {
    OperationKind.copy: 'Copying to',
    OperationKind.move: 'Moving to',
    OperationKind.compress: 'Compressing in',
    OperationKind.extract: 'Extracting to',
    OperationKind.upload: 'Uploading changes to',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: ValueListenableBuilder<bool>(
          valueListenable: op.started,
          builder: (context, started, _) => ValueListenableBuilder<double?>(
            valueListenable: op.progress,
            builder: (context, progress, _) {
              final status = !started
                  ? 'Waiting'
                  : progress == null
                      ? 'Working'
                      : '${(progress * 100).round()}%';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(_icons[op.kind], size: 16, color: muted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          op.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(status, style: TextStyle(fontSize: 12, color: muted)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_verbs[op.kind]} ${op.destination}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      minHeight: 4,
                      // Empty while waiting; moving when there's no figure
                      value: started ? progress : 0,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
