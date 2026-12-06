import 'dart:ui';
import 'package:flutter/material.dart';
import 'progress_panel.dart';
import '../../services/background_archive_service.dart';

class BackgroundOperationProgressDialog extends StatelessWidget {
  final BackgroundArchiveService service;

  const BackgroundOperationProgressDialog({
    super.key,
    required this.service,
  });

  static Future<void> show(BuildContext context, BackgroundArchiveService service) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withOpacity(0.4),
      builder: (context) => PopScope(
        canPop: false,
        // Back cancels, like the Cancel button
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) service.cancelOperation();
        },
        child: BackgroundOperationProgressDialog(service: service),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
      child: Center(
        child: ValueListenableBuilder<BackgroundOperation?>(
          valueListenable: service.activeOperation,
          builder: (context, operation, child) {
            if (operation == null) {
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

            final percent = operation.progress.clamp(0.0, 1.0);

            return ProgressPanel(
              icon: operation.isCompression ? Icons.folder_zip_outlined : Icons.archive_outlined,
              title: '${operation.isCompression ? 'Compressing' : 'Extracting'} ${operation.archiveName}',
              subtitle: operation.currentFile.isEmpty ? 'Preparing...' : operation.currentFile,
              percent: percent,
              detail: '',
              onCancel: service.cancelOperation,
              actionLabel: 'Run in background',
              onAction: () {
                service.runInBackground();
                if (Navigator.canPop(context)) Navigator.pop(context);
              },
            );
          },
        ),
      ),
    );
  }
}
