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
import 'backup_settings_screen.dart';
import '../widgets/dialog_header.dart';
import '../../services/settings_backup_service.dart';

class MoreSettingsScreen extends StatefulWidget {
  const MoreSettingsScreen({super.key});

  @override
  State<MoreSettingsScreen> createState() => _MoreSettingsScreenState();
}

class _MoreSettingsScreenState extends State<MoreSettingsScreen> {
  bool _preferFolders = false;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _isSearching = false;

  @override
  void initState() {
    super.initState();
    _preferFolders = PreferencesService.getPreferFoldersInMedia();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _shouldShow(String title, String subtitle) {
    if (_searchQuery.isEmpty) return true;
    final query = _searchQuery.toLowerCase();
    return title.toLowerCase().contains(query) || subtitle.toLowerCase().contains(query);
  }

  bool _shouldShowHeader(List<bool> visibilities) {
    if (_searchQuery.isEmpty) return true;
    return visibilities.contains(true);
  }

  Widget _buildCategoryCard(
    BuildContext context,
    ThemeData theme, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget targetScreen,
  }) {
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
          child: Icon(icon, color: theme.colorScheme.primary, size: 22),
        ),
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2.0),
          child: Text(
            subtitle,
            style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withOpacity(0.6)),
          ),
        ),
        trailing: Icon(Icons.chevron_right_rounded, color: theme.colorScheme.onSurface.withOpacity(0.4), size: 22),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => targetScreen),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    // Visibilities for global search filtering
    final showAddressBarVis = _shouldShow('Show Address Bar', 'Display an editable Windows-Explorer-style address bar at the top of file list');
    final preferFoldersVis = _shouldShow('Default Album Preferred View', 'Open Images/Videos categories directly in Folders (Albums) preferred view');
    final hideNavBarVis = _shouldShow('Hide Android Navigation Bar', 'Hide bottom navigation bar to maximize screen real estate (swiping up displays it)');
    final resetViewersVis = _shouldShow('Reset Default Apps', 'See which apps open each file type by default and clear them');
    final skipDialogVis = _shouldShow('Always Show "Open With" Dialog', 'Choose the built-in viewer or another app, just once or always');
    final defaultBrowseVis = _shouldShow('Default to Browse Screen', 'Directly launch into the Browse storage explorer on app start');
    final showFloatingVis = _shouldShow("Show Floating '+' Button", 'Enable quick creation (+) button at bottom of Browse screen');
    final showHiddenVis = _shouldShow('Show Hidden Files', 'Display system files and folders starting with a dot (.)');
    final scrollbarVis = _shouldShow('Scrollbar', 'Show a scrollbar in folders; hold and drag it to jump through long folders');
    final showRestrictedVis = _shouldShow('Go Above Storage Root', 'Pressing Back at the top of a storage volume continues up into restricted system folders (/storage, /)');
    final folderFileCountVis = _shouldShow('Show Folder & File Count Header', 'Display total folders and files count under storage title bar');
    final use24HourVis = _shouldShow('Use 24-Hour Time Format', 'Toggle between 12-hour (AM/PM) and 24-hour time formatting across lists');
    final hideTimeDateVis = _shouldShow('Hide Time & Date from Lists', 'Completely hide modification dates and times under files and folders');
    final folderContentsVis = _shouldShow('Show Folder Content Count', 'Calculate and display total files and folders inside directory listings');
    final folderSizesVis = _shouldShow('Show Folder Size', 'Calculate and display total size of all files inside directories (can affect listing performance)');
    final bottomActionBarVis = _shouldShow('Show Bottom Navigation Bar', 'Enable bottom action bar on Browse screen');
    final hideActionTextVis = _shouldShow('Hide Action Bar Text Labels', 'Show only icons in selection action bar at bottom of Browse & Media screens');
    final permissionsVis = _shouldShow('Show Permissions', 'Show Linux permissions (drwxrwx--x) under each file and folder');
    final highlightFolderVis = _shouldShow('Highlight Exited Folder', 'Briefly flash and scroll to the folder you just exited when going back');
    final mediaPreviewsVis = _shouldShow('Show Media Previews', 'Display actual image and video thumbnails instead of generic file icons');
    final adaptiveNamesVis = _shouldShow('Wrap Long Filenames', 'Allow filenames to wrap 3 lines instead of truncating');
    final hideActionButtonsVis = _shouldShow('Hide 3-Dot Action Buttons', 'Hide the three-dot option menu button next to folders and files');
    final trailingInfoVis = fileManager.hideActionMenuButtons && _shouldShow('Show Instead of 3-Dot Button', 'Choose what to show on the right side of files and folders when 3-dot is hidden');
    final dragDropVis = _shouldShow('Enable Drag & Drop', 'Long press and drag folders or files to move them into other folders');
    final confirmDragVis = fileManager.enableDragDrop && _shouldShow('Confirm Drag & Drop Actions', 'Show options popup (Copy, Move, Archive) when dropping files');
    final multipleTabsVis = _shouldShow('Enable Multiple Tabs', 'Allow opening multiple folders in separate tabs for quick navigation');
    final splitScreenVis = _shouldShow('Enable Split Screen', 'Browse two directories side by side and transfer files easily');
    final disableLeftBackVis = _shouldShow('Prevent Left Back Gesture for Drawer', 'Excludes the left edge of the screen from Android system back gestures, making it easier to swipe open the drawer. You can still swipe from the right edge to go back.');
    final rememberLastFolderVis = _shouldShow('Remember Last Opened Folder', 'Open the last folder you browsed when launching the app');
    final exitOptionVis = _shouldShow('App Exit Behavior', 'Exit immediately or double-press the back button to exit');

    final generalStartupList = [
      defaultBrowseVis,
      rememberLastFolderVis,
      hideNavBarVis,
      disableLeftBackVis,
      exitOptionVis,
    ];

    final fileExplorerList = [
      showAddressBarVis,
      showFloatingVis,
      bottomActionBarVis,
      showHiddenVis,
      scrollbarVis,
      showRestrictedVis,
      highlightFolderVis,
      multipleTabsVis,
      splitScreenVis,
      dragDropVis,
      confirmDragVis,
    ];

    final listLayoutList = [
      folderFileCountVis,
      folderContentsVis,
      folderSizesVis,
      permissionsVis,
      use24HourVis,
      hideTimeDateVis,
      mediaPreviewsVis,
      adaptiveNamesVis,
      hideActionButtonsVis,
      trailingInfoVis,
    ];

    final mediaActionsList = [
      preferFoldersVis,
      skipDialogVis,
      resetViewersVis,
    ];


    final recycleBinVis = _shouldShow('Enable Recycle Bin', 'Move deleted files and folders to a hidden Recycle Bin instead of deleting permanently');
    final autoDeleteDurationVis = RecycleBinService.isEnabled() && _shouldShow('Retention Period', _getAutoDeleteDaysLabel(RecycleBinService.getAutoDeleteDays()));
    final recycleBinList = [recycleBinVis, autoDeleteDurationVis];

    final accentColorVis = _shouldShow('Accent Color / Dynamic Theme', _getAccentColorLabel(fileManager.accentColorOption));
    final cardColorsVis = _shouldShow('Storage Card Colors', 'Colors of the Internal, SD card, USB and Remote Storage cards on Home');
    final folderIconVis = _shouldShow('Folder Icon Style', _getFolderIconLabel(fileManager.folderIconOption));
    final themeModeVis = _shouldShow('Theme', _getThemeModeLabel());
    final amoledVis = _shouldShow('AMOLED Black Mode', 'Use pitch black background in Dark Mode for AMOLED screens');
    final typographyVis = _shouldShow('App Typography / Font Family', _getFontFamilyLabel(fileManager.fontFamilyOption));
    final appearanceList = [themeModeVis, amoledVis, accentColorVis, cardColorsVis, folderIconVis, typographyVis];

    final customizeShortcutsVis = _shouldShow('Customize Shortcuts', 'Reorder and toggle visibility of category items');
    final sectionOrderVis = _shouldShow('Customize Home Sections', 'Reorder and toggle visibility of home sections');
    final drawerItemsVis = _shouldShow('Customize Drawer', 'Toggle visibility of drawer items');
    final expandDrawerVis = _shouldShow('Expand Storage in Drawer', 'Open Local Storage, Local Storage (SAF) and Remote Storage every time');
    final homeScreenList = [drawerItemsVis, expandDrawerVis, sectionOrderVis, customizeShortcutsVis];

    final backupSettingsVis = _shouldShow('Backup Settings', 'Save all your current settings to NFile/Backups/Settings/');
    final restoreSettingsVis = _shouldShow('Restore Settings', 'Select and restore settings from a JSON backup file');

    final hasAnyMatch = generalStartupList.contains(true) ||
        fileExplorerList.contains(true) ||
        listLayoutList.contains(true) ||
        mediaActionsList.contains(true) ||
        hideActionTextVis ||
        recycleBinList.contains(true) ||
        appearanceList.contains(true) ||
        homeScreenList.contains(true) ||
        backupSettingsVis ||
        restoreSettingsVis;

    return PopScope(
      canPop: !_isSearching,
      onPopInvoked: (didPop) {
        if (didPop) return;
        if (_isSearching) {
          setState(() {
            _isSearching = false;
            _searchQuery = '';
            _searchController.clear();
          });
        }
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
                setState(() {
                  _isSearching = false;
                  _searchQuery = '';
                  _searchController.clear();
                });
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
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.settings_outlined,
                  title: 'General & Behavior',
                  subtitle: 'Default screen, navigation controls, and shortcuts',
                  targetScreen: const GeneralSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.palette_outlined,
                  title: 'Appearance & Themes',
                  subtitle: 'Themes, app icons, folder styles, and typography',
                  targetScreen: const AppearanceSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.folder_open,
                  title: 'File Explorer Options',
                  subtitle: 'Address bar, bottom bar, hidden files, tabs, and drag & drop',
                  targetScreen: const ExplorerSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.text_fields,
                  title: 'List & Layout Styling',
                  subtitle: 'Folder sizes, counts, thumbnails, permissions, and dates',
                  targetScreen: const LayoutSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.image_outlined,
                  title: 'Media Preferences',
                  subtitle: 'Default album view for Images and Videos',
                  targetScreen: const MediaSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.tune,
                  title: 'File Actions & Viewers',
                  subtitle: 'Open actions and default viewers configuration',
                  targetScreen: const ActionsSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.cloud_outlined,
                  title: 'Remote Storage Cache',
                  subtitle: 'Cache frequently used remote files for low-latency access',
                  targetScreen: const RemoteStorageSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.delete_outline,
                  title: 'Recycle Bin',
                  subtitle: 'Recycle bin toggles and auto-delete duration',
                  targetScreen: const TrashSettingsScreen(),
                ),
                _buildCategoryCard(
                  context,
                  theme,
                  icon: Icons.file_upload_outlined,
                  title: 'Backup & Restore',
                  subtitle: 'Backup your settings to a JSON file or restore them',
                  targetScreen: const BackupSettingsScreen(),
                ),
              ] else ...[
                if (!hasAnyMatch) ...[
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
                ] else ...[
                  if (_shouldShowHeader(generalStartupList) || hideActionTextVis || _shouldShowHeader(homeScreenList)) ...[
                    _buildSectionHeader(theme, 'General & Behavior'),
                    if (defaultBrowseVis)
                      SettingsTile(
                        icon: Icons.folder_special_outlined,
                        title: 'Default to Browse Screen',
                        subtitle: 'Directly launch into the Browse storage explorer on app start',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.defaultToBrowseScreen,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleDefaultToBrowseScreen(),
                          ),
                        ),
                        onTap: () => fileManager.toggleDefaultToBrowseScreen(),
                      ),
                    if (rememberLastFolderVis)
                      SettingsTile(
                        icon: Icons.folder_open,
                        title: 'Remember Last Opened Folder',
                        subtitle: 'Open the last folder you browsed when launching the app',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.rememberLastFolder,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleRememberLastFolder(),
                          ),
                        ),
                        onTap: () => fileManager.toggleRememberLastFolder(),
                      ),
                    if (hideNavBarVis)
                      SettingsTile(
                        icon: Icons.android,
                        title: 'Hide Android Navigation Bar',
                        subtitle: 'Hide bottom navigation bar to maximize screen real estate (swiping up displays it)',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.hideNavigationBar,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleHideNavigationBar(),
                          ),
                        ),
                        onTap: () => fileManager.toggleHideNavigationBar(),
                      ),
                    if (disableLeftBackVis)
                      SettingsTile(
                        icon: Icons.gesture,
                        title: 'Prevent Left Back Gesture for Drawer',
                        subtitle: 'Excludes the left edge of the screen from Android system back gestures, making it easier to swipe open the drawer. You can still swipe from the right edge to go back.',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.disableLeftBackGesture,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleDisableLeftBackGesture(),
                          ),
                        ),
                        onTap: () => fileManager.toggleDisableLeftBackGesture(),
                      ),
                    if (exitOptionVis)
                      SettingsTile(
                        icon: Icons.logout_rounded,
                        title: 'App Exit Behavior',
                        subtitle: fileManager.exitOption != 'double_press'
                            ? 'Exit immediately'
                            : 'Double-press back button to exit',
                        onTap: () => _showExitOptionPickerDialog(context, fileManager, theme),
                      ),
                    if (hideActionTextVis)
                      SettingsTile(
                        icon: Icons.label_off_rounded,
                        title: 'Hide Action Bar Text Labels',
                        subtitle: 'Show only icons in selection action bar at bottom of Browse & Media screens',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.hideActionText,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleHideActionText(),
                          ),
                        ),
                        onTap: () => fileManager.toggleHideActionText(),
                      ),
                    if (drawerItemsVis)
                      SettingsTile(
                        icon: Icons.menu_rounded,
                        title: 'Customize Drawer',
                        subtitle: 'Toggle visibility of drawer items',
                        onTap: () => DrawerItemsSheet.show(context, fileManager),
                      ),
                    if (expandDrawerVis)
                      SettingsTile(
                        icon: Icons.unfold_more_rounded,
                        title: 'Expand Storage in Drawer',
                        subtitle: 'Open Local Storage, Local Storage (SAF) and Remote Storage every time',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.expandDrawerStorage,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleExpandDrawerStorage(),
                          ),
                        ),
                        onTap: () => fileManager.toggleExpandDrawerStorage(),
                      ),
                    if (sectionOrderVis)
                      SettingsTile(
                        icon: Icons.home_outlined,
                        title: 'Customize Home Sections',
                        subtitle: 'Reorder and toggle visibility of home sections',
                        onTap: () => HomeSectionsSheet.show(context, fileManager),
                      ),
                    if (customizeShortcutsVis)
                      SettingsTile(
                        icon: Icons.settings_outlined,
                        title: 'Customize Shortcuts',
                        subtitle: 'Reorder and toggle visibility of category items',
                        onTap: () => QuickCategoriesGrid.showCustomizeDialog(context),
                      ),
                  ],
                  if (_shouldShowHeader(appearanceList)) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader(theme, 'Appearance & Themes'),
                    if (themeModeVis)
                      SettingsTile(
                        icon: Icons.brightness_6_outlined,
                        title: 'Theme',
                        subtitle: _getThemeModeLabel(),
                        onTap: () => _showThemeModePickerDialog(context, fileManager, theme),
                      ),
                    // Only meaningful while the app is in dark mode
                    if (amoledVis && theme.brightness == Brightness.dark)
                      SettingsTile(
                        icon: Icons.dark_mode_outlined,
                        title: 'AMOLED Black Mode',
                        subtitle: 'Use pitch black background in Dark Mode for AMOLED screens',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.amoledMode,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleAmoledMode(),
                          ),
                        ),
                        onTap: () => fileManager.toggleAmoledMode(),
                      ),
                    if (accentColorVis)
                      SettingsTile(
                        icon: Icons.palette_outlined,
                        title: 'Accent Color / Dynamic Theme',
                        subtitle: _getAccentColorLabel(fileManager.accentColorOption),
                        onTap: () => _showThemePickerDialog(context, fileManager, theme),
                      ),
                    if (cardColorsVis)
                      SettingsTile(
                        icon: Icons.dashboard_customize_outlined,
                        title: 'Storage Card Colors',
                        subtitle: 'Colors of the Internal, SD card, USB and Remote Storage cards on Home',
                        onTap: () => StorageCardColorsSheet.show(context, fileManager),
                      ),
                    if (folderIconVis)
                      SettingsTile(
                        icon: FileUtils.getFolderIcon(fileManager.folderIconOption),
                        title: 'Folder Icon Style',
                        subtitle: _getFolderIconLabel(fileManager.folderIconOption),
                        onTap: () => _showFolderIconPickerDialog(context, fileManager, theme),
                      ),
                    if (typographyVis)
                      SettingsTile(
                        icon: Icons.text_fields,
                        title: 'App Typography / Font Family',
                        subtitle: _getFontFamilyLabel(fileManager.fontFamilyOption),
                        onTap: () => _showFontFamilyPickerDialog(context, fileManager, theme),
                      ),
                  ],
                  if (_shouldShowHeader(fileExplorerList)) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader(theme, 'File Explorer & Navigation'),
                    if (showAddressBarVis)
                      SettingsTile(
                        icon: Icons.edit_outlined,
                        title: 'Show Address Bar',
                        subtitle: 'Display an editable Windows-Explorer-style address bar at the top of file list',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showAddressBar,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleShowAddressBar(),
                          ),
                        ),
                        onTap: () => fileManager.toggleShowAddressBar(),
                      ),
                    if (showFloatingVis)
                      SettingsTile(
                        icon: Icons.add,
                        title: "Show Floating '+' Button",
                        subtitle: 'Enable quick creation (+) button at bottom of Browse screen',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showFloatingAddButton,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleFloatingAddButton(),
                          ),
                        ),
                        onTap: () => fileManager.toggleFloatingAddButton(),
                      ),
                    if (bottomActionBarVis)
                      SettingsTile(
                        icon: Icons.menu,
                        title: 'Show Bottom Navigation Bar',
                        subtitle: 'Enable bottom action bar on Browse screen',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showBottomActionBar,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleBottomActionBar(),
                          ),
                        ),
                        onTap: () => fileManager.toggleBottomActionBar(),
                      ),
                    if (showHiddenVis)
                      SettingsTile(
                        icon: Icons.folder_open,
                        title: 'Show Hidden Files',
                        subtitle: 'Display system files and folders starting with a dot (.)',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showHiddenFiles,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleHiddenFiles(),
                          ),
                        ),
                        onTap: () => fileManager.toggleHiddenFiles(),
                      ),
                    if (scrollbarVis)
                      SettingsTile(
                        icon: Icons.swap_vert_rounded,
                        title: 'Scrollbar',
                        subtitle: 'Show a scrollbar in folders; hold and drag it to jump through long folders',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showScrollbar,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleShowScrollbar(),
                          ),
                        ),
                        onTap: () => fileManager.toggleShowScrollbar(),
                      ),
                    if (showRestrictedVis)
                      SettingsTile(
                        icon: Icons.lock_outline,
                        title: 'Go Above Storage Root',
                        subtitle: 'Pressing Back at the top of a storage volume continues up into restricted system folders (/storage, /)',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showRestrictedDirectories,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleRestrictedDirectories(),
                          ),
                        ),
                        onTap: () => fileManager.toggleRestrictedDirectories(),
                      ),
                    if (highlightFolderVis)
                      SettingsTile(
                        icon: Icons.palette_outlined,
                        title: 'Highlight Exited Folder',
                        subtitle: 'Briefly flash and scroll to the folder you just exited when going back',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.enableFolderHighlight,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleEnableFolderHighlight(),
                          ),
                        ),
                        onTap: () => fileManager.toggleEnableFolderHighlight(),
                      ),
                    if (multipleTabsVis)
                      SettingsTile(
                        icon: Icons.category_outlined,
                        title: 'Enable Multiple Tabs',
                        warning: fileManager.enableSplitScreen,
                        // (One or the other: off while split screen is on)
                        subtitle: fileManager.enableSplitScreen
                            ? 'Turn off Split Screen to use tabs'
                            : 'Allow opening multiple folders in separate tabs for quick navigation',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.enableMultipleTabs,
                            activeColor: theme.colorScheme.primary,
                            onChanged: fileManager.enableSplitScreen ? null : (_) => fileManager.toggleMultipleTabs(),
                          ),
                        ),
                        onTap: fileManager.enableSplitScreen ? null : () => fileManager.toggleMultipleTabs(),
                      ),
                    if (splitScreenVis)
                      SettingsTile(
                        icon: Icons.splitscreen,
                        title: 'Enable Split Screen',
                        warning: fileManager.enableMultipleTabs,
                        subtitle: fileManager.enableMultipleTabs
                            ? 'Turn off Multiple Tabs to use split screen'
                            : 'Browse two directories side by side and transfer files easily',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.enableSplitScreen,
                            activeColor: theme.colorScheme.primary,
                            onChanged: fileManager.enableMultipleTabs ? null : (_) => fileManager.toggleSplitScreen(),
                          ),
                        ),
                        onTap: fileManager.enableMultipleTabs ? null : () => fileManager.toggleSplitScreen(),
                      ),
                    if (dragDropVis)
                      SettingsTile(
                        icon: Icons.lan_outlined,
                        title: 'Enable Drag & Drop',
                        subtitle: 'Long press and drag folders or files to move them into other folders',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.enableDragDrop,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleEnableDragDrop(),
                          ),
                        ),
                        onTap: () => fileManager.toggleEnableDragDrop(),
                      ),
                    if (confirmDragVis)
                      Padding(
                        padding: const EdgeInsets.only(left: 16.0),
                        child: SettingsTile(
                          icon: Icons.checklist,
                          title: 'Confirm Drag & Drop Actions',
                          subtitle: 'Show options popup (Copy, Move, Archive) when dropping files',
                          trailing: Transform.scale(
                            scale: 0.85,
                            child: Switch(
                              value: fileManager.showDragDropDialog,
                              activeColor: theme.colorScheme.primary,
                              onChanged: (_) => fileManager.toggleShowDragDropDialog(),
                            ),
                          ),
                          onTap: () => fileManager.toggleShowDragDropDialog(),
                        ),
                      ),
                  ],
                  if (_shouldShowHeader(listLayoutList)) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader(theme, 'List & Layout Styling'),
                    if (folderFileCountVis)
                      SettingsTile(
                        icon: Icons.article_outlined,
                        title: 'Show Folder & File Count Header',
                        subtitle: 'Display total folders and files count under storage title bar',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showFolderFileCount,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleFolderFileCount(),
                          ),
                        ),
                        onTap: () => fileManager.toggleFolderFileCount(),
                      ),
                    if (folderContentsVis)
                      SettingsTile(
                        icon: Icons.folder_open,
                        title: 'Show Folder Content Count',
                        subtitle: 'Calculate and display total files and folders inside directory listings',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showFolderContentsCount,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleFolderContentsCount(),
                          ),
                        ),
                        onTap: () => fileManager.toggleFolderContentsCount(),
                      ),
                    if (folderSizesVis)
                      SettingsTile(
                        icon: Icons.article_outlined,
                        title: 'Show Folder Size',
                        subtitle: 'Calculate and display total size of all files inside directories (can affect listing performance)',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showFolderSizes,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleShowFolderSizes(),
                          ),
                        ),
                        onTap: () => fileManager.toggleShowFolderSizes(),
                      ),
                    if (permissionsVis)
                      SettingsTile(
                        icon: Icons.admin_panel_settings_outlined,
                        title: 'Show Permissions',
                        subtitle: 'Show Linux permissions (drwxrwx--x) under each file and folder',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showPermissions,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleShowPermissions(),
                          ),
                        ),
                        onTap: () => fileManager.toggleShowPermissions(),
                      ),
                    if (use24HourVis)
                      SettingsTile(
                        icon: Icons.access_time_rounded,
                        title: 'Use 24-Hour Time Format',
                        subtitle: 'Toggle between 12-hour (AM/PM) and 24-hour time formatting across lists',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.use24HourFormat,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleUse24HourFormat(),
                          ),
                        ),
                        onTap: () => fileManager.toggleUse24HourFormat(),
                      ),
                    if (hideTimeDateVis)
                      SettingsTile(
                        icon: Icons.visibility_off_rounded,
                        title: 'Hide Time & Date from Lists',
                        subtitle: 'Completely hide modification dates and times under files and folders',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.hideTimeAndDate,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleHideTimeAndDate(),
                          ),
                        ),
                        onTap: () => fileManager.toggleHideTimeAndDate(),
                      ),
                    if (mediaPreviewsVis)
                      SettingsTile(
                        icon: Icons.image_outlined,
                        title: 'Show Media Previews',
                        subtitle: 'Display actual image and video thumbnails instead of generic file icons',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.showMediaPreviews,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleMediaPreviews(),
                          ),
                        ),
                        onTap: () => fileManager.toggleMediaPreviews(),
                      ),
                    if (adaptiveNamesVis)
                      SettingsTile(
                        icon: Icons.text_fields,
                        title: 'Wrap Long Filenames',
                        subtitle: 'Allow filenames to wrap 3 lines instead of truncating',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.adaptiveMultiLineNames,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleAdaptiveMultiLineNames(),
                          ),
                        ),
                        onTap: () => fileManager.toggleAdaptiveMultiLineNames(),
                      ),
                    if (hideActionButtonsVis)
                      SettingsTile(
                        icon: Icons.more_vert_rounded,
                        title: 'Hide 3-Dot Action Buttons',
                        subtitle: 'Hide the three-dot option menu button next to folders and files',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: fileManager.hideActionMenuButtons,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleHideActionMenuButtons(),
                          ),
                        ),
                        onTap: () => fileManager.toggleHideActionMenuButtons(),
                      ),
                    if (trailingInfoVis)
                      SettingsTile(
                        icon: Icons.info_outline_rounded,
                        title: 'Show Instead of 3-Dot Button',
                        subtitle: _getTrailingInfoTypeLabel(fileManager.trailingInfoType),
                        onTap: () => _showTrailingInfoTypePickerDialog(context, fileManager, theme),
                      ),
                  ],
                  if (_shouldShowHeader(mediaActionsList)) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader(theme, 'Media & Default Actions'),
                    if (preferFoldersVis)
                      SettingsTile(
                        icon: Icons.folder_outlined,
                        title: 'Default Album Preferred View',
                        subtitle: 'Open Images/Videos categories directly in Folders (Albums) preferred view',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: _preferFolders,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (val) {
                              setState(() {
                                _preferFolders = val;
                              });
                              PreferencesService.savePreferFoldersInMedia(val);
                            },
                          ),
                        ),
                        onTap: () {
                          final val = !_preferFolders;
                          setState(() {
                            _preferFolders = val;
                          });
                          PreferencesService.savePreferFoldersInMedia(val);
                        },
                      ),
                    if (skipDialogVis)
                      SettingsTile(
                        icon: Icons.tune,
                        title: 'Always Show "Open With" Dialog',
                        subtitle: 'Choose the built-in viewer or another app, just once or always',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: !fileManager.skipOpenWithDialog,
                            activeColor: theme.colorScheme.primary,
                            onChanged: (_) => fileManager.toggleSkipOpenWithDialog(),
                          ),
                        ),
                        onTap: () => fileManager.toggleSkipOpenWithDialog(),
                      ),
                    if (resetViewersVis)
                      SettingsTile(
                        icon: Icons.refresh,
                        title: 'Reset Default Apps',
                        subtitle: 'See which apps open each file type by default and clear them',
                        onTap: () => DefaultAppsSheet.show(context),
                      ),
                  ],
                  if (_shouldShowHeader(recycleBinList)) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader(theme, 'Recycle Bin'),
                    if (recycleBinVis)
                      SettingsTile(
                        icon: Icons.delete_outline,
                        title: 'Enable Recycle Bin',
                        subtitle: 'Move deleted files and folders to a hidden Recycle Bin instead of deleting permanently',
                        trailing: Transform.scale(
                          scale: 0.85,
                          child: Switch(
                            value: RecycleBinService.isEnabled(),
                            activeColor: theme.colorScheme.primary,
                            onChanged: (val) {
                              setState(() {
                                RecycleBinService.setEnabled(val);
                              });
                            },
                          ),
                        ),
                        onTap: () {
                          final val = !RecycleBinService.isEnabled();
                          setState(() {
                            RecycleBinService.setEnabled(val);
                          });
                        },
                      ),
                    if (autoDeleteDurationVis)
                      SettingsTile(
                        icon: Icons.access_time_rounded,
                        title: 'Retention Period',
                        subtitle: _getAutoDeleteDaysLabel(RecycleBinService.getAutoDeleteDays()),
                        onTap: () => _showAutoDeleteDaysPickerDialog(context, theme, () {
                          setState(() {});
                        }),
                      ),
                  ],
                  if (_shouldShowHeader([backupSettingsVis, restoreSettingsVis])) ...[
                    const SizedBox(height: 24),
                    _buildSectionHeader(theme, 'Backup & Restore'),
                    if (backupSettingsVis)
                      SettingsTile(
                        icon: Icons.file_upload_outlined,
                        title: 'Backup Settings',
                        subtitle: 'Save all your current settings to NFile/Backups/Settings/',
                        onTap: () => SettingsBackupService.backupSettings(context),
                      ),
                    if (restoreSettingsVis)
                      SettingsTile(
                        icon: Icons.file_download_outlined,
                        title: 'Restore Settings',
                        subtitle: 'Select and restore settings from a JSON backup file',
                        onTap: () async {
                          final pickedPaths = await InternalFilePickerScreen.show(
                            context,
                            rootPath: '/storage/emulated/0',
                            pickDirectory: false,
                          );

                          if (pickedPaths != null && pickedPaths.isNotEmpty) {
                            final selectedPath = pickedPaths.first;
                            if (selectedPath.toLowerCase().endsWith('.json')) {
                              if (context.mounted) {
                                await SettingsBackupService.restoreSettings(context, selectedPath);
                              }
                            } else {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: const Text('Please select a valid .json settings backup file', style: TextStyle(color: Colors.white)),
                                    behavior: SnackBarBehavior.floating,
                                    backgroundColor: theme.colorScheme.error,
                                  ),
                                );
                              }
                            }
                          }
                        },
                      ),
                  ],
                ],
              ],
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
    this.warning = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 3),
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
// Sub-Category Settings Screens
// ----------------------------------------------------

