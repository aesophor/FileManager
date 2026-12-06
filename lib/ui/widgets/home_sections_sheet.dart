import 'package:flutter/material.dart';

import '../../providers/file_manager_provider.dart';

/// Settings > Customize Home Sections: drag to reorder Home's sections, check
/// to show them; applied right away.
class HomeSectionsSheet extends StatelessWidget {
  final FileManagerProvider provider;
  const HomeSectionsSheet({super.key, required this.provider});

  static Future<void> show(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => HomeSectionsSheet(provider: provider),
    );
  }

  static const _icons = {
    'local': Icons.phone_android_outlined,
    'saf': Icons.folder_outlined,
    'remote': Icons.dns_rounded,
    'recents': Icons.schedule,
    'categories': Icons.category_outlined,
  };

  void _move(List<String> order, int from, int to) {
    if (to < 0 || to >= order.length) return;
    final list = [...order];
    list.insert(to, list.removeAt(from));
    provider.setHomeSectionOrder(list);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) {
        final order = provider.homeSectionOrder;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Customize Home Sections',
                        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    TextButton(
                      onPressed: provider.resetHomeSections,
                      child: const Text('Reset'),
                    ),
                  ],
                ),
                Text('Drag to reorder; uncheck to hide a section', style: theme.textTheme.bodySmall?.copyWith(color: muted)),
                const SizedBox(height: 12),
                ReorderableListView(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  onReorder: (from, to) => _move(order, from, to > from ? to - 1 : to),
                  children: [
                    for (var i = 0; i < order.length; i++)
                      Container(
                        key: ValueKey(order[i]),
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            ReorderableDragStartListener(
                              index: i,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                                child: Icon(Icons.drag_indicator, color: muted),
                              ),
                            ),
                            // Dimmed while hidden from Home
                            Opacity(
                              opacity: provider.isHomeSectionVisible(order[i]) ? 1 : 0.45,
                              child: Icon(_icons[order[i]], size: 20, color: theme.colorScheme.primary),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Opacity(
                                opacity: provider.isHomeSectionVisible(order[i]) ? 1 : 0.45,
                                child: Text(
                                  FileManagerProvider.homeSectionLabels[order[i]] ?? order[i],
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                            // Shown on Home
                            Checkbox(
                              value: provider.isHomeSectionVisible(order[i]),
                              onChanged: (v) => provider.setHomeSectionVisible(order[i], v ?? true),
                            ),
                            const SizedBox(width: 4),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
