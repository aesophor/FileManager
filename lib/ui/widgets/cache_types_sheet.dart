import 'package:flutter/material.dart';

import '../../providers/file_manager_provider.dart';
import '../../services/preferences_service.dart';

/// Settings > Remote File Cache > Storage Types: check to keep opened files of
/// that kind of remote storage on the phone; applied right away. Unchecked,
/// it's as with Cache Remote Files off (every open downloads again).
class CacheTypesSheet extends StatefulWidget {
  final FileManagerProvider provider;
  const CacheTypesSheet({super.key, required this.provider});

  static Future<void> show(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => CacheTypesSheet(provider: provider),
    );
  }

  /// Connection types, with the names and icons the Home cards use.
  static const types = <(String, String, IconData)>[
    ('LAN/SMB', 'SMB', Icons.dns_rounded),
    ('FTP', 'FTP', Icons.swap_horizontal_circle_rounded),
    ('SFTP', 'SFTP', Icons.vpn_lock_rounded),
    ('WebDav', 'WebDAV', Icons.web_rounded),
    ('GDrive', 'Google Drive', Icons.add_to_drive_rounded),
  ];
  // (Android folders (SAF) aren't listed: they're never cached)

  /// Settings subtitle: which types are cached.
  static String summary() {
    final off = [
      for (final (type, label, _) in types)
        if (!PreferencesService.getRemoteCacheTypeEnabled(type)) label
    ];
    if (off.isEmpty) return 'All storage types';
    if (off.length == types.length) return 'None';
    return 'All but ${off.join(', ')}';
  }

  @override
  State<CacheTypesSheet> createState() => _CacheTypesSheetState();
}

class _CacheTypesSheetState extends State<CacheTypesSheet> {
  Future<void> _set(String type, bool on) async {
    await PreferencesService.saveRemoteCacheTypeEnabled(type, on);
    if (mounted) setState(() {});
    await widget.provider.remoteCacheTypesChanged();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Storage Types', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text('Uncheck to not keep opened files of that kind (they download again each time)',
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
            const SizedBox(height: 12),
            // Same rows as Customize Drawer
            for (final (type, label, icon) in CacheTypesSheet.types)
              Builder(builder: (context) {
                final on = PreferencesService.getRemoteCacheTypeEnabled(type);
                return Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  padding: const EdgeInsets.only(left: 16),
                  child: Row(
                    children: [
                      // Dimmed while not cached
                      Opacity(opacity: on ? 1 : 0.45, child: Icon(icon, size: 20, color: theme.colorScheme.primary)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Opacity(
                          opacity: on ? 1 : 0.45,
                          child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ),
                      Checkbox(value: on, onChanged: (v) => _set(type, v ?? true)),
                      const SizedBox(width: 4),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
