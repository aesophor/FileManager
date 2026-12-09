import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/home_sections_sheet.dart';
import '../widgets/drawer_items_sheet.dart';
import 'package:provider/provider.dart';
import '../widgets/storage_card_colors.dart';
import '../../core/catppuccin.dart';
import '../../providers/file_manager_provider.dart';
import '../../core/utils.dart';
import '../widgets/quick_categories_grid.dart';
import '../../services/preferences_service.dart';
import '../widgets/nfile_icon.dart';
import '../widgets/default_apps_sheet.dart';
import '../../services/recycle_bin_service.dart';
import 'package:path/path.dart' as p;
import 'internal_file_picker_screen.dart';
import 'unsent_changes_screen.dart';
import '../widgets/cache_types_sheet.dart';
import '../widgets/dialog_header.dart';
import '../../services/settings_backup_service.dart';

// ----------------------------------------------------
// Every setting is defined once, in [settingsCategories]: the category cards,
// the category pages and Settings search are all built from it.
// ----------------------------------------------------

/// The tiles of one category. [refresh] rebuilds the screen showing them (if
/// still open), for settings stored outside [FileManagerProvider].
typedef SettingsTilesBuilder = List<SettingsTile> Function(
    BuildContext context, FileManagerProvider fileManager, VoidCallback refresh);

class SettingsCategory {
  final IconData icon;
  final String title;

  /// Shown on the category card
  final String description;
  final SettingsTilesBuilder? tiles;

  /// A page of its own instead of [tiles] (not searched)
  final Widget? screen;

  const SettingsCategory({
    required this.icon,
    required this.title,
    required this.description,
    this.tiles,
    this.screen,
  });
}

final List<SettingsCategory> settingsCategories = [
  SettingsCategory(
    icon: Icons.settings_outlined,
    title: 'General & Behavior',
    description: 'Default screen, navigation controls, and shortcuts',
    tiles: _generalTiles,
  ),
  SettingsCategory(
    icon: Icons.palette_outlined,
    title: 'Appearance & Themes',
    description: 'Themes, app icons, folder styles, and typography',
    tiles: _appearanceTiles,
  ),
  SettingsCategory(
    icon: Icons.folder_open,
    title: 'File Explorer Options',
    description: 'Address bar, bottom bar, hidden files, tabs, and drag & drop',
    tiles: _explorerTiles,
  ),
  SettingsCategory(
    icon: Icons.text_fields,
    title: 'List & Layout Styling',
    description: 'Folder sizes, counts, thumbnails, permissions, and dates',
    tiles: _layoutTiles,
  ),
  SettingsCategory(
    icon: Icons.image_outlined,
    title: 'Media Preferences',
    description: 'Default album view for Images and Videos',
    tiles: _mediaTiles,
  ),
  SettingsCategory(
    icon: Icons.tune,
    title: 'File Actions & Viewers',
    description: 'Open actions and default viewers configuration',
    tiles: _actionsTiles,
  ),
  const SettingsCategory(
    icon: Icons.cloud_outlined,
    title: 'Remote File Cache',
    description: 'Cache frequently used remote files for low-latency access',
    screen: RemoteStorageSettingsScreen(),
  ),
  SettingsCategory(
    icon: Icons.delete_outline,
    title: 'Recycle Bin',
    description: 'Recycle bin toggles and auto-delete duration',
    tiles: _trashTiles,
  ),
  SettingsCategory(
    icon: Icons.file_upload_outlined,
    title: 'Backup & Restore',
    description: 'Backup your settings to a JSON file or restore them',
    tiles: _backupTiles,
  ),
];

List<SettingsTile> _generalTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) {
  final theme = Theme.of(context);
  return [
    SettingsTile(
      icon: Icons.folder_special_outlined,
      title: 'Default to Browse Screen',
      subtitle: 'Directly launch into the Browse storage explorer on app start',
      value: fm.defaultToBrowseScreen,
      onTap: fm.toggleDefaultToBrowseScreen,
    ),
    SettingsTile(
      icon: Icons.folder_open,
      title: 'Remember Last Opened Folder',
      subtitle: 'Open the last folder you browsed when launching the app',
      value: fm.rememberLastFolder,
      onTap: fm.toggleRememberLastFolder,
    ),
    SettingsTile(
      icon: Icons.android,
      title: 'Hide Android Navigation Bar',
      subtitle: 'Hide bottom navigation bar to maximize screen real estate (swiping up displays it)',
      value: fm.hideNavigationBar,
      onTap: fm.toggleHideNavigationBar,
    ),
    SettingsTile(
      icon: Icons.label_off_rounded,
      title: 'Hide Action Bar Text Labels',
      subtitle: 'Show only icons in selection action bar at bottom of Browse & Media screens',
      value: fm.hideActionText,
      onTap: fm.toggleHideActionText,
    ),
    SettingsTile(
      icon: Icons.unfold_more_rounded,
      title: 'Expand Storage in Drawer',
      subtitle: 'Expand all storages in the drawer by default',
      value: fm.expandDrawerStorage,
      onTap: fm.toggleExpandDrawerStorage,
    ),
    SettingsTile(
      icon: Icons.menu_rounded,
      title: 'Customize Drawer',
      subtitle: 'Toggle visibility of drawer items',
      onTap: () => DrawerItemsSheet.show(context, fm),
    ),
    SettingsTile(
      icon: Icons.home_outlined,
      title: 'Customize Home Sections',
      subtitle: 'Reorder and toggle visibility of home sections',
      onTap: () => HomeSectionsSheet.show(context, fm),
    ),
    SettingsTile(
      icon: Icons.settings_outlined,
      title: 'Customize Shortcuts',
      subtitle: 'Reorder and toggle visibility of category items',
      onTap: () => QuickCategoriesGrid.showCustomizeDialog(context),
    ),
    SettingsTile(
      icon: Icons.gesture,
      title: 'Prevent Left Back Gesture for Drawer',
      subtitle: 'Excludes the left edge of the screen from Android system back gestures, making it easier to swipe open the drawer. You can still swipe from the right edge to go back.',
      value: fm.disableLeftBackGesture,
      onTap: fm.toggleDisableLeftBackGesture,
    ),
    SettingsTile(
      icon: Icons.logout_rounded,
      title: 'App Exit Behavior',
      subtitle: fm.exitOption != 'double_press' ? 'Exit immediately' : 'Double-press back button to exit',
      searchText: 'Exit immediately or double-press the back button to exit',
      onTap: () => _showExitOptionPickerDialog(context, fm, theme),
    ),
  ];
}