class GeneralSettingsScreen extends StatelessWidget {
  const GeneralSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('General & Behavior'),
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
            SettingsTile(
              icon: Icons.folder_special_outlined,
              title: 'Default to Browse Screen',
              subtitle: 'Directly launch into the Browse storage explorer on app start',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.defaultToBrowseScreen,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleDefaultToBrowseScreen(),
                ),
              ),
              onTap: () => fileManager.toggleDefaultToBrowseScreen(),
            ),
            SettingsTile(
              icon: Icons.folder_open,
              title: 'Remember Last Opened Folder',
              subtitle: 'Open the last folder you browsed when launching the app',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.rememberLastFolder,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleRememberLastFolder(),
                ),
              ),
              onTap: () => fileManager.toggleRememberLastFolder(),
            ),
            SettingsTile(
              icon: Icons.android,
              title: 'Hide Android Navigation Bar',
              subtitle: 'Hide bottom navigation bar to maximize screen real estate (swiping up displays it)',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.hideNavigationBar,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleHideNavigationBar(),
                ),
              ),
              onTap: () => fileManager.toggleHideNavigationBar(),
            ),
            SettingsTile(
              icon: Icons.label_off_rounded,
              title: 'Hide Action Bar Text Labels',
              subtitle: 'Show only icons in selection action bar at bottom of Browse & Media screens',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.hideActionText,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleHideActionText(),
                ),
              ),
              onTap: () => fileManager.toggleHideActionText(),
            ),
            SettingsTile(
              icon: Icons.menu_rounded,
              title: 'Customize Drawer',
              subtitle: 'Toggle visibility of drawer items',
              onTap: () => DrawerItemsSheet.show(context, fileManager),
            ),
            SettingsTile(
              icon: Icons.unfold_more_rounded,
              title: 'Expand Storage in Drawer',
              subtitle: 'Open Local Storage, Local Storage (SAF) and Remote Storage every time',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.expandDrawerStorage,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleExpandDrawerStorage(),
                ),
              ),
              onTap: () => fileManager.toggleExpandDrawerStorage(),
            ),
            SettingsTile(
              icon: Icons.home_outlined,
              title: 'Customize Home Sections',
              subtitle: 'Reorder and toggle visibility of home sections',
              onTap: () => HomeSectionsSheet.show(context, fileManager),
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
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.disableLeftBackGesture,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleDisableLeftBackGesture(),
                ),
              ),
              onTap: () => fileManager.toggleDisableLeftBackGesture(),
            ),
            SettingsTile(
              icon: Icons.logout_rounded,
              title: 'App Exit Behavior',
              subtitle: fileManager.exitOption != 'double_press'
                  ? 'Exit immediately'
                  : 'Double-press back button to exit',
              onTap: () => _showExitOptionPickerDialog(context, fileManager, theme),
            ),
          ],
        ),
      ),
    );
  }
}

