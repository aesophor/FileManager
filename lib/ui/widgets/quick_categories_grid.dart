import 'package:flutter/material.dart';
import '../../services/recycle_bin_service.dart';
import 'package:provider/provider.dart';
import '../../providers/media_provider.dart';
import '../../providers/file_manager_provider.dart';
import '../screens/media_category_screen.dart';
import '../screens/internal_file_picker_screen.dart';
import '../screens/storage_analyzer/app_manager_screen.dart';
import '../screens/more_settings_screen.dart';
import '../screens/recycle_bin_screen.dart';
import 'collapsible_section.dart';
import 'nfile_icon.dart';


/// Category icon outline on Home: a rounded square (was a circle).
const _iconShape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(18)));

class QuickCategoriesGrid extends StatelessWidget {
  final Function(int) onNavigateTab;

  const QuickCategoriesGrid({super.key, required this.onNavigateTab});

  static Map<String, Map<String, dynamic>> getAllCategoriesMap(BuildContext context, bool isDark, Function(int) onNavigateTab) {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final map = <String, Map<String, dynamic>>{
      'Images': {
        'label': 'Images',
        'icon': Icons.image_outlined,
        'color': isDark ? Colors.purpleAccent : Colors.purple,
        'count': '${mediaProvider.getCategoryItemCount("Images")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.images, onNavigateTab: onNavigateTab))),
      },
      'Videos': {
        'label': 'Videos',
        'icon': Icons.movie_outlined,
        'color': isDark ? Colors.redAccent : const Color(0xFFD32F2F),
        'count': '${mediaProvider.getCategoryItemCount("Videos")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.videos, onNavigateTab: onNavigateTab))),
      },
      'Audio': {
        'label': 'Audio',
        'icon': Icons.music_note,
        'color': isDark ? Colors.orangeAccent : const Color(0xFFE65100),
        'count': '${mediaProvider.getCategoryItemCount("Audio")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.audios, onNavigateTab: onNavigateTab))),
      },
      'Documents': {
        'label': 'Documents',
        'icon': Icons.description_outlined,
        'color': isDark ? Colors.blueAccent : const Color(0xFF1976D2),
        'count': '${mediaProvider.getCategoryItemCount("Documents")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.documents, onNavigateTab: onNavigateTab))),
      },
      'Archives': {
        'label': 'Archives',
        'icon': Icons.archive_outlined,
        'color': isDark ? Colors.tealAccent : const Color(0xFF00796B),
        'count': '${mediaProvider.getCategoryItemCount("Archives")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.archives, onNavigateTab: onNavigateTab))),
      },
      'Downloads': {
        'label': 'Downloads',
        'icon': Icons.file_download_outlined,
        'color': isDark ? Colors.greenAccent : const Color(0xFF2E7D32),
        'count': '${mediaProvider.getCategoryItemCount("Downloads")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.downloads, onNavigateTab: onNavigateTab))),
      },
      'APKs': {
        'label': 'APKs',
        'icon': Icons.archive_outlined,
        'color': isDark ? Colors.amber : const Color(0xFFF57C00),
        'count': '${mediaProvider.getCategoryItemCount("APKs")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.apks, onNavigateTab: onNavigateTab))),
      },
      'Screenshots': {
        'label': 'Screenshots',
        'icon': Icons.android,
        'color': isDark ? Colors.pinkAccent : const Color(0xFFC2185B),
        'count': '${mediaProvider.getCategoryItemCount("Screenshots")}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: MediaType.screenshots, onNavigateTab: onNavigateTab))),
      },
      'Apps': {
        'label': 'Apps',
        'icon': Icons.android,
        'color': isDark ? Colors.lightGreenAccent : const Color(0xFF4CAF50),
        'count': 'Manager',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AppManagerScreen())),
      },
      'Recycle Bin': {
        'label': 'Recycle Bin',
        'icon': Icons.delete_outline,
        'color': isDark ? Colors.redAccent : const Color(0xFFC62828),
        'count': '${RecycleBinService.getTrashItems().length}',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecycleBinScreen())),
      },
      'Settings': {
        'label': 'Settings',
        'icon': Icons.settings_outlined,
        'color': isDark ? Colors.blueGrey.shade300 : Colors.blueGrey,
        'count': 'Configure',
        'isCustom': false,
        'action': () => Navigator.push(context, MaterialPageRoute(builder: (_) => const MoreSettingsScreen())),
      },
    };

    for (final cs in mediaProvider.customShortcuts) {
      map[cs.id] = {
        'label': cs.label,
        'icon': cs.isDirectory ? Icons.folder : Icons.description_outlined,
        'color': isDark ? Colors.cyanAccent : Colors.cyan,
        'count': cs.isDirectory ? 'Folder' : 'File',
        'isCustom': true,
        'path': cs.path,
        'action': () {
          if (cs.isDirectory) {
            final fileManager = context.read<FileManagerProvider>();
            fileManager.loadDirectory(cs.path);
            onNavigateTab(1);
          } else {
            final fileManager = context.read<FileManagerProvider>();
            fileManager.openFile(context, cs.path);
          }
        },
      };
    }

    return map;
  }

  static void showCustomizeDialog(BuildContext context, [Function(int)? onNavigateTab]) {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (context) {
        return _CustomizeCategoriesSheet(onNavigateTab: onNavigateTab ?? (index) {
          Navigator.popUntil(context, (route) => route.isFirst);
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final mediaProvider = context.watch<MediaProvider>();
    final fileManager = context.watch<FileManagerProvider>();
    final collapsed = fileManager.isHomeSectionCollapsed('categories');

    final allCategoriesMap = getAllCategoriesMap(context, isDark, onNavigateTab);

    final activeList = mediaProvider.categoryOrder
        .where((label) => mediaProvider.activeCategories.contains(label) && allCategoriesMap.containsKey(label))
        .map((label) => allCategoriesMap[label]!)
        .toList();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              CollapsibleSectionTitle(
                title: 'Categories',
                collapsed: collapsed,
                onTap: () => fileManager.toggleHomeSectionCollapsed('categories'),
              ),
              InkWell(
                onTap: () => showCustomizeDialog(context, onNavigateTab),
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.settings_outlined, size: 16, color: theme.colorScheme.primary),
                      const SizedBox(width: 4),
                      Text(
                        'Customize',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          CollapsibleSectionBody(
            collapsed: collapsed,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 8 + the cells' ~2px centering inset: same 10px title gap as the other Home sections
                const SizedBox(height: 8),
                if (activeList.isEmpty)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24.0),
                      child: Text(
                        'No shortcuts pinned. Tap Customize to add.',
                        style: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.5)),
                      ),
                    ),
                  )
                else
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: GridView.builder(
                      key: ValueKey(activeList.length),
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 5,
                        crossAxisSpacing: 4,
                        mainAxisSpacing: 8,
                        mainAxisExtent: 98, // fixed compact cell height (icon + label + count)
                      ),
                      itemCount: activeList.length,
                      itemBuilder: (context, index) {
                        final cat = activeList[index];
                        final label = cat['label'] as String;
                        final icon = cat['icon'] as IconData;
                        final color = cat['color'] as Color;
                        final count = cat['count'] as String;
                        final action = cat['action'] as VoidCallback;

                        return Column(
                          key: ValueKey(label),
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Material(
                              color: color.withOpacity(0.15),
                              shape: _iconShape,
                              child: InkWell(
                                onTap: action,
                                customBorder: _iconShape,
                                splashColor: color.withOpacity(0.25),
                                highlightColor: color.withOpacity(0.15),
                                child: Container(
                                  width: 60,
                                  height: 60,
                                  alignment: Alignment.center,
                                  child: NfileIcon(icon, color: color, size: 31),
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            // Narrow 5-column cells: shrink long labels instead of truncating them
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                label,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                                maxLines: 1,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              count,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.textTheme.bodySmall?.color?.withOpacity(0.6),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                // Below the grid: the same space Recents leaves under its cards
                const SizedBox(height: 12),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CustomizeCategoriesSheet extends StatelessWidget {
  final Function(int) onNavigateTab;

  const _CustomizeCategoriesSheet({required this.onNavigateTab});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Consumer<MediaProvider>(
          builder: (context, provider, child) {
            final activeCats = provider.activeCategories;
            final order = provider.categoryOrder;
            final categoriesMap = QuickCategoriesGrid.getAllCategoriesMap(context, isDark, onNavigateTab);

            // Same look as Customize Home Sections / Drawer
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Title with its action on the right, like Customize Home Sections' Reset
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text('Customize Shortcuts',
                            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                      ),
                      TextButton(
                        onPressed: () async {
                          final fileManager = context.read<FileManagerProvider>();
                          final paths = await InternalFilePickerScreen.show(context, rootPath: fileManager.rootPath);
                          if (paths != null && paths.isNotEmpty) {
                            for (final p in paths) {
                              provider.addCustomShortcut(p);
                            }
                          }
                        },
                        child: const Text('Add Shortcut'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text('Drag to reorder; uncheck to hide a shortcut',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    scrollController: scrollController,
                    physics: const BouncingScrollPhysics(),
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    onReorder: (oldIndex, newIndex) => provider.reorderCategory(oldIndex, newIndex),
                    itemCount: order.length,
                    itemBuilder: (context, index) {
                      final label = order[index];
                      final cat = categoriesMap[label];
                      if (cat == null) return const SizedBox.shrink(key: ValueKey('empty'));

                      final icon = cat['icon'] as IconData;
                      final color = cat['color'] as Color;
                      final isEnabled = activeCats.contains(label);
                      final isCustom = cat['isCustom'] == true;

                      return CategoryItemWidget(
                        key: ValueKey(label),
                        label: label,
                        cat: cat,
                        isEnabled: isEnabled,
                        provider: provider,
                        index: index,
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class CategoryItemWidget extends StatefulWidget {
  final String label;
  final Map<String, dynamic> cat;
  final bool isEnabled;
  final MediaProvider provider;
  final int index;

  const CategoryItemWidget({
    super.key,
    required this.label,
    required this.cat,
    required this.isEnabled,
    required this.provider,
    required this.index,
  });

  @override
  State<CategoryItemWidget> createState() => _CategoryItemWidgetState();
}

class _CategoryItemWidgetState extends State<CategoryItemWidget> {
  bool _isExpanded = false;

  List<String> _getDefaultPaths(String category) {
    switch (category) {
      case 'Images':
        return ['Device Gallery (Auto)', '/storage/emulated/0/DCIM', '/storage/emulated/0/Pictures'];
      case 'Videos':
        return ['Device Gallery (Auto)', '/storage/emulated/0/DCIM', '/storage/emulated/0/Movies'];
      case 'Audio':
        return ['Device Audio Library (Auto)', '/storage/emulated/0/Music'];
      case 'Documents':
        return ['/storage/emulated/0/Documents', 'Internal Storage (All Folders Scanned)'];
      case 'Archives':
        return ['/storage/emulated/0/Download', 'Internal Storage (All Folders Scanned)'];
      case 'Downloads':
        return ['/storage/emulated/0/Download', '/storage/emulated/0/Downloads'];
      case 'APKs':
        return ['/storage/emulated/0/Download', 'Internal Storage (All Folders Scanned)'];
      case 'Screenshots':
        return ['Device Gallery (Screenshots)', '/storage/emulated/0/DCIM/Screenshots', '/storage/emulated/0/Pictures/Screenshots'];
      default:
        return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isCustom = widget.cat['isCustom'] == true;
    final label = widget.label;
    final color = widget.cat['color'] as Color;
    final icon = widget.cat['icon'] as IconData;

    final isStandardCategory = const [
      'Images',
      'Videos',
      'Audio',
      'Documents',
      'Archives',
      'Downloads',
      'APKs',
      'Screenshots'
    ].contains(label);

    final customPaths = widget.provider.customCategoryPaths[label] ?? [];

    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    final dim = widget.isEnabled ? 1.0 : 0.45; // (hidden from Home)
    // A card like Customize Home Sections' rows: handle, icon, name, check
    return Container(
      key: ValueKey(label),
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            ReorderableDragStartListener(
              index: widget.index,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                child: Icon(Icons.drag_indicator, color: muted),
              ),
            ),
            Opacity(opacity: dim, child: NfileIcon(icon, color: color, size: 20)),
            const SizedBox(width: 12),
            Expanded(
              child: Opacity(
                opacity: dim,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.cat['label'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                    if (isCustom)
                      Text(widget.cat['path'] as String,
                          style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurface.withValues(alpha: 0.5)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis)
                    else if (isStandardCategory && customPaths.isNotEmpty)
                      Text('${customPaths.length} custom path(s)',
                          style: TextStyle(fontSize: 11, color: theme.colorScheme.primary, fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
            ),
            if (isStandardCategory)
              IconButton(
                icon: Icon(_isExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 20, color: theme.colorScheme.primary),
                onPressed: () => setState(() => _isExpanded = !_isExpanded),
                visualDensity: VisualDensity.compact,
                tooltip: 'Scan Locations',
              ),
            if (isCustom)
              IconButton(
                icon: const NfileIcon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                tooltip: 'Delete Shortcut',
                visualDensity: VisualDensity.compact,
                onPressed: () => widget.provider.removeCustomShortcut(label),
              ),
            // Shown on Home
            Checkbox(value: widget.isEnabled, onChanged: (_) => widget.provider.toggleCategory(label)),
            const SizedBox(width: 4),
          ],
        ),
        if (isStandardCategory && _isExpanded) ...[
          Padding(
            padding: const EdgeInsets.only(left: 48.0, right: 16.0, bottom: 8.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Default Scan Locations:',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.primary.withOpacity(0.8),
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                ..._getDefaultPaths(label).map((path) {
                  final isExcluded = widget.provider.excludedDefaultPaths[label]?.contains(path) == true;
                  return Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: isExcluded
                          ? theme.colorScheme.error.withOpacity(0.03)
                          : theme.colorScheme.primary.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isExcluded
                            ? theme.colorScheme.error.withOpacity(0.1)
                            : theme.colorScheme.primary.withOpacity(0.1),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder_shared_outlined,
                          size: 16,
                          color: isExcluded
                              ? theme.colorScheme.error.withOpacity(0.5)
                              : theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            path,
                            style: TextStyle(
                              fontSize: 12,
                              color: isExcluded
                                  ? theme.colorScheme.onSurface.withOpacity(0.4)
                                  : theme.colorScheme.onSurface.withOpacity(0.85),
                              decoration: isExcluded ? TextDecoration.lineThrough : null,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isExcluded)
                          IconButton(
                            icon: const Icon(Icons.add_circle_outline, color: Colors.green, size: 18),
                            tooltip: 'Restore Location',
                            onPressed: () {
                              widget.provider.includeDefaultCategoryPath(label, path);
                            },
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            visualDensity: VisualDensity.compact,
                          )
                        else
                          IconButton(
                            icon: const NfileIcon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                            tooltip: 'Exclude Location',
                            onPressed: () {
                              widget.provider.excludeDefaultCategoryPath(label, path);
                            },
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            visualDensity: VisualDensity.compact,
                          ),
                      ],
                    ),
                  );
                }),
                const SizedBox(height: 12),
                Text(
                  'Custom Scan Locations:',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.onSurface.withOpacity(0.6),
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                if (customPaths.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4.0),
                    child: Text(
                      'No custom paths added.',
                      style: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.4), fontSize: 12, fontStyle: FontStyle.italic),
                    ),
                  )
                else
                  ...customPaths.map((path) => Container(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceVariant.withOpacity(0.3),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            const NfileIcon(Icons.folder, size: 16, color: Colors.grey),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                path,
                                style: const TextStyle(fontSize: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            IconButton(
                              icon: const NfileIcon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                              onPressed: () {
                                widget.provider.removeCustomCategoryPath(label, path);
                              },
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      )),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () async {
                    final fileManager = context.read<FileManagerProvider>();
                    final pickedPaths = await InternalFilePickerScreen.show(
                      context,
                      rootPath: fileManager.rootPath,
                      pickDirectory: true,
                    );
                    if (pickedPaths != null && pickedPaths.isNotEmpty) {
                      for (final p in pickedPaths) {
                        widget.provider.addCustomCategoryPath(label, p);
                      }
                    }
                  },
                  icon: const NfileIcon(Icons.create_new_folder_outlined, size: 16),
                  label: const Text('Add Custom Path', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    backgroundColor: theme.colorScheme.primary.withOpacity(0.08),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
        ],
      ],
      ),
    );
  }
}