List<SettingsTile> _appearanceTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) {
  final theme = Theme.of(context);
  return [
    SettingsTile(
      icon: Icons.brightness_6_outlined,
      title: 'Theme',
      subtitle: _getThemeModeLabel(),
      onTap: () => _showThemeModePickerDialog(context, fm, theme),
    ),
    // Only meaningful while the app is in dark mode
    if (theme.brightness == Brightness.dark)
      SettingsTile(
        icon: Icons.dark_mode_outlined,
        title: 'AMOLED Black Mode',
        subtitle: 'Use pitch black background in Dark Mode for AMOLED screens',
        value: fm.amoledMode,
        onTap: fm.toggleAmoledMode,
      ),
    SettingsTile(
      icon: Icons.palette_outlined,
      title: 'Accent Color / Dynamic Theme',
      subtitle: _getAccentColorLabel(fm.accentColorOption),
      onTap: () => _showThemePickerDialog(context, fm, theme),
    ),
    SettingsTile(
      icon: Icons.dashboard_customize_outlined,
      title: 'Storage Card Colors',
      subtitle: 'Colors of the Internal, SD card, USB and Remote Storage cards on Home',
      onTap: () => StorageCardColorsSheet.show(context, fm),
    ),
    SettingsTile(
      icon: FileUtils.getFolderIcon(fm.folderIconOption),
      title: 'Folder Icon Style',
      subtitle: _getFolderIconLabel(fm.folderIconOption),
      onTap: () => _showFolderIconPickerDialog(context, fm, theme),
    ),
    SettingsTile(
      icon: Icons.text_fields,
      title: 'App Typography / Font Family',
      subtitle: _getFontFamilyLabel(fm.fontFamilyOption),
      onTap: () => _showFontFamilyPickerDialog(context, fm, theme),
    ),
  ];
}

List<SettingsTile> _explorerTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) => [
      SettingsTile(
        icon: Icons.edit_outlined,
        title: 'Show Address Bar',
        subtitle: 'Display an editable Windows-Explorer-style address bar at the top of file list',
        value: fm.showAddressBar,
        onTap: fm.toggleShowAddressBar,
      ),
      SettingsTile(
        icon: Icons.add,
        title: "Show Floating '+' Button",
        subtitle: 'Enable quick creation (+) button at bottom of Browse screen',
        value: fm.showFloatingAddButton,
        onTap: fm.toggleFloatingAddButton,
      ),
      SettingsTile(
        icon: Icons.menu,
        title: 'Show Bottom Navigation Bar',
        subtitle: 'Enable bottom action bar on Browse screen',
        value: fm.showBottomActionBar,
        onTap: fm.toggleBottomActionBar,
      ),
      SettingsTile(
        icon: Icons.folder_open,
        title: 'Show Hidden Files',
        subtitle: 'Display system files and folders starting with a dot (.)',
        value: fm.showHiddenFiles,
        onTap: fm.toggleHiddenFiles,
      ),
      SettingsTile(
        icon: Icons.swap_vert_rounded,
        title: 'Scrollbar',
        subtitle: 'Show a scrollbar in folders; hold and drag it to jump through long folders',
        value: fm.showScrollbar,
        onTap: fm.toggleShowScrollbar,
      ),
      SettingsTile(
        icon: Icons.lock_outline,
        title: 'Go Above Storage Root',
        subtitle: 'Pressing Back at the top of a storage volume continues up into restricted system folders (/storage, /)',
        value: fm.showRestrictedDirectories,
        onTap: fm.toggleRestrictedDirectories,
      ),
      SettingsTile(
        icon: Icons.palette_outlined,
        title: 'Highlight Exited Folder',
        subtitle: 'Briefly flash and scroll to the folder you just exited when going back',
        value: fm.enableFolderHighlight,
        onTap: fm.toggleEnableFolderHighlight,
      ),
      // Multiple Tabs and Split Screen: one or the other
      SettingsTile(
        icon: Icons.category_outlined,
        title: 'Enable Multiple Tabs',
        warning: fm.enableSplitScreen,
        subtitle: fm.enableSplitScreen
            ? 'Turn off Split Screen to use tabs'
            : 'Allow opening multiple folders in separate tabs for quick navigation',
        searchText: 'Allow opening multiple folders in separate tabs for quick navigation',
        value: fm.enableMultipleTabs,
        onTap: fm.enableSplitScreen ? null : fm.toggleMultipleTabs,
      ),
      SettingsTile(
        icon: Icons.splitscreen,
        title: 'Enable Split Screen',
        warning: fm.enableMultipleTabs,
        subtitle: fm.enableMultipleTabs
            ? 'Turn off Multiple Tabs to use split screen'
            : 'Browse two directories side by side and transfer files easily',
        searchText: 'Browse two directories side by side and transfer files easily',
        value: fm.enableSplitScreen,
        onTap: fm.enableMultipleTabs ? null : fm.toggleSplitScreen,
      ),
      SettingsTile(
        icon: Icons.lan_outlined,
        title: 'Enable Drag & Drop',
        subtitle: 'Long press and drag folders or files to move them into other folders',
        value: fm.enableDragDrop,
        onTap: fm.toggleEnableDragDrop,
      ),
      if (fm.enableDragDrop)
        SettingsTile(
          icon: Icons.checklist,
          title: 'Confirm Drag & Drop Actions',
          subtitle: 'Show options popup (Copy, Move, Archive) when dropping files',
          indent: true,
          value: fm.showDragDropDialog,
          onTap: fm.toggleShowDragDropDialog,
        ),
    ];