class AppearanceSettingsScreen extends StatelessWidget {
  const AppearanceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Appearance & Themes'),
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
            SettingsTile(
              icon: Icons.brightness_6_outlined,
              title: 'Theme',
              subtitle: _getThemeModeLabel(),
              onTap: () => _showThemeModePickerDialog(context, fileManager, theme),
            ),
            // Only meaningful while the app is in dark mode
            if (theme.brightness == Brightness.dark)
              SettingsTile(
                icon: Icons.dark_mode_outlined,
                title: 'AMOLED Black Mode',
                subtitle: 'Use pitch black background in Dark Mode for AMOLED screens',
                trailing: Transform.scale(
                  scale: 0.85,
                  child: Switch(
                    value: fileManager.amoledMode,
                    activeColor: theme.colorScheme.primary,
                    onChanged: (_) => fileManager.toggleAmoledMode(),
                  ),
                ),
                onTap: () => fileManager.toggleAmoledMode(),
              ),
            SettingsTile(
              icon: Icons.palette_outlined,
              title: 'Accent Color / Dynamic Theme',
              subtitle: _getAccentColorLabel(fileManager.accentColorOption),
              onTap: () => _showThemePickerDialog(context, fileManager, theme),
            ),
            SettingsTile(
              icon: Icons.dashboard_customize_outlined,
              title: 'Storage Card Colors',
              subtitle: 'Colors of the Internal, SD card, USB and Remote Storage cards on Home',
              onTap: () => StorageCardColorsSheet.show(context, fileManager),
            ),
            SettingsTile(
              icon: FileUtils.getFolderIcon(fileManager.folderIconOption),
              title: 'Folder Icon Style',
              subtitle: _getFolderIconLabel(fileManager.folderIconOption),
              onTap: () => _showFolderIconPickerDialog(context, fileManager, theme),
            ),
            SettingsTile(
              icon: Icons.text_fields,
              title: 'App Typography / Font Family',
              subtitle: _getFontFamilyLabel(fileManager.fontFamilyOption),
              onTap: () => _showFontFamilyPickerDialog(context, fileManager, theme),
            ),
          ],
        ),
      ),
    );
  }
}

