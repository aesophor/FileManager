import 'dart:convert';
import 'package:flutter/material.dart';
import '../core/catppuccin.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/file_manager_provider.dart';
import '../models/custom_shortcut_model.dart';

class PreferencesService {
  static const String _keyThemeMode = 'theme_mode';
  static const String _keyShowHiddenFiles = 'show_hidden_files';
  static const String _keyShowFloatingAddButton = 'show_floating_add_button';
  static const String _keyDefaultToBrowseScreen = 'default_to_browse_screen';
  static const String _keyIsGridView = 'is_grid_view';
  static const String _keyIconScale = 'icon_scale';
  static const String _keyItemPaddingMultiplier = 'item_padding_multiplier'; // legacy, pre-rescale
  static const String _keyItemPaddingSetting = 'item_padding_setting';
  static const String _keySortType = 'sort_type';
  static const String _keyCategoryOrder = 'category_order';
  static const String _keyActiveCategories = 'active_categories';
  static const String _keyShowFolderFileCount = 'show_folder_file_count';
  static const String _keyShowBottomActionBar = 'show_bottom_action_bar';
  static const String _keyEnableMultipleTabs = 'enable_multiple_tabs';
  static const String _keyEnableSplitScreen = 'enable_split_screen';
  static const String _keyShowAddressBar = 'show_address_bar';
  static const String _keyAmoledMode = 'amoled_mode';
  static const String _keyFolderSortTypes = 'folder_sort_types';
  static const String _keyHideActionText = 'hide_action_text';
  static const String _keyRememberLastFolder = 'remember_last_folder';
  static const String _keyTrailingInfoType = 'trailing_info_type';
  static const String _keyExitOption = 'exit_option';