List<SettingsTile> _layoutTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) => [
      SettingsTile(
        icon: Icons.article_outlined,
        title: 'Show Folder & File Count Header',
        subtitle: 'Display total folders and files count under storage title bar',
        value: fm.showFolderFileCount,
        onTap: fm.toggleFolderFileCount,
      ),
      SettingsTile(
        icon: Icons.folder_open,
        title: 'Show Folder Content Count',
        subtitle: 'Calculate and display total files and folders inside directory listings',
        value: fm.showFolderContentsCount,
        onTap: fm.toggleFolderContentsCount,
      ),
      SettingsTile(
        icon: Icons.article_outlined,
        title: 'Show Folder Size',
        subtitle: 'Calculate and display total size of all files inside directories (can affect listing performance)',
        value: fm.showFolderSizes,
        onTap: fm.toggleShowFolderSizes,
      ),
      SettingsTile(
        icon: Icons.admin_panel_settings_outlined,
        title: 'Show Permissions',
        subtitle: 'Show Linux permissions (drwxrwx--x) under each file and folder',
        value: fm.showPermissions,
        onTap: fm.toggleShowPermissions,
      ),
      SettingsTile(
        icon: Icons.access_time_rounded,
        title: 'Use 24-Hour Time Format',
        subtitle: 'Toggle between 12-hour (AM/PM) and 24-hour time formatting across lists',
        value: fm.use24HourFormat,
        onTap: fm.toggleUse24HourFormat,
      ),
      SettingsTile(
        icon: Icons.visibility_off_rounded,
        title: 'Hide Time & Date from Lists',
        subtitle: 'Completely hide modification dates and times under files and folders',
        value: fm.hideTimeAndDate,
        onTap: fm.toggleHideTimeAndDate,
      ),
      SettingsTile(
        icon: Icons.image_outlined,
        title: 'Show Media Previews',
        subtitle: 'Display actual image and video thumbnails instead of generic file icons',
        value: fm.showMediaPreviews,
        onTap: fm.toggleMediaPreviews,
      ),
      SettingsTile(
        icon: Icons.text_fields,
        title: 'Wrap Long Filenames',
        subtitle: 'Allow filenames to wrap 3 lines instead of truncating',
        value: fm.adaptiveMultiLineNames,
        onTap: fm.toggleAdaptiveMultiLineNames,
      ),
      SettingsTile(
        icon: Icons.more_vert_rounded,
        title: 'Hide 3-Dot Action Buttons',
        subtitle: 'Hide the three-dot option menu button next to folders and files',
        value: fm.hideActionMenuButtons,
        onTap: fm.toggleHideActionMenuButtons,
      ),
      if (fm.hideActionMenuButtons)
        SettingsTile(
          icon: Icons.info_outline_rounded,
          title: 'Show Instead of 3-Dot Button',
          subtitle: _getTrailingInfoTypeLabel(fm.trailingInfoType),
          searchText: 'Choose what to show on the right side of files and folders when 3-dot is hidden',
          onTap: () => _showTrailingInfoTypePickerDialog(context, fm, Theme.of(context)),
        ),
    ];

List<SettingsTile> _mediaTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) {
  return [
    SettingsTile(
      icon: Icons.folder_outlined,
      title: 'Default Album Preferred View',
      subtitle: 'Open Images/Videos categories directly in Folders (Albums) preferred view',
      value: PreferencesService.getPreferFoldersInMedia(),
      onTap: () async {
        await PreferencesService.savePreferFoldersInMedia(!PreferencesService.getPreferFoldersInMedia());
        refresh();
      },
    ),
  ];
}

List<SettingsTile> _actionsTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) => [
      SettingsTile(
        icon: Icons.tune,
        title: 'Always Show "Open With" Dialog',
        subtitle: 'Choose the built-in viewer or another app, just once or always',
        value: !fm.skipOpenWithDialog,
        onTap: fm.toggleSkipOpenWithDialog,
      ),
      // Built-in viewer toggles: when off, files open in the "Open with" chooser
      for (final v in const [
        ('text', Icons.text_snippet_outlined, 'Built-in Text Editor', 'Text and code files'),
        ('pdf', Icons.picture_as_pdf_outlined, 'Built-in PDF Viewer', 'PDF documents'),
        ('image', Icons.image_outlined, 'Built-in Image Viewer', 'Images and photos'),
        ('document', Icons.article_outlined, 'Built-in Office Viewer', 'Word, Excel and PowerPoint files'),
        ('archive', Icons.folder_zip_outlined, 'Built-in Archive Viewer', 'ZIP, RAR, 7z and TAR archives'),
        ('database', Icons.storage_outlined, 'Built-in Database Viewer', 'SQLite database files'),
      ])
        SettingsTile(
          icon: v.$2,
          title: v.$3,
          subtitle: fm.isBuiltInViewerEnabled(v.$1)
              ? '${v.$4} open in File Manager'
              : '${v.$4} open with another app ("Open with")',
          value: fm.isBuiltInViewerEnabled(v.$1),
          onTap: () => fm.setBuiltInViewerEnabled(v.$1, !fm.isBuiltInViewerEnabled(v.$1)),
        ),
      SettingsTile(
        icon: Icons.refresh,
        title: 'Reset Default Apps',
        subtitle: 'See which apps open each file type by default and clear them',
        onTap: () => DefaultAppsSheet.show(context),
      ),
    ];

List<SettingsTile> _trashTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) {
  final enabled = RecycleBinService.isEnabled();
  return [
    SettingsTile(
      icon: Icons.delete_outline,
      title: 'Enable Recycle Bin',
      subtitle: 'Move deleted files and folders to a hidden Recycle Bin instead of deleting permanently',
      value: enabled,
      onTap: () async {
        await RecycleBinService.setEnabled(!RecycleBinService.isEnabled());
        refresh();
      },
    ),
    if (enabled)
      SettingsTile(
        icon: Icons.access_time_rounded,
        title: 'Retention Period',
        subtitle: _getAutoDeleteDaysLabel(RecycleBinService.getAutoDeleteDays()),
        onTap: () => _showAutoDeleteDaysPickerDialog(context, Theme.of(context), refresh),
      ),
  ];
}

List<SettingsTile> _backupTiles(BuildContext context, FileManagerProvider fm, VoidCallback refresh) => [
      SettingsTile(
        icon: Icons.file_upload_outlined,
        title: 'Backup Settings',
        subtitle: 'Save all your current settings to ${SettingsBackupService.displayDir(PreferencesService.getSettingsBackupDir())}/',
        searchText: 'backup folder location path',
        onTap: () => _backupSettings(context, refresh),
      ),
      SettingsTile(
        icon: Icons.file_download_outlined,
        title: 'Restore Settings',
        subtitle: 'Select and restore settings from a JSON backup file',
        onTap: () => _restoreSettings(context),
      ),
    ];