class ExplorerSettingsScreen extends StatelessWidget {
  const ExplorerSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('File Explorer Options'),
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
            SettingsTile(
              icon: Icons.edit_outlined,
              title: 'Show Address Bar',
              subtitle: 'Display an editable Windows-Explorer-style address bar at the top of file list',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showAddressBar,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleShowAddressBar(),
                ),
              ),
              onTap: () => fileManager.toggleShowAddressBar(),
            ),
            SettingsTile(
              icon: Icons.add,
              title: "Show Floating '+' Button",
              subtitle: 'Enable quick creation (+) button at bottom of Browse screen',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showFloatingAddButton,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleFloatingAddButton(),
                ),
              ),
              onTap: () => fileManager.toggleFloatingAddButton(),
            ),
            SettingsTile(
              icon: Icons.menu,
              title: 'Show Bottom Navigation Bar',
              subtitle: 'Enable bottom action bar on Browse screen',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showBottomActionBar,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleBottomActionBar(),
                ),
              ),
              onTap: () => fileManager.toggleBottomActionBar(),
            ),
            SettingsTile(
              icon: Icons.folder_open,
              title: 'Show Hidden Files',
              subtitle: 'Display system files and folders starting with a dot (.)',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showHiddenFiles,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleHiddenFiles(),
                ),
              ),
              onTap: () => fileManager.toggleHiddenFiles(),
            ),
            SettingsTile(
              icon: Icons.swap_vert_rounded,
              title: 'Scrollbar',
              subtitle: 'Show a scrollbar in folders; hold and drag it to jump through long folders',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showScrollbar,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleShowScrollbar(),
                ),
              ),
              onTap: () => fileManager.toggleShowScrollbar(),
            ),
            SettingsTile(
              icon: Icons.lock_outline,
              title: 'Go Above Storage Root',
              subtitle: 'Pressing Back at the top of a storage volume continues up into restricted system folders (/storage, /)',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showRestrictedDirectories,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleRestrictedDirectories(),
                ),
              ),
              onTap: () => fileManager.toggleRestrictedDirectories(),
            ),
            SettingsTile(
              icon: Icons.palette_outlined,
              title: 'Highlight Exited Folder',
              subtitle: 'Briefly flash and scroll to the folder you just exited when going back',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.enableFolderHighlight,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleEnableFolderHighlight(),
                ),
              ),
              onTap: () => fileManager.toggleEnableFolderHighlight(),
            ),
            SettingsTile(
              icon: Icons.category_outlined,
              title: 'Enable Multiple Tabs',
              warning: fileManager.enableSplitScreen,
              // (One or the other: off while split screen is on)
              subtitle: fileManager.enableSplitScreen
                  ? 'Turn off Split Screen to use tabs'
                  : 'Allow opening multiple folders in separate tabs for quick navigation',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.enableMultipleTabs,
                  activeColor: theme.colorScheme.primary,
                  onChanged: fileManager.enableSplitScreen ? null : (_) => fileManager.toggleMultipleTabs(),
                ),
              ),
              onTap: fileManager.enableSplitScreen ? null : () => fileManager.toggleMultipleTabs(),
            ),
            SettingsTile(
              icon: Icons.splitscreen,
              title: 'Enable Split Screen',
              warning: fileManager.enableMultipleTabs,
              subtitle: fileManager.enableMultipleTabs
                  ? 'Turn off Multiple Tabs to use split screen'
                  : 'Browse two directories side by side and transfer files easily',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.enableSplitScreen,
                  activeColor: theme.colorScheme.primary,
                  onChanged: fileManager.enableMultipleTabs ? null : (_) => fileManager.toggleSplitScreen(),
                ),
              ),
              onTap: fileManager.enableMultipleTabs ? null : () => fileManager.toggleSplitScreen(),
            ),
            SettingsTile(
              icon: Icons.lan_outlined,
              title: 'Enable Drag & Drop',
              subtitle: 'Long press and drag folders or files to move them into other folders',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.enableDragDrop,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleEnableDragDrop(),
                ),
              ),
              onTap: () => fileManager.toggleEnableDragDrop(),
            ),
            if (fileManager.enableDragDrop)
              Padding(
                padding: const EdgeInsets.only(left: 16.0),
                child: SettingsTile(
                  icon: Icons.checklist,
                  title: 'Confirm Drag & Drop Actions',
                  subtitle: 'Show options popup (Copy, Move, Archive) when dropping files',
                  trailing: Transform.scale(
                    scale: 0.85,
                    child: Switch(
                      value: fileManager.showDragDropDialog,
                      activeColor: theme.colorScheme.primary,
                      onChanged: (_) => fileManager.toggleShowDragDropDialog(),
                    ),
                  ),
                  onTap: () => fileManager.toggleShowDragDropDialog(),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class LayoutSettingsScreen extends StatelessWidget {
  const LayoutSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('List & Layout Styling'),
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
            SettingsTile(
              icon: Icons.article_outlined,
              title: 'Show Folder & File Count Header',
              subtitle: 'Display total folders and files count under storage title bar',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showFolderFileCount,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleFolderFileCount(),
                ),
              ),
              onTap: () => fileManager.toggleFolderFileCount(),
            ),
            SettingsTile(
              icon: Icons.folder_open,
              title: 'Show Folder Content Count',
              subtitle: 'Calculate and display total files and folders inside directory listings',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showFolderContentsCount,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleFolderContentsCount(),
                ),
              ),
              onTap: () => fileManager.toggleFolderContentsCount(),
            ),
            SettingsTile(
              icon: Icons.article_outlined,
              title: 'Show Folder Size',
              subtitle: 'Calculate and display total size of all files inside directories (can affect listing performance)',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showFolderSizes,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleShowFolderSizes(),
                ),
              ),
              onTap: () => fileManager.toggleShowFolderSizes(),
            ),
            SettingsTile(
              icon: Icons.admin_panel_settings_outlined,
              title: 'Show Permissions',
              subtitle: 'Show Linux permissions (drwxrwx--x) under each file and folder',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showPermissions,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleShowPermissions(),
                ),
              ),
              onTap: () => fileManager.toggleShowPermissions(),
            ),
            SettingsTile(
              icon: Icons.access_time_rounded,
              title: 'Use 24-Hour Time Format',
              subtitle: 'Toggle between 12-hour (AM/PM) and 24-hour time formatting across lists',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.use24HourFormat,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleUse24HourFormat(),
                ),
              ),
              onTap: () => fileManager.toggleUse24HourFormat(),
            ),
            SettingsTile(
              icon: Icons.visibility_off_rounded,
              title: 'Hide Time & Date from Lists',
              subtitle: 'Completely hide modification dates and times under files and folders',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.hideTimeAndDate,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleHideTimeAndDate(),
                ),
              ),
              onTap: () => fileManager.toggleHideTimeAndDate(),
            ),
            SettingsTile(
              icon: Icons.image_outlined,
              title: 'Show Media Previews',
              subtitle: 'Display actual image and video thumbnails instead of generic file icons',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.showMediaPreviews,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleMediaPreviews(),
                ),
              ),
              onTap: () => fileManager.toggleMediaPreviews(),
            ),
            SettingsTile(
              icon: Icons.text_fields,
              title: 'Wrap Long Filenames',
              subtitle: 'Allow filenames to wrap 3 lines instead of truncating',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.adaptiveMultiLineNames,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleAdaptiveMultiLineNames(),
                ),
              ),
              onTap: () => fileManager.toggleAdaptiveMultiLineNames(),
            ),
            SettingsTile(
              icon: Icons.more_vert_rounded,
              title: 'Hide 3-Dot Action Buttons',
              subtitle: 'Hide the three-dot option menu button next to folders and files',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: fileManager.hideActionMenuButtons,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleHideActionMenuButtons(),
                ),
              ),
              onTap: () => fileManager.toggleHideActionMenuButtons(),
            ),
            if (fileManager.hideActionMenuButtons)
              SettingsTile(
                icon: Icons.info_outline_rounded,
                title: 'Show Instead of 3-Dot Button',
                subtitle: _getTrailingInfoTypeLabel(fileManager.trailingInfoType),
                onTap: () => _showTrailingInfoTypePickerDialog(context, fileManager, theme),
              ),
          ],
        ),
      ),
    );
  }
}