  static SharedPreferences? _prefs;

  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    // The Google Drive (Experimental) toggle is gone; drop its stored value
    await _prefs?.remove('experimental_google_drive');
  }

  // --- Theme Mode ---
  static ThemeMode getThemeMode() {
    final str = _prefs?.getString(_keyThemeMode) ?? 'system';
    if (str == 'light') return ThemeMode.light;
    if (str == 'dark') return ThemeMode.dark;
    return ThemeMode.system;
  }

  static Future<void> saveThemeMode(ThemeMode mode) async {
    String str = 'system';
    if (mode == ThemeMode.light) str = 'light';
    if (mode == ThemeMode.dark) str = 'dark';
    await _prefs?.setString(_keyThemeMode, str);
  }

  // --- Amoled Mode ---
  static bool getAmoledMode() {
    return _prefs?.getBool(_keyAmoledMode) ?? false;
  }

  static Future<void> saveAmoledMode(bool val) async {
    await _prefs?.setBool(_keyAmoledMode, val);
  }

  // --- File Manager Settings ---
  static bool getDefaultToBrowseScreen() {
    return _prefs?.getBool(_keyDefaultToBrowseScreen) ?? false;
  }

  static Future<void> saveDefaultToBrowseScreen(bool val) async {
    await _prefs?.setBool(_keyDefaultToBrowseScreen, val);
  }

  static bool getRememberLastFolder() {
    return _prefs?.getBool(_keyRememberLastFolder) ?? false;
  }

  static Future<void> saveRememberLastFolder(bool val) async {
    await _prefs?.setBool(_keyRememberLastFolder, val);
  }

  // Back past a volume's top folder continues into restricted system folders (/storage, /)
  /// Home storage card color per kind ('internal', 'sd', 'usb', 'remote'); null = default.
  static int? getCardColor(String kind) => _prefs?.getInt('card_color_$kind');

  static List<String>? getHomeSectionOrder() => _prefs?.getStringList('home_section_order');

  /// Null until the user changes it, so the caller's default applies.
  static List<String>? getHiddenHomeSections() => _prefs?.getStringList('home_hidden_sections');

  static Future<void> saveHiddenHomeSections(List<String> hidden) async {
    await _prefs?.setStringList('home_hidden_sections', hidden);
  }

  /// Settings > Customize Drawer: drawer entries turned off.
  static List<String> getHiddenDrawerItems() => _prefs?.getStringList('drawer_hidden_items') ?? const [];

  static Future<void> saveHiddenDrawerItems(List<String> hidden) async {
    await _prefs?.setStringList('drawer_hidden_items', hidden);
  }

  static Future<void> saveHomeSectionOrder(List<String> order) async {
    await _prefs?.setStringList('home_section_order', order);
  }

  static Future<void> saveCardColor(String kind, int? argb) async {
    if (argb == null) {
      await _prefs?.remove('card_color_$kind');
    } else {
      await _prefs?.setInt('card_color_$kind', argb);
    }
  }

  /// Home sections folded away under their title ('recents', 'categories').
  static List<String> getCollapsedHomeSections() => _prefs?.getStringList('home_collapsed_sections') ?? const [];

  static Future<void> saveCollapsedHomeSections(List<String> ids) async {
    await _prefs?.setStringList('home_collapsed_sections', ids);
  }

  static bool getShowScrollbar() => _prefs?.getBool('show_scrollbar') ?? true;

  static Future<void> saveShowScrollbar(bool val) async {
    await _prefs?.setBool('show_scrollbar', val);
  }

  static bool getExpandDrawerStorage() => _prefs?.getBool('expand_drawer_storage') ?? false;

  static Future<void> saveExpandDrawerStorage(bool val) async {
    await _prefs?.setBool('expand_drawer_storage', val);
  }

  static bool getShowPermissions() => _prefs?.getBool('show_permissions') ?? false;

  static Future<void> saveShowPermissions(bool val) async {
    await _prefs?.setBool('show_permissions', val);
  }

  static bool getShowRestrictedDirectories() => _prefs?.getBool('show_restricted_directories') ?? false;

  static Future<void> saveShowRestrictedDirectories(bool val) async {
    await _prefs?.setBool('show_restricted_directories', val);
  }

  static bool getShowHiddenFiles() {
    return _prefs?.getBool(_keyShowHiddenFiles) ?? false;
  }

  static Future<void> saveShowHiddenFiles(bool val) async {
    await _prefs?.setBool(_keyShowHiddenFiles, val);
  }

  static bool getShowFloatingAddButton() {
    return _prefs?.getBool(_keyShowFloatingAddButton) ?? false;
  }

  static Future<void> saveShowFloatingAddButton(bool val) async {
    await _prefs?.setBool(_keyShowFloatingAddButton, val);
  }

  static bool getShowFolderFileCount() {
    return _prefs?.getBool(_keyShowFolderFileCount) ?? false;
  }

  static Future<void> saveShowFolderFileCount(bool val) async {
    await _prefs?.setBool(_keyShowFolderFileCount, val);
  }

  static bool getShowBottomActionBar() {
    return _prefs?.getBool(_keyShowBottomActionBar) ?? false;
  }

  static Future<void> saveShowBottomActionBar(bool val) async {
    await _prefs?.setBool(_keyShowBottomActionBar, val);
  }


  static const String _keyShowMediaPreviews = 'show_media_previews';

  static bool getShowMediaPreviews() {
    return _prefs?.getBool(_keyShowMediaPreviews) ?? true;
  }

  static Future<void> saveShowMediaPreviews(bool val) async {
    await _prefs?.setBool(_keyShowMediaPreviews, val);
  }

  static bool getEnableMultipleTabs() {
    return _prefs?.getBool(_keyEnableMultipleTabs) ?? false;
  }

  static Future<void> saveEnableMultipleTabs(bool val) async {
    await _prefs?.setBool(_keyEnableMultipleTabs, val);
  }

  static bool getEnableSplitScreen() {
    return _prefs?.getBool(_keyEnableSplitScreen) ?? false;
  }

  static Future<void> saveEnableSplitScreen(bool val) async {
    await _prefs?.setBool(_keyEnableSplitScreen, val);
  }

  static bool getIsGridView() {
    return _prefs?.getBool(_keyIsGridView) ?? false;
  }

  static Future<void> saveIsGridView(bool val) async {
    await _prefs?.setBool(_keyIsGridView, val);
  }

  static double getIconScale() {
    return _prefs?.getDouble(_keyIconScale) ?? 1.0;
  }

  static Future<void> saveIconScale(double val) async {
    await _prefs?.setDouble(_keyIconScale, val);
  }

  /// Item padding slider value (100% = default). The scale was halved, so the
  /// old setting is migrated: old 50% -> new 100%.
  static double getItemPaddingSetting() {
    final current = _prefs?.getDouble(_keyItemPaddingSetting);
    if (current != null) return current;
    final legacy = _prefs?.getDouble(_keyItemPaddingMultiplier);
    if (legacy != null) return (legacy * 2).clamp(0.4, 2.0).toDouble();
    return 1.0;
  }

  static Future<void> saveItemPaddingSetting(double val) async {
    await _prefs?.setDouble(_keyItemPaddingSetting, val);
  }

  static FileSortType getSortType() {
    final index = _prefs?.getInt(_keySortType) ?? 0;
    if (index >= 0 && index < FileSortType.values.length) {
      return FileSortType.values[index];
    }
    return FileSortType.nameAsc;
  }

  static Future<void> saveSortType(FileSortType type) async {
    await _prefs?.setInt(_keySortType, type.index);
  }

  static Map<String, FileSortType> getFolderSortTypes() {
    final str = _prefs?.getString(_keyFolderSortTypes);
    if (str == null) return {};
    try {
      final map = jsonDecode(str) as Map<String, dynamic>;
      return map.map((key, value) {
        final idx = value as int;
        if (idx >= 0 && idx < FileSortType.values.length) {
          return MapEntry(key, FileSortType.values[idx]);
        }
        return MapEntry(key, FileSortType.nameAsc);
      });
    } catch (e) {
      debugPrint('Error loading folder sort types: $e');
      return {};
    }
  }

  static Future<void> saveFolderSortTypes(Map<String, FileSortType> map) async {
    final jsonMap = map.map((key, value) => MapEntry(key, value.index));
    await _prefs?.setString(_keyFolderSortTypes, jsonEncode(jsonMap));
  }

  // --- Home Screen Shortcuts ---
  static List<String>? getCategoryOrder() {
    return _prefs?.getStringList(_keyCategoryOrder);
  }

  static Future<void> saveCategoryOrder(List<String> list) async {
    await _prefs?.setStringList(_keyCategoryOrder, list);
  }

  static List<String>? getActiveCategories() {
    return _prefs?.getStringList(_keyActiveCategories);
  }

  static Future<void> saveActiveCategories(List<String> list) async {
    await _prefs?.setStringList(_keyActiveCategories, list);
  }

  static int getCategoryCount(String category) {
    return _prefs?.getInt('cat_count_$category') ?? 0;
  }

  static Future<void> saveCategoryCount(String category, int count) async {
    await _prefs?.setInt('cat_count_$category', count);
  }

  static const String _keyCustomShortcuts = 'custom_shortcuts';

  static List<CustomShortcutModel>? getCustomShortcuts() {
    final str = _prefs?.getString(_keyCustomShortcuts);
    if (str == null) return null;
    try {
      final list = jsonDecode(str) as List;
      return list.map((e) => CustomShortcutModel.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveCustomShortcuts(List<CustomShortcutModel> list) async {
    final str = jsonEncode(list.map((e) => e.toJson()).toList());
    await _prefs?.setString(_keyCustomShortcuts, str);
  }

  static const String _keyPinnedFolderShortcuts = 'pinned_folder_shortcuts';

  static List<CustomShortcutModel> getPinnedFolderShortcuts() {
    final str = _prefs?.getString(_keyPinnedFolderShortcuts);
    if (str == null) return [];
    try {
      final list = jsonDecode(str) as List;
      return list.map((e) => CustomShortcutModel.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> savePinnedFolderShortcuts(List<CustomShortcutModel> list) async {
    final str = jsonEncode(list.map((e) => e.toJson()).toList());
    await _prefs?.setString(_keyPinnedFolderShortcuts, str);
  }

  static const String _keyAccentColor = 'accent_color';
  static const String _keyFontFamily = 'font_family';

  static String getAccentColor() {
    return _prefs?.getString(_keyAccentColor) ?? 'cat_blue';
  }

  static Future<void> saveAccentColor(String val) async {
    await _prefs?.setString(_keyAccentColor, val);
  }

  static String getFontFamily() {
    // Only 'default' (system font) and 'custom' (user-imported) remain; old presets fall back to default
    return _prefs?.getString(_keyFontFamily) == 'custom' ? 'custom' : 'default';
  }

  static Future<void> saveFontFamily(String val) async {
    await _prefs?.setString(_keyFontFamily, val);
  }

  /// Accent color for an Accent Color option: a Catppuccin color, Mocha in dark
  /// mode and Latte in light mode (older keys map to the nearest one).
  static Color getSeedColor(String name, {required bool dark}) {
    final c = Catppuccin.byKey(name) ?? Catppuccin.byKey('cat_blue')!;
    return dark ? c.mocha : c.latte;
  }

  static const String _keyFolderIconStyle = 'folder_icon_style';

  static String getFolderIconStyle() {
    return _prefs?.getString(_keyFolderIconStyle) ?? 'solid';
  }

  static Future<void> saveFolderIconStyle(String val) async {
    await _prefs?.setString(_keyFolderIconStyle, val);
  }


  // --- Preferred Media Category default view & Open With preferences ---
  static const String _keyPreferFoldersInMedia = 'prefer_folders_in_media';
  static const String _keyHideNavigationBar = 'hide_navigation_bar';
  static const String _keyDefaultOpenActionPrefix = 'default_open_action_';
  static const String _keySkipOpenWithDialog = 'skip_open_with_dialog';

  static const String _keyRemoteCacheEnabled = 'remote_cache_enabled';

  /// Settings > Remote File Cache > Cache Remote Files: off, every open
  /// downloads the file again and only the last opened copy is kept.
  static bool getRemoteCacheEnabled() => _prefs?.getBool(_keyRemoteCacheEnabled) ?? true;

  static Future<void> saveRemoteCacheEnabled(bool enabled) async {
    await _prefs?.setBool(_keyRemoteCacheEnabled, enabled);
  }

  static const String _keyRemoteCacheOffTypes = 'remote_cache_off_types';

  /// Settings > Remote File Cache > Storage Types: connection types
  /// ('LAN/SMB', 'FTP', 'SFTP', 'WebDav', 'GDrive') whose files aren't cached
  /// (as with Cache Remote Files off). All are cached by default. (Android
  /// folders, 'saf', never are.)
  static bool getRemoteCacheTypeEnabled(String type) =>
      !(_prefs?.getStringList(_keyRemoteCacheOffTypes) ?? const <String>[]).contains(type);

  static Future<void> saveRemoteCacheTypeEnabled(String type, bool enabled) async {
    final off = {...?_prefs?.getStringList(_keyRemoteCacheOffTypes)};
    enabled ? off.remove(type) : off.add(type);
    await _prefs?.setStringList(_keyRemoteCacheOffTypes, off.toList()..sort());
  }

  static const String _keyAutoUpdate = 'auto_update';
  static const String lastUpdateCheckKey = 'last_update_check';

  /// About › ⋮ › Automatic update: check for a new version once a day (off by default).
  static bool getAutoUpdate() => _prefs?.getBool(_keyAutoUpdate) ?? false;

  static Future<void> saveAutoUpdate(bool on) async {
    await _prefs?.setBool(_keyAutoUpdate, on);
  }

  static DateTime? getLastUpdateCheck() {
    final ms = _prefs?.getInt(lastUpdateCheckKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static Future<void> saveLastUpdateCheck(DateTime t) async {
    await _prefs?.setInt(lastUpdateCheckKey, t.millisecondsSinceEpoch);
  }

  static const String settingsBackupDirKey = 'settings_backup_dir';
  static const String defaultSettingsBackupDir = '/storage/emulated/0';

  /// Settings > Backup & Restore > Backup Settings: the folder backups are
  /// saved to (the one picked last time).
  static String getSettingsBackupDir() => _prefs?.getString(settingsBackupDirKey) ?? defaultSettingsBackupDir;

  static Future<void> saveSettingsBackupDir(String dir) async {
    await _prefs?.setString(settingsBackupDirKey, dir);
  }

  static const String _keyRemoteCacheLimitMB = 'remote_cache_limit_mb';

  /// Settings > Remote File Cache > Cache Size: MB of downloaded remote files
  /// kept for reopening (least recently used go first). 0 keeps only the last one.
  static int getRemoteCacheLimitMB() => _prefs?.getInt(_keyRemoteCacheLimitMB) ?? 5120; // 5 GB

  static const String _keyRemoteCacheRetentionDays = 'remote_cache_retention_days';

  /// Settings > Remote File Cache > Retention Period: cached files not opened
  /// for this many days are deleted. 0: kept until the size limit needs room.
  static int getRemoteCacheRetentionDays() => _prefs?.getInt(_keyRemoteCacheRetentionDays) ?? 0;

  static Future<void> saveRemoteCacheRetentionDays(int days) async {
    await _prefs?.setInt(_keyRemoteCacheRetentionDays, days);
  }

  static Future<void> saveRemoteCacheLimitMB(int mb) async {
    await _prefs?.setInt(_keyRemoteCacheLimitMB, mb);
  }

  static bool getPreferFoldersInMedia() {
    return _prefs?.getBool(_keyPreferFoldersInMedia) ?? false;
  }

  static Future<void> savePreferFoldersInMedia(bool val) async {
    await _prefs?.setBool(_keyPreferFoldersInMedia, val);
  }

  static bool getHideNavigationBar() {
    return _prefs?.getBool(_keyHideNavigationBar) ?? false;
  }

  static Future<void> saveHideNavigationBar(bool val) async {
    await _prefs?.setBool(_keyHideNavigationBar, val);
  }

  static bool getSkipOpenWithDialog() {
    return _prefs?.getBool(_keySkipOpenWithDialog) ?? false;
  }

  static Future<void> saveSkipOpenWithDialog(bool val) async {
    await _prefs?.setBool(_keySkipOpenWithDialog, val);
  }

  /// Built-in viewer toggles: kind is 'text', 'pdf', 'image', 'audio' or 'video'.
  /// When off, files of that kind open in Android's "Open with" chooser instead.
  static bool getBuiltInViewerEnabled(String kind) {
    return _prefs?.getBool('builtin_viewer_$kind') ?? true;
  }

  static Future<void> saveBuiltInViewerEnabled(String kind, bool enabled) async {
    await _prefs?.setBool('builtin_viewer_$kind', enabled);
  }

  static String? getDefaultOpenAction(String ext) {
    final sanitizedExt = ext.toLowerCase().replaceAll('.', '');
    return _prefs?.getString('$_keyDefaultOpenActionPrefix$sanitizedExt');
  }

  static Future<void> saveDefaultOpenAction(String ext, String action) async {
    final sanitizedExt = ext.toLowerCase().replaceAll('.', '');
    await _prefs?.setString('$_keyDefaultOpenActionPrefix$sanitizedExt', action);
  }

  // --- File Manager's own "Always" choices from its Open with chooser ---
  // Value: 'builtin' or 'package|activity|label'. Key per lowercase extension.
  static const String _keyDefaultAppPrefix = 'default_app_';

  static String? getDefaultApp(String ext) =>
      _prefs?.getString('$_keyDefaultAppPrefix${ext.toLowerCase().replaceAll('.', '')}');

  static Future<void> saveDefaultApp(String ext, String value) async {
    await _prefs?.setString('$_keyDefaultAppPrefix${ext.toLowerCase().replaceAll('.', '')}', value);
  }

  static Future<void> clearDefaultApp(String ext) async {
    await _prefs?.remove('$_keyDefaultAppPrefix${ext.toLowerCase().replaceAll('.', '')}');
  }

  /// extension (no dot) -> saved value
  static Map<String, String> getAllDefaultApps() {
    final out = <String, String>{};
    for (final k in _prefs?.getKeys() ?? <String>{}) {
      if (!k.startsWith(_keyDefaultAppPrefix)) continue;
      final v = _prefs?.getString(k);
      if (v != null) out[k.substring(_keyDefaultAppPrefix.length)] = v;
    }
    return out;
  }

  static bool getPdfResetDone() {
    return _prefs?.getBool('pdf_reset_done_v1') ?? false;
  }

  static Future<void> savePdfResetDone() async {
    await _prefs?.setBool('pdf_reset_done_v1', true);
  }

  static Future<void> clearAllDefaultOpenActions() async {
    final keys = _prefs?.getKeys() ?? {};
    final keysToRemove = keys.where((k) => k.startsWith(_keyDefaultOpenActionPrefix)).toList();
    for (final key in keysToRemove) {
      await _prefs?.remove(key);
    }
  }

  // --- Address Bar Settings ---
  static bool getShowAddressBar() {
    return _prefs?.getBool(_keyShowAddressBar) ?? false;
  }

  static Future<void> saveShowAddressBar(bool val) async {
    await _prefs?.setBool(_keyShowAddressBar, val);
  }

  static const String _keyShowRecentFiles = 'show_recent_files';
  static const String _keyEnableFolderHighlight = 'enable_folder_highlight';

  static bool getShowRecentFiles() {
    return _prefs?.getBool(_keyShowRecentFiles) ?? true;
  }

  static Future<void> saveShowRecentFiles(bool val) async {
    await _prefs?.setBool(_keyShowRecentFiles, val);
  }

  static bool getEnableFolderHighlight() {
    return _prefs?.getBool(_keyEnableFolderHighlight) ?? false;
  }

  static Future<void> saveEnableFolderHighlight(bool val) async {
    await _prefs?.setBool(_keyEnableFolderHighlight, val);
  }

  static const String _keyEnableDragDrop = 'enable_drag_drop';
  static const String _keyShowDragDropDialog = 'show_drag_drop_dialog';

  static bool getEnableDragDrop() {
    return _prefs?.getBool(_keyEnableDragDrop) ?? false;
  }

  static Future<void> saveEnableDragDrop(bool val) async {
    await _prefs?.setBool(_keyEnableDragDrop, val);
  }

  static bool getShowDragDropDialog() {
    return _prefs?.getBool(_keyShowDragDropDialog) ?? true;
  }

  static Future<void> saveShowDragDropDialog(bool val) async {
    await _prefs?.setBool(_keyShowDragDropDialog, val);
  }

  static const String _keyUse24HourFormat = 'use_24_hour_format';
  static const String _keyHideTimeAndDate = 'hide_time_and_date';
  static const String _keyShowFolderContentsCount = 'show_folder_contents_count';

  static bool getUse24HourFormat() {
    return _prefs?.getBool(_keyUse24HourFormat) ?? false;
  }

  static Future<void> saveUse24HourFormat(bool val) async {
    await _prefs?.setBool(_keyUse24HourFormat, val);
  }

  static bool getHideTimeAndDate() {
    return _prefs?.getBool(_keyHideTimeAndDate) ?? false;
  }

  static Future<void> saveHideTimeAndDate(bool val) async {
    await _prefs?.setBool(_keyHideTimeAndDate, val);
  }

  static bool getShowFolderContentsCount() {
    return _prefs?.getBool(_keyShowFolderContentsCount) ?? false;
  }

  static Future<void> saveShowFolderContentsCount(bool val) async {
    await _prefs?.setBool(_keyShowFolderContentsCount, val);
  }

  static const String _keyShowFolderSizes = 'show_folder_sizes';

  static bool getShowFolderSizes() {
    return _prefs?.getBool(_keyShowFolderSizes) ?? false;
  }

  static Future<void> saveShowFolderSizes(bool val) async {
    await _prefs?.setBool(_keyShowFolderSizes, val);
  }

  static const String _keyCachedTotalStorage = 'cached_total_storage';
  static const String _keyCachedUsedStorage = 'cached_used_storage';

  static int getCachedTotalStorage() {
    return _prefs?.getInt(_keyCachedTotalStorage) ?? 0;
  }

  static Future<void> saveCachedTotalStorage(int val) async {
    await _prefs?.setInt(_keyCachedTotalStorage, val);
  }

  static int getCachedUsedStorage() {
    return _prefs?.getInt(_keyCachedUsedStorage) ?? 0;
  }

  static Future<void> saveCachedUsedStorage(int val) async {
    await _prefs?.setInt(_keyCachedUsedStorage, val);
  }

  static const String _keyAdaptiveMultiLineNames = 'adaptive_multiline_names';

  static bool getAdaptiveMultiLineNames() {
    return _prefs?.getBool(_keyAdaptiveMultiLineNames) ?? false;
  }

  static Future<void> saveAdaptiveMultiLineNames(bool val) async {
    await _prefs?.setBool(_keyAdaptiveMultiLineNames, val);
  }

  static const String _keyHideActionMenuButtons = 'hide_action_menu_buttons';

  static bool getHideActionMenuButtons() {
    return _prefs?.getBool(_keyHideActionMenuButtons) ?? false;
  }

  static Future<void> saveHideActionMenuButtons(bool val) async {
    await _prefs?.setBool(_keyHideActionMenuButtons, val);
  }



  static bool getHideActionText() {
    return _prefs?.getBool(_keyHideActionText) ?? false;
  }

  static Future<void> saveHideActionText(bool val) async {
    await _prefs?.setBool(_keyHideActionText, val);
  }

  static const String _keyCustomCategoryPaths = 'custom_category_paths';

  static Map<String, List<String>> getCustomCategoryPaths() {
    final str = _prefs?.getString(_keyCustomCategoryPaths);
    if (str == null) return {};
    try {
      final map = jsonDecode(str) as Map<String, dynamic>;
      return map.map((key, value) => MapEntry(key, List<String>.from(value)));
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveCustomCategoryPaths(Map<String, List<String>> map) async {
    await _prefs?.setString(_keyCustomCategoryPaths, jsonEncode(map));
  }

  static const String _keyExcludedDefaultPaths = 'excluded_default_paths';

  static Map<String, List<String>> getExcludedDefaultPaths() {
    final str = _prefs?.getString(_keyExcludedDefaultPaths);
    if (str == null) return {};
    try {
      final map = jsonDecode(str) as Map<String, dynamic>;
      return map.map((key, value) => MapEntry(key, List<String>.from(value)));
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveExcludedDefaultPaths(Map<String, List<String>> map) async {
    await _prefs?.setString(_keyExcludedDefaultPaths, jsonEncode(map));
  }

  static const String _keyCustomFontPath = 'custom_font_path';

  static String? getCustomFontPath() {
    return _prefs?.getString(_keyCustomFontPath);
  }

  static Future<void> saveCustomFontPath(String? val) async {
    if (val == null) {
      await _prefs?.remove(_keyCustomFontPath);
    } else {
      await _prefs?.setString(_keyCustomFontPath, val);
    }
  }

  static const String _keyDisableLeftBackGesture = 'disable_left_back_gesture';

  static bool getDisableLeftBackGesture() {
    return _prefs?.getBool(_keyDisableLeftBackGesture) ?? false;
  }

  static Future<void> saveDisableLeftBackGesture(bool val) async {
    await _prefs?.setBool(_keyDisableLeftBackGesture, val);
  }

  /// The open tabs (not a setting: left out of settings backups)
  static const String tabsListKey = 'tabs_list';
  static const String _keyTabsList = tabsListKey;

  static List<Map<String, dynamic>> getSavedTabs() {
    final str = _prefs?.getString(_keyTabsList);
    if (str == null) return [];
    try {
      final decoded = jsonDecode(str) as List<dynamic>;
      return decoded.map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveSavedTabs(List<Map<String, dynamic>> list) async {
    await _prefs?.setString(_keyTabsList, jsonEncode(list));
  }

  static String getTrailingInfoType() {
    return _prefs?.getString(_keyTrailingInfoType) ?? 'none';
  }

  static Future<void> saveTrailingInfoType(String val) async {
    await _prefs?.setString(_keyTrailingInfoType, val);
  }

  static String getExitOption() {
    // 'confirm' (exit popup) was removed; anything other than double-press now exits directly
    return _prefs?.getString(_keyExitOption) == 'double_press' ? 'double_press' : 'exit';
  }

  static Future<void> saveExitOption(String val) async {
    await _prefs?.setString(_keyExitOption, val);
  }
}