/// Asks where to save the backup (starting in the folder used last time),
/// remembers it, and saves there.
Future<void> _backupSettings(BuildContext context, VoidCallback refresh) async {
  final last = PreferencesService.getSettingsBackupDir();
  // (Start in the nearest folder of it that still exists)
  var start = last;
  while (!Directory(start).existsSync() && p.dirname(start) != start) {
    start = p.dirname(start);
  }
  // Its volume: internal storage, or an SD card / USB drive (/storage/XXXX-XXXX)
  const internal = '/storage/emulated/0';
  final parts = p.split(start);
  final root = p.isWithin(internal, start) || start == internal
      ? internal
      : (parts.length >= 3 && parts[1] == 'storage' ? p.joinAll(parts.take(3)) : internal);
  final picked = await InternalFilePickerScreen.show(
    context,
    rootPath: root,
    initialPath: start,
    pickDirectory: true,
    confirmLabel: 'Back Up Here',
    title: 'Back Up To',
  );
  if (picked == null || picked.isEmpty || !context.mounted) return;
  final dir = picked.first;
  await PreferencesService.saveSettingsBackupDir(dir);
  refresh();
  if (context.mounted) await SettingsBackupService.backupSettings(context, dir: dir);
}

Future<void> _restoreSettings(BuildContext context) async {
  final pickedPaths = await InternalFilePickerScreen.show(
    context,
    rootPath: '/storage/emulated/0',
    pickDirectory: false,
  );
  if (pickedPaths == null || pickedPaths.isEmpty || !context.mounted) return;

  final selectedPath = pickedPaths.first;
  if (selectedPath.toLowerCase().endsWith('.json')) {
    // Confirm first: everything is replaced, network connections included
    final unsent = (await context.read<FileManagerProvider>().unsentEdits()).where((e) => !e.stranded).length;
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: DialogHeader(
          title: 'Restore settings?',
          subtitle: 'All current settings, network connections included, are replaced by the ones in '
              '"${p.basename(selectedPath)}".'
              '${unsent == 0 ? '' : '\n\nYou have $unsent edited file${unsent == 1 ? '' : 's'} not uploaded yet. If the '
                  'backup removes or changes ${unsent == 1 ? 'its' : 'their'} connection, ${unsent == 1 ? 'it stays' : 'they stay'} '
                  'on this phone but won\'t be uploaded: save or discard ${unsent == 1 ? 'it' : 'them'} in '
                  'Settings › Remote File Cache › Unsent Changes.'}',
          subtitleMaxLines: null,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await SettingsBackupService.restoreSettings(context, selectedPath);
  } else {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Please select a valid .json settings backup file', style: TextStyle(color: Colors.white)),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }
}

class MoreSettingsScreen extends StatefulWidget {
  const MoreSettingsScreen({super.key});

  @override
  State<MoreSettingsScreen> createState() => _MoreSettingsScreenState();
}

class _MoreSettingsScreenState extends State<MoreSettingsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _isSearching = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _stopSearching() => setState(() {
        _isSearching = false;
        _searchQuery = '';
        _searchController.clear();
      });

  Widget _buildCategoryCard(BuildContext context, ThemeData theme, SettingsCategory category) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: theme.colorScheme.surface.withOpacity(0.5),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outline.withOpacity(0.1)),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: theme.colorScheme.primary.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(category.icon, color: theme.colorScheme.primary, size: 22),
        ),
        title: Text(
          category.title,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2.0),
          child: Text(
            category.description,
            style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withOpacity(0.6)),
          ),
        ),
        trailing: Icon(Icons.chevron_right_rounded, color: theme.colorScheme.onSurface.withOpacity(0.4), size: 22),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => category.screen ?? SettingsCategoryScreen(category: category)),
          );
        },
      ),
    );
  }

  /// Search results: the matching tiles under their category's name
  List<Widget> _buildSearchResults(BuildContext context, ThemeData theme, FileManagerProvider fileManager) {
    final query = _searchQuery.toLowerCase();
    final results = <Widget>[];
    for (final category in settingsCategories) {
      final matches = (category.tiles?.call(context, fileManager, _refresh) ?? const <SettingsTile>[])
          .where((t) => t.matches(query))
          .toList();
      if (matches.isEmpty) continue;
      if (results.isNotEmpty) results.add(const SizedBox(height: 24));
      results
        ..add(_buildSectionHeader(theme, category.title))
        ..addAll(matches);
    }
    if (results.isNotEmpty) return results;

    return [
      const SizedBox(height: 60),
      Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withOpacity(0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.search,
                size: 40,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'No settings found',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: theme.colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Try searching for another keyword',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface.withOpacity(0.55),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    return PopScope(
      canPop: !_isSearching,
      onPopInvoked: (didPop) {
        if (didPop) return;
        if (_isSearching) _stopSearching();
      },
      child: Scaffold(
        appBar: AppBar(
          title: _isSearching
              ? TextField(
                  controller: _searchController,
                  autofocus: true,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Search settings...',
                    border: InputBorder.none,
                    hintStyle: TextStyle(
                      color: theme.colorScheme.onSurface.withOpacity(0.4),
                    ),
                  ),
                  onChanged: (val) {
                    setState(() {
                      _searchQuery = val;
                    });
                  },
                )
              : const Text('Settings'),
          leading: IconButton(
            icon: const NfileIcon(Icons.arrow_back),
            onPressed: () {
              if (_isSearching) {
                _stopSearching();
              } else {
                Navigator.pop(context);
              }
            },
          ),
          actions: [
            if (_isSearching)
              IconButton(
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  setState(() {
                    if (_searchController.text.isEmpty) {
                      _isSearching = false;
                    } else {
                      _searchController.clear();
                      _searchQuery = '';
                    }
                  });
                },
              )
            else
              IconButton(
                icon: const Icon(Icons.search),
                onPressed: () {
                  setState(() {
                    _isSearching = true;
                  });
                },
              ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
            children: [
              if (_searchQuery.isEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 16.0, left: 4.0),
                  child: Text(
                    'Settings Categories',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onSurface.withOpacity(0.8),
                    ),
                  ),
                ),
                for (final category in settingsCategories) _buildCategoryCard(context, theme, category),
              ] else
                ..._buildSearchResults(context, theme, fileManager),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 8, bottom: 8, top: 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: theme.colorScheme.primary.withOpacity(0.8),
          fontSize: 12,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

// ----------------------------------------------------
// Reusable Settings Tile
// ----------------------------------------------------
class SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// On/off setting: shows a switch with this value, toggled by [onTap]
  /// (greyed out when [onTap] is null)
  final bool? value;

  /// Sub-option of the tile above it
  final bool indent;

  /// Also searched, for a [subtitle] that changes with the setting's value
  final String? searchText;

  /// Settings search: [query] is lower case
  bool matches(String query) => [title, subtitle, searchText ?? '']
      .any((text) => text.toLowerCase().contains(query));

  /// The subtitle explains a conflict with another setting: orange, with a
  /// warning sign
  final bool warning;

  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.trailing,
    this.value,
    this.indent = false,
    this.searchText,
    this.warning = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trailing = value == null
        ? this.trailing
        : Transform.scale(
            scale: 0.85,
            child: Switch(
              value: value!,
              activeColor: theme.colorScheme.primary,
              onChanged: onTap == null ? null : (_) => onTap!(),
            ),
          );
    return Card(
      elevation: 0,
      margin: EdgeInsets.only(top: 3, bottom: 3, left: indent ? 16 : 0),
      color: theme.colorScheme.surface.withOpacity(0.5),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outline.withOpacity(0.1)),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 0),
        visualDensity: const VisualDensity(vertical: -1),
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: theme.colorScheme.primary.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: NfileIcon(icon, color: theme.colorScheme.primary, size: 22),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        subtitle: warning
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1, right: 4),
                    child: Icon(Icons.warning_amber_rounded, size: 16, color: Colors.orange),
                  ),
                  Expanded(
                    child: Text(subtitle, style: const TextStyle(fontSize: 13, color: Colors.orange)),
                  ),
                ],
              )
            : Text(subtitle, style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface.withOpacity(0.6))),
        trailing: trailing != null ? IgnorePointer(child: trailing) : null,
        onTap: onTap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }
}

