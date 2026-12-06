import 'package:flutter/material.dart';

import '../../providers/file_manager_provider.dart';

/// Settings > Customize Drawer: check to show the drawer's storage groups,
/// Secure Vault and Recycle Bin; applied right away. Local Storage always
/// shows, and the order is fixed.
class DrawerItemsSheet extends StatelessWidget {
  final FileManagerProvider provider;
  const DrawerItemsSheet({super.key, required this.provider});

  static Future<void> show(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => DrawerItemsSheet(provider: provider),
    );
  }

  // Same icons as the drawer
  static const _icons = {
    'local': Icons.storage_outlined,
    'saf': Icons.folder_outlined,
    'remote': Icons.lan_outlined,
    'vault': Icons.lock_outline,
    'recycle': Icons.delete_outline,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Customize Drawer', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text('Uncheck to hide from the drawer', style: theme.textTheme.bodySmall?.copyWith(color: muted)),
              const SizedBox(height: 12),
              // Same rows as Customize Home Sections, without drag handles
              for (final item in FileManagerProvider.drawerItems)
                Builder(builder: (context) {
                  final visible = provider.isDrawerItemVisible(item);
                  final fixed = item == 'local';
                  return Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding: const EdgeInsets.only(left: 16),
                    child: Row(
                      children: [
                        // Dimmed while hidden from the drawer
                        Opacity(
                          opacity: visible ? 1 : 0.45,
                          child: Icon(_icons[item], size: 20, color: theme.colorScheme.primary),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Opacity(
                            opacity: visible ? 1 : 0.45,
                            child: Text(
                              FileManagerProvider.drawerItemLabels[item] ?? item,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                        // Local Storage always shows: checked, can't be changed
                        Checkbox(
                          value: visible,
                          onChanged: fixed ? null : (v) => provider.setDrawerItemVisible(item, v ?? true),
                        ),
                        const SizedBox(width: 4),
                      ],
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
