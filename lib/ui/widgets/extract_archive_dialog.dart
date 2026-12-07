import 'package:flutter/material.dart';

import '../../services/native_archive_service.dart';
import 'dialog_header.dart';

class ExtractArchiveResult {
  final String destinationDir;
  final String? password;

  ExtractArchiveResult({required this.destinationDir, this.password});
}

class ExtractArchiveDialog extends StatefulWidget {
  final String archiveName;
  final String defaultDestDir;

  const ExtractArchiveDialog({
    super.key,
    required this.archiveName,
    required this.defaultDestDir,
  });

  static Future<ExtractArchiveResult?> show(BuildContext context, {required String archiveName, required String defaultDestDir}) {
    return showDialog<ExtractArchiveResult>(
      context: context,
      builder: (_) => ExtractArchiveDialog(archiveName: archiveName, defaultDestDir: defaultDestDir),
    );
  }

  @override
  State<ExtractArchiveDialog> createState() => _ExtractArchiveDialogState();
}

class _ExtractArchiveDialogState extends State<ExtractArchiveDialog> {
  late TextEditingController _destController;
  late TextEditingController _passwordController;
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    _destController = TextEditingController(text: widget.defaultDestDir);
    _passwordController = TextEditingController();
  }

  @override
  void dispose() {
    _destController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: theme.colorScheme.surface,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DialogHeader(title: 'Extract Archive', subtitle: widget.archiveName),
              const SizedBox(height: 24),

              // Destination
              TextField(
                controller: _destController,
                decoration: InputDecoration(
                  labelText: 'Extract to Folder',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  prefixIcon: const Icon(Icons.folder_open),
                ),
              ),
              const SizedBox(height: 16),

              // Password (RAR / 7z: libarchive can't decrypt, so no field)
              if (!NativeArchiveService.handles(widget.archiveName)) TextField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: 'Password (if encrypted)',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(_obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),

              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: () {
                      final dest = _destController.text.trim();
                      if (dest.isEmpty) return;

                      Navigator.pop(
                        context,
                        ExtractArchiveResult(
                          destinationDir: dest,
                          password: _passwordController.text.isNotEmpty ? _passwordController.text : null,
                        ),
                      );
                    },
                    child: const Text('Extract'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