// ----------------------------------------------------
// Category page: the tiles of one [SettingsCategory]
// ----------------------------------------------------

class SettingsCategoryScreen extends StatefulWidget {
  final SettingsCategory category;

  const SettingsCategoryScreen({super.key, required this.category});

  @override
  State<SettingsCategoryScreen> createState() => _SettingsCategoryScreenState();
}

class _SettingsCategoryScreenState extends State<SettingsCategoryScreen> {
  @override
  Widget build(BuildContext context) {
    final fileManager = context.watch<FileManagerProvider>();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.category.title),
        leading: IconButton(
          icon: const NfileIcon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
          children: widget.category.tiles!(context, fileManager, () {
            if (mounted) setState(() {});
          }),
        ),
      ),
    );
  }
}

class RemoteStorageSettingsScreen extends StatefulWidget {
  const RemoteStorageSettingsScreen({super.key});

  @override
  State<RemoteStorageSettingsScreen> createState() => _RemoteStorageSettingsScreenState();
}

class _RemoteStorageSettingsScreenState extends State<RemoteStorageSettingsScreen> {
  /// Edits not on the server yet (the Unsent Changes tile), counted once.
  Future<List<UnsentEdit>>? _unsent;

  static String _cacheLabel(int mb) {
    if (mb == 0) return 'Only the last opened file';
    if (mb >= 1024 && mb % 1024 == 0) return '${mb ~/ 1024} GB';
    return '$mb MB';
  }

