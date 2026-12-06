import 'dart:ui';
import 'package:flutter/material.dart';
import '../../providers/file_manager_provider.dart';
import '../../core/utils.dart';
import 'progress_panel.dart';

class FileOperationProgressDialog extends StatelessWidget {
  final FileManagerProvider provider;

  const FileOperationProgressDialog({
    super.key,
    required this.provider,
  });

  static Future<void> show(BuildContext context, FileManagerProvider provider) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withOpacity(0.4),
      builder: (context) => PopScope(
        canPop: false, // Prevent dismissing with back button
        child: FileOperationProgressDialog(provider: provider),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
      child: Center(
        child: ValueListenableBuilder<FileOperationProgress?>(
          valueListenable: provider.progressNotifier,
          builder: (context, progress, child) {
            if (progress == null) {
              // If progress is null, the operation is done or not started yet.
              // We automatically pop the dialog in a post-frame callback.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                // Only while this dialog is the top route: it rebuilds during its exit
                // animation, and a second pop would close whatever opened next.
                if (!context.mounted) return;
                final route = ModalRoute.of(context);
                if (route != null && route.isCurrent) {
                  Navigator.pop(context);
                }
              });
              return const SizedBox.shrink();
            }

            final percent = progress.percentage.clamp(0.0, 1.0);
            final speedText = '${progress.speedMBs.toStringAsFixed(1)} MB/s';
            final processedSize = FileUtils.formatBytes(progress.bytesProcessed, 2);
            final totalSize = FileUtils.formatBytes(progress.totalBytes, 2);

            final n = progress.totalFiles;
            final verb = provider.isMoveOperation ? 'Moving' : 'Copying';
            final detail = [
              '$processedSize of $totalSize',
              if (progress.speedMBs > 0) speedText,
              ProgressPanel.eta(progress.eta),
            ].where((e) => e.isNotEmpty).join(' · ');
            return ProgressPanel(
              title: '$verb $n item${n == 1 ? '' : 's'}',
              subtitle: n > 1
                  ? '${progress.currentFileIndex} of $n · ${progress.currentFileName}'
                  : progress.currentFileName,
              percent: percent,
              detail: detail,
              onCancel: provider.cancelOperation,
              // Upload to a network folder: keeps going, shown in the upload queue
              actionLabel: provider.canHideOperation ? 'Hide' : null,
              onAction: provider.canHideOperation ? provider.hideOperation : null,
            );
          },
        ),
      ),
    );
  }
}
