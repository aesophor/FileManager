import '../../services/remote/google_drive_client.dart';
import 'package:flutter/material.dart';
import '../../services/preferences_service.dart';

/// Lists the apps chosen with "Always" in File Manager's Open with chooser,
/// one per file extension, and lets the user clear them.
class DefaultAppsSheet extends StatefulWidget {
  const DefaultAppsSheet({super.key});

  static Future<void> show(BuildContext context) async {
    // Also drop the legacy records from the old in-app built-in/external sheet
    await PreferencesService.clearAllDefaultOpenActions();
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => const DefaultAppsSheet(),
    );
  }

  @override
  State<DefaultAppsSheet> createState() => _DefaultAppsSheetState();
}

class _DefaultAppsSheetState extends State<DefaultAppsSheet> {
  Map<String, String> _defaults = PreferencesService.getAllDefaultApps();

  String _label(String value) {
    if (value == 'builtin') return 'Built-in Viewer';
    if (value == 'export') return 'Export';
    if (value == 'editor') return 'Built-in Text Editor';
    final parts = value.split('|');
    return parts.length > 2 ? parts[2] : value;
  }

  Future<void> _clear(String ext) async {
    await PreferencesService.clearDefaultApp(ext);
    if (mounted) setState(() => _defaults = PreferencesService.getAllDefaultApps());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = _defaults.entries.toList()..sort((a, b) => a.key.compareTo(b.key));

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurface.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text('Default Apps', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 8),
              if (entries.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Text(
                      'No default apps set',
                      style: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.6)),
                    ),
                  ),
                )
              else
                for (final e in entries)
                  ListTile(
                    leading: Icon(Icons.insert_drive_file_outlined, color: theme.colorScheme.primary),
                    // (A Google Docs file's choice: "gdrive-gdoc")
                    title: Text(e.key.startsWith('gdrive-')
                        ? '${GoogleDriveClient.typeNameFor('.${e.key.substring(7)}') ?? 'Google Drive'} (.${e.key.substring(7)})'
                        : '.${e.key}'),
                    subtitle: Text(_label(e.value)),
                    trailing: TextButton(
                      onPressed: () => _clear(e.key),
                      child: const Text('Clear'),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