class MediaSettingsScreen extends StatefulWidget {
  const MediaSettingsScreen({super.key});

  @override
  State<MediaSettingsScreen> createState() => _MediaSettingsScreenState();
}

class _MediaSettingsScreenState extends State<MediaSettingsScreen> {
  bool _preferFolders = false;

  @override
  void initState() {
    super.initState();
    _preferFolders = PreferencesService.getPreferFoldersInMedia();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Media Preferences'),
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
            SettingsTile(
              icon: Icons.folder_outlined,
              title: 'Default Album Preferred View',
              subtitle: 'Open Images/Videos categories directly in Folders (Albums) preferred view',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: _preferFolders,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (val) {
                    setState(() {
                      _preferFolders = val;
                    });
                    PreferencesService.savePreferFoldersInMedia(val);
                  },
                ),
              ),
              onTap: () {
                final val = !_preferFolders;
                setState(() {
                  _preferFolders = val;
                });
                PreferencesService.savePreferFoldersInMedia(val);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class ActionsSettingsScreen extends StatelessWidget {
  const ActionsSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileManager = context.watch<FileManagerProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('File Actions & Viewers'),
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
            SettingsTile(
              icon: Icons.tune,
              title: 'Always Show "Open With" Dialog',
              subtitle: 'Choose the built-in viewer or another app, just once or always',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: !fileManager.skipOpenWithDialog,
                  activeColor: theme.colorScheme.primary,
                  onChanged: (_) => fileManager.toggleSkipOpenWithDialog(),
                ),
              ),
              onTap: () => fileManager.toggleSkipOpenWithDialog(),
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
                subtitle: fileManager.isBuiltInViewerEnabled(v.$1)
                    ? '${v.$4} open in File Manager'
                    : '${v.$4} open with another app ("Open with")',
                trailing: Transform.scale(
                  scale: 0.85,
                  child: Switch(
                    value: fileManager.isBuiltInViewerEnabled(v.$1),
                    activeColor: theme.colorScheme.primary,
                    onChanged: (val) => fileManager.setBuiltInViewerEnabled(v.$1, val),
                  ),
                ),
                onTap: () => fileManager.setBuiltInViewerEnabled(v.$1, !fileManager.isBuiltInViewerEnabled(v.$1)),
              ),
            SettingsTile(
              icon: Icons.refresh,
              title: 'Reset Default Apps',
              subtitle: 'See which apps open each file type by default and clear them',
              onTap: () => DefaultAppsSheet.show(context),
            ),
          ],
        ),
      ),
    );
  }
}