  /// Same look as the Rename field: 12 px corners, accent border when focused.
  static InputDecoration _fieldDecoration(BuildContext context, {String? hint}) => InputDecoration(
        hintText: hint,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 2),
        ),
      );

  /// Size typed in, unit (MB / GB) from the dropdown.
  void _editCacheLimit() {
    final current = PreferencesService.getRemoteCacheLimitMB();
    var unit = current >= 1024 && current % 1024 == 0 ? 'GB' : 'MB';
    final controller = TextEditingController(text: '${unit == 'GB' ? current ~/ 1024 : current}');
    controller.selection = TextSelection(baseOffset: 0, extentOffset: controller.text.length);

    Future<void> save(BuildContext ctx) async {
      final n = int.tryParse(controller.text.trim());
      if (n == null || n < 0) return;
      final mb = unit == 'GB' ? n * 1024 : n;
      Navigator.pop(ctx);
      await PreferencesService.saveRemoteCacheLimitMB(mb);
      if (!mounted) return;
      await context.read<FileManagerProvider>().trimRemoteCacheNow();
      // The trim runs in the background; show the new size once done
      await Future.delayed(const Duration(milliseconds: 500));
      if (mounted) setState(() {});
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const DialogHeader(
            title: 'Cache Size',
            subtitle: 'Opened remote files are kept so they reopen without downloading. Past this size the least recently opened are deleted (0 keeps only the last one).',
            subtitleMaxLines: null,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          content: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(7)],
                  decoration: _fieldDecoration(ctx, hint: '500'),
                  onSubmitted: (_) => save(ctx),
                ),
              ),
              const SizedBox(width: 10),
              // Outlined like the field (as in Create Archive), same height
              SizedBox(
                width: 96,
                child: DropdownButtonFormField<String>(
                  initialValue: unit,
                  decoration: _fieldDecoration(ctx),
                  borderRadius: BorderRadius.circular(12),
                  items: const [
                    DropdownMenuItem(value: 'MB', child: Text('MB')),
                    DropdownMenuItem(value: 'GB', child: Text('GB')),
                  ],
                  onChanged: (v) => setDialogState(() => unit = v ?? unit),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => save(ctx), child: const Text('Save')),
          ],
        ),
      ),
    );
  }

  static const _retentionChoices = [0, 1, 7, 30, 90];

  String _retentionLabel(int days) => switch (days) {
        0 => 'No limit',
        1 => '1 day',
        _ => '$days days',
      };

  void _editRetention() {
    final current = PreferencesService.getRemoteCacheRetentionDays();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const DialogHeader(
          title: 'Retention Period',
          subtitle: 'Cached files not opened for this long are deleted, even when the cache has room.',
          subtitleMaxLines: null,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final days in _retentionChoices)
              ListTile(
                dense: true,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                title: Text(_retentionLabel(days), style: const TextStyle(fontSize: 15)),
                trailing: days == current ? Icon(Icons.check_rounded, color: Theme.of(ctx).colorScheme.primary) : null,
                onTap: () async {
                  Navigator.pop(ctx);
                  await PreferencesService.saveRemoteCacheRetentionDays(days);
                  if (!mounted) return;
                  await context.read<FileManagerProvider>().trimRemoteCacheNow();
                  // The trim runs in the background; show the new size once done
                  await Future.delayed(const Duration(milliseconds: 500));
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ],
      ),
    );
  }

  /// Off: the copies past the last opened one are deleted now.
  Future<void> _toggleCache() async {
    await PreferencesService.saveRemoteCacheEnabled(!PreferencesService.getRemoteCacheEnabled());
    if (!mounted) return;
    setState(() {});
    await context.read<FileManagerProvider>().trimRemoteCacheNow();
    // The trim runs in the background; show the new size once done
    await Future.delayed(const Duration(milliseconds: 500));
    if (mounted) setState(() {});
  }

  Future<void> _clearCache() async {
    final provider = context.read<FileManagerProvider>();
    final size = await provider.remoteCacheBytes();
    if (!mounted) return;
    // Same look as Unmount / Delete
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: DialogHeader(
          title: 'Clear cache?',
          subtitle: '${size > 0 ? 'All downloaded remote files (${FileUtils.formatBytes(size, 1)}) will be deleted from this phone. ' : 'All downloaded remote files will be deleted from this phone. '}'
              'The files on the servers stay; they download again when opened.',
          subtitleMaxLines: null,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final freed = await provider.clearRemoteCache();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(freed > 0 ? 'Cleared ${FileUtils.formatBytes(freed, 1)} of cached files' : 'No cached files'),
      behavior: SnackBarBehavior.floating,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote File Cache'),
        leading: IconButton(
          icon: const NfileIcon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
          children: [
            FutureBuilder<int>(
              future: context.read<FileManagerProvider>().remoteCacheBytes(),
              builder: (context, snap) => Column(
                children: [
                  SettingsTile(
                    icon: Icons.cloud_download_outlined,
                    title: 'Cache Remote Files',
                    subtitle: PreferencesService.getRemoteCacheEnabled()
                        ? 'Opened files are kept and reopen without downloading'
                        : 'Every open downloads the file again; only the last one is kept',
                    value: PreferencesService.getRemoteCacheEnabled(),
                    onTap: _toggleCache,
                  ),
                  if (PreferencesService.getRemoteCacheEnabled()) ...[
                    SettingsTile(
                      icon: Icons.tune_rounded,
                      title: 'Storage Types',
                      subtitle: CacheTypesSheet.summary(),
                      onTap: () async {
                        await CacheTypesSheet.show(context, context.read<FileManagerProvider>());
                        if (mounted) setState(() {});
                      },
                    ),
                    SettingsTile(
                      icon: Icons.cached_rounded,
                      title: 'Cache Size',
                      subtitle: '${_cacheLabel(PreferencesService.getRemoteCacheLimitMB())}'
                          '${snap.hasData ? ' · ${FileUtils.formatBytes(snap.data!, 1)} used' : ''}',
                      onTap: _editCacheLimit,
                    ),
                    SettingsTile(
                      icon: Icons.history_rounded,
                      title: 'Retention Period',
                      subtitle: '${_retentionLabel(PreferencesService.getRemoteCacheRetentionDays())}'
                          ' · files unused for longer are evicted automatically',
                      onTap: _editRetention,
                    ),
                  ],
                  FutureBuilder<List<UnsentEdit>>(
                    future: _unsent ??= context.read<FileManagerProvider>().unsentEdits(),
                    builder: (context, unsent) => SettingsTile(
                      icon: Icons.cloud_upload_outlined,
                      title: 'Unsent Changes',
                      subtitle: !unsent.hasData
                          ? 'Edits not on the server yet'
                          : unsent.data!.isEmpty
                              ? 'None: all your changes are on the servers'
                              : '${unsent.data!.length} edited file${unsent.data!.length == 1 ? '' : 's'} not on the server yet',
                      warning: unsent.hasData && unsent.data!.isNotEmpty,
                      onTap: () async {
                        await Navigator.push(
                            context, MaterialPageRoute(builder: (_) => const UnsentChangesScreen()));
                        if (mounted) setState(() => _unsent = null); // counted again
                      },
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.delete_sweep_outlined,
                    title: 'Clear Cache Now',
                    subtitle: 'Delete all downloaded remote files now'
                        '${snap.hasData && snap.data! > 0 ? ' (${FileUtils.formatBytes(snap.data!, 1)})' : ''}',
                    onTap: _clearCache,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ----------------------------------------------------
// Global Helper Labels & Dialogs for Themes & Settings
// ----------------------------------------------------

String _getAccentColorLabel(String option) {
  if (option == 'dynamic') return 'Material You (Dynamic Wallpaper Colors)';
  return 'Catppuccin ${(Catppuccin.byKey(option) ?? Catppuccin.byKey('cat_blue')!).name}';
}

String _getFolderIconLabel(String option) {
  switch (option) {
    case 'rounded': return 'Modern Rounded (Material)';
    case 'special': return 'Starred Special (Material)';
    case 'snippet': return 'Snippet Document (Material)';
    case 'outlined': return 'Minimal Outlined (Material)';
    case 'solid':
    default:
      return 'Classic Solid (Material, Default)';
  }
}


String _getFontFamilyLabel(String option) {
  switch (option) {
    case 'custom': return 'Custom Imported Font';
    case 'default':
    default:
      return 'System Default';
  }
}

String _getAutoDeleteDaysLabel(int days) {
  if (days <= 0) return 'Never (Auto-delete disabled)';
  if (days == 1) return '1 Day';
  return '$days Days';
}

String _getTrailingInfoTypeLabel(String option) {
  switch (option) {
    case 'dateTime': return 'Date & Time';
    case 'sizeAndCount': return 'File Size / Item Count';
    case 'none':
    default:
      return 'None / Hide Info';
  }
}

void _showTrailingInfoTypePickerDialog(BuildContext context, FileManagerProvider fileManager, ThemeData theme) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final current = fileManager.trailingInfoType;
      final options = [
        {'key': 'none', 'name': 'None / Hide Info', 'desc': 'Do not display additional information on the right side'},
        {'key': 'dateTime', 'name': 'Date & Time', 'desc': 'Display the last modified date and time'},
        {'key': 'sizeAndCount', 'name': 'File Size / Item Count', 'desc': 'Display file size for files and item count for folders'},
      ];

      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.withOpacity(0.3), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Text('Choose Trailing Info Style', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Text(
                      'Choose what is displayed on the right side of files and folders when the 3-dot action buttons are hidden.',
                      style: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.6), fontSize: 13),
                    ),
                  ),
                  const SizedBox(height: 16),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: options.length,
                    itemBuilder: (_, i) {
                      final opt = options[i];
                      final key = opt['key'] as String;
                      final name = opt['name'] as String;
                      final desc = opt['desc'] as String;
                      final isSelected = current == key;

                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: isSelected ? theme.colorScheme.primary : theme.colorScheme.primary.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            key == 'none'
                                ? Icons.visibility_off_rounded
                                : key == 'dateTime'
                                    ? Icons.access_time_rounded
                                    : Icons.info_outline_rounded,
                            color: isSelected ? theme.colorScheme.onPrimary : theme.colorScheme.primary,
                            size: 20,
                          ),
                        ),
                        title: Text(name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.w600)),
                        subtitle: Text(desc, style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withOpacity(0.5))),
                        trailing: isSelected
                            ? Icon(Icons.radio_button_checked_rounded, color: theme.colorScheme.primary)
                            : Icon(Icons.radio_button_off_rounded, color: theme.colorScheme.onSurface.withOpacity(0.3)),
                        onTap: () {
                          fileManager.setTrailingInfoType(key);
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

void _showExitOptionPickerDialog(BuildContext context, FileManagerProvider fileManager, ThemeData theme) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final current = fileManager.exitOption;
      final options = [
        {'key': 'exit', 'name': 'Exit Immediately', 'desc': 'Pressing back on the Home screen closes the app'},
        {'key': 'double_press', 'name': 'Double-Press to Exit', 'desc': 'Tap the back button twice within a short window to exit'},
      ];

      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.withOpacity(0.3), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Text('Choose Exit Behavior', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 16),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: options.length,
                    itemBuilder: (_, i) {
                      final opt = options[i];
                      final key = opt['key'] as String;
                      final name = opt['name'] as String;
                      final desc = opt['desc'] as String;
                      final isSelected = current == key;

                      return ListTile(
                        title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(desc, style: const TextStyle(fontSize: 12)),
                        trailing: isSelected 
                            ? Icon(Icons.check_circle_rounded, color: theme.colorScheme.primary) 
                            : Icon(Icons.circle_outlined, color: theme.colorScheme.onSurface.withOpacity(0.4)),
                        onTap: () {
                          fileManager.setExitOption(key);
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

void _showThemePickerDialog(BuildContext context, FileManagerProvider fileManager, ThemeData theme) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      // Older keys (e.g. 'blue') select their nearest Catppuccin color
      final current = fileManager.accentColorOption == 'dynamic'
          ? 'dynamic'
          : (Catppuccin.byKey(fileManager.accentColorOption)?.key ?? 'cat_blue');
      final isDark = theme.brightness == Brightness.dark;
      final options = [
        {'key': 'dynamic', 'name': 'Material You (Dynamic Wallpaper Colors)', 'color': Colors.teal},
        // Catppuccin accents: Mocha in dark mode, Latte in light mode
        for (final c in Catppuccin.all)
          {'key': c.key, 'name': 'Catppuccin ${c.name}', 'color': isDark ? c.mocha : c.latte},
      ];

      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.withOpacity(0.3), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Text('Choose Accent Theme', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 16),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: options.length,
                    itemBuilder: (_, i) {
                      final opt = options[i];
                      final key = opt['key'] as String;
                      final name = opt['name'] as String;
                      final color = opt['color'] as Color;
                      final isSelected = current == key;

                      return ListTile(
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: key == 'dynamic' ? theme.colorScheme.primary : color,
                            shape: BoxShape.circle,
                          ),
                          child: key == 'dynamic'
                              ? Icon(Icons.palette_outlined, color: theme.colorScheme.onPrimary, size: 20)
                              : isSelected
                                  ? Icon(Icons.check, color: isDark ? Catppuccin.mochaBase : Colors.white, size: 20)
                                  : null,
                        ),
                        title: Text(name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                        trailing: isSelected ? Icon(Icons.radio_button_checked, color: theme.colorScheme.primary) : const Icon(Icons.radio_button_unchecked, color: Colors.grey),
                        onTap: () {
                          fileManager.setAccentColorOption(key);
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

void _showFolderIconPickerDialog(BuildContext context, FileManagerProvider fileManager, ThemeData theme) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final current = fileManager.folderIconOption;
      final options = [
        {'key': 'solid', 'name': 'Classic Solid (Material, Default)', 'icon': Icons.folder},
        {'key': 'rounded', 'name': 'Modern Rounded (Material)', 'icon': Icons.folder_rounded},
        {'key': 'special', 'name': 'Starred Special (Material)', 'icon': Icons.folder_special_rounded},
        {'key': 'snippet', 'name': 'Snippet Document (Material)', 'icon': Icons.snippet_folder_rounded},
        {'key': 'outlined', 'name': 'Minimal Outlined (Material)', 'icon': Icons.folder_outlined},
      ];

      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.withOpacity(0.3), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Text('Choose Folder Icon Style', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 16),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: options.length,
                    itemBuilder: (_, i) {
                      final opt = options[i];
                      final key = opt['key'] as String;
                      final name = opt['name'] as String;
                      final icon = opt['icon'] as IconData;
                      final isSelected = current == key;

                      return ListTile(
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: isSelected ? theme.colorScheme.primary : theme.colorScheme.primary.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(icon, color: isSelected ? theme.colorScheme.onPrimary : theme.colorScheme.primary, size: 20),
                        ),
                        title: Text(name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                        trailing: isSelected ? Icon(Icons.radio_button_checked, color: theme.colorScheme.primary) : const Icon(Icons.radio_button_unchecked, color: Colors.grey),
                        onTap: () {
                          fileManager.setFolderIconOption(key);
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

void _showThemeModePickerDialog(BuildContext context, FileManagerProvider fileManager, ThemeData theme) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final current = PreferencesService.getThemeMode().name;
      final options = [
        {'key': 'system', 'name': 'Follow System', 'icon': Icons.brightness_auto_outlined},
        {'key': 'light', 'name': 'Light', 'icon': Icons.light_mode_outlined},
        {'key': 'dark', 'name': 'Dark', 'icon': Icons.dark_mode_outlined},
      ];

      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.withOpacity(0.3), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0),
                    child: Text('Choose Theme', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 16),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: options.length,
                    itemBuilder: (_, i) {
                      final opt = options[i];
                      final key = opt['key'] as String;
                      final name = opt['name'] as String;
                      final icon = opt['icon'] as IconData;
                      final isSelected = current == key;

                      return ListTile(
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: isSelected ? theme.colorScheme.primary : theme.colorScheme.primary.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(icon, color: isSelected ? theme.colorScheme.onPrimary : theme.colorScheme.primary, size: 20),
                        ),
                        title: Text(name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                        trailing: isSelected ? Icon(Icons.radio_button_checked, color: theme.colorScheme.primary) : const Icon(Icons.radio_button_unchecked, color: Colors.grey),
                        onTap: () async {
                          Navigator.pop(ctx);
                          await PreferencesService.saveThemeMode(ThemeMode.values.byName(key));
                          fileManager.reloadPreferences();
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

String _getThemeModeLabel() {
  switch (PreferencesService.getThemeMode()) {
    case ThemeMode.light: return 'Light';
    case ThemeMode.dark: return 'Dark';
    case ThemeMode.system: return 'Follow System';
  }
}

void _showFontFamilyPickerDialog(BuildContext context, FileManagerProvider fileManager, ThemeData theme) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final current = fileManager.fontFamilyOption;
      final hasCustomFont = fileManager.customFontPath != null;
      final options = [
        {'key': 'default', 'name': 'System Default', 'desc': 'Your device\'s standard system font'},
        if (hasCustomFont)
          {'key': 'custom', 'name': 'Custom Font (${p.basename(fileManager.customFontPath!)})', 'desc': 'Your custom loaded font file'},
      ];

      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.withOpacity(0.3), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'App Typography',
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Use the system font, or import your own font file',
                    style: TextStyle(color: theme.colorScheme.onSurface.withOpacity(0.6), fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  ...options.map((opt) {
                    final isSelected = current == opt['key'];
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      title: Text(
                        opt['name']!,
                        style: TextStyle(
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                          color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                        ),
                      ),
                      subtitle: Text(
                        opt['desc']!,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurface.withOpacity(0.5),
                        ),
                      ),
                      trailing: isSelected
                          ? Icon(Icons.radio_button_checked_rounded, color: theme.colorScheme.primary)
                          : Icon(Icons.radio_button_off_rounded, color: theme.colorScheme.onSurface.withOpacity(0.3)),
                      onTap: () {
                        fileManager.setFontFamilyOption(opt['key']!);
                        Navigator.pop(ctx);
                      },
                    );
                  }),
                  const SizedBox(height: 16),
                  const Divider(),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.file_upload_outlined, size: 20),
                    label: Text(
                      hasCustomFont ? 'Replace Custom Font File' : 'Import Custom Font File (.ttf/.otf)',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      foregroundColor: theme.colorScheme.primary,
                      side: BorderSide(color: theme.colorScheme.primary.withOpacity(0.5)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      final picked = await InternalFilePickerScreen.show(
                        context,
                        rootPath: fileManager.rootPath,
                      );
                      if (picked != null && picked.isNotEmpty) {
                        final filePat = picked.first;
                        final ext = p.extension(filePat).toLowerCase();
                        if (ext == '.ttf' || ext == '.otf') {
                          final success = await fileManager.setCustomFontPath(filePat);
                          if (success) {
                            fileManager.setFontFamilyOption('custom');
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Custom font "${p.basename(filePat)}" applied successfully!')),
                              );
                            }
                          } else {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Failed to load the selected font file.')),
                              );
                            }
                          }
                        } else {
                          if (context.mounted) {
                            showDialog(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: DialogHeader(title: 'Invalid File Type', subtitle: 'Please select a valid OpenType (.otf) or TrueType (.ttf) font file.', subtitleMaxLines: null),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('OK'),
                                  ),
                                ],
                              ),
                            );
                          }
                        }
                      }
                    },
                  ),
                  if (hasCustomFont) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      icon: const Icon(Icons.delete_outline, size: 18, color: Colors.redAccent),
                      label: const Text('Remove Custom Font', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await fileManager.setCustomFontPath(null);
                        if (current == 'custom') {
                          fileManager.setFontFamilyOption('default');
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Custom font removed.')),
                          );
                        }
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

void _showAutoDeleteDaysPickerDialog(BuildContext context, ThemeData theme, VoidCallback onChanged) {
  showModalBottomSheet(
    context: context,
    // Size to content: the default 9/16 cap hid the last option on the square screen
    isScrollControlled: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) {
      final current = RecycleBinService.getAutoDeleteDays();
      final options = [
        {'days': 7, 'label': '7 Days'},
        {'days': 15, 'label': '15 Days'},
        {'days': 30, 'label': '30 Days (Recommended)'},
        {'days': 0, 'label': 'Never (Manually clean bin)'},
      ];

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
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                child: Text(
                  'Retention Period',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold, fontSize: 18),
                ),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                child: Text(
                  'Items in the Recycle Bin will be permanently deleted after this duration.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withOpacity(0.5)),
                ),
              ),
              const SizedBox(height: 16),
              ...options.map((opt) {
                final days = opt['days'] as int;
                final label = opt['label'] as String;
                final isSelected = current == days;

                return Card(
                  color: isSelected ? theme.colorScheme.primary.withOpacity(0.12) : theme.colorScheme.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: isSelected ? theme.colorScheme.primary : theme.dividerColor.withOpacity(0.08)),
                  ),
                  margin: const EdgeInsets.symmetric(vertical: 6),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      RecycleBinService.setAutoDeleteDays(days);
                      onChanged();
                      Navigator.pop(ctx);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                      child: Row(
                        children: [
                          Icon(Icons.access_time_rounded, color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface.withOpacity(0.6)),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              label,
                              style: TextStyle(
                                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                                color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                              ),
                            ),
                          ),
                          if (isSelected) Icon(Icons.check_circle, color: theme.colorScheme.primary),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
        ),
      );
    },
  );
}
