import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/preferences_service.dart';

/// Lists the apps Android opens each file type with by default ("Always" in the
/// Open with chooser) and lets the user clear them. Android only lets an app clear
/// its own defaults, so for other apps this opens their "Open by default" page.
class DefaultAppsSheet extends StatefulWidget {
  const DefaultAppsSheet({super.key});

  static Future<void> show(BuildContext context) async {
    // Also drop File Manager's own legacy "Always" records (from the old in-app sheet)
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

class _DefaultAppsSheetState extends State<DefaultAppsSheet> with WidgetsBindingObserver {
  static const _channel = MethodChannel('dev.aesophor.filemanager/root_shizuku');

  // One representative MIME type per file type
  static const _types = <(String, String, IconData)>[
    ('image/jpeg', 'Images', Icons.image_outlined),
    ('video/mp4', 'Videos', Icons.movie_outlined),
    ('audio/mpeg', 'Audio', Icons.music_note_outlined),
    ('application/pdf', 'PDF', Icons.picture_as_pdf_outlined),
    ('text/plain', 'Text', Icons.text_snippet_outlined),
    ('application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'Word', Icons.article_outlined),
    ('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'Excel', Icons.table_chart_outlined),
    ('application/vnd.openxmlformats-officedocument.presentationml.presentation', 'PowerPoint', Icons.slideshow_outlined),
    ('application/zip', 'Archives', Icons.folder_zip_outlined),
  ];

  List<Map<String, String>>? _defaults;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the system "Open by default" page: refresh
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('getDefaultViewers', {
        'mimes': _types.map((t) => t.$1).toList(),
      });
      if (!mounted) return;
      setState(() => _defaults = (res ?? []).map((e) => Map<String, String>.from(e as Map)).toList());
    } catch (_) {
      if (mounted) setState(() => _defaults = []);
    }
  }

  Future<void> _clear(String packageName) async {
    try {
      final res = await _channel.invokeMethod<String>('clearDefaultViewer', {'packageName': packageName});
      if (res == 'cleared') await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the app settings'), behavior: SnackBarBehavior.floating),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final defaults = _defaults;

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
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  'Tap Clear to open that app\'s "Open by default" page, then tap "Clear defaults".',
                  style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withOpacity(0.6)),
                ),
              ),
              const SizedBox(height: 12),
              if (defaults == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (defaults.isEmpty)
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
                for (final d in defaults)
                  Builder(builder: (_) {
                    final type = _types.firstWhere((t) => t.$1 == d['mime']);
                    return ListTile(
                      leading: Icon(type.$3, color: theme.colorScheme.primary),
                      title: Text(type.$2),
                      subtitle: Text(d['label'] ?? ''),
                      trailing: TextButton(
                        onPressed: () => _clear(d['packageName']!),
                        child: const Text('Clear'),
                      ),
                    );
                  }),
            ],
          ),
        ),
      ),
    );
  }
}