class TrashSettingsScreen extends StatefulWidget {
  const TrashSettingsScreen({super.key});

  @override
  State<TrashSettingsScreen> createState() => _TrashSettingsScreenState();
}

class _TrashSettingsScreenState extends State<TrashSettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Recycle Bin'),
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
            SettingsTile(
              icon: Icons.delete_outline,
              title: 'Enable Recycle Bin',
              subtitle: 'Move deleted files and folders to a hidden Recycle Bin instead of deleting permanently',
              trailing: Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: RecycleBinService.isEnabled(),
                  activeColor: theme.colorScheme.primary,
                  onChanged: (val) {
                    setState(() {
                      RecycleBinService.setEnabled(val);
                    });
                  },
                ),
              ),
              onTap: () {
                final val = !RecycleBinService.isEnabled();
                setState(() {
                  RecycleBinService.setEnabled(val);
                });
              },
            ),
            if (RecycleBinService.isEnabled())
              SettingsTile(
                icon: Icons.access_time_rounded,
                title: 'Retention Period',
                subtitle: _getAutoDeleteDaysLabel(RecycleBinService.getAutoDeleteDays()),
                onTap: () => _showAutoDeleteDaysPickerDialog(context, theme, () {
                  setState(() {});
                }),
              ),
          ],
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
        title: const Text('Remote Storage Cache'),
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
