import '../../core/app_version.dart';
import 'add_saf_folder.dart';
import 'package:flutter/material.dart';
import 'unmount_dialog.dart';
import 'package:provider/provider.dart';
import '../../providers/file_manager_provider.dart';
import '../screens/more_settings_screen.dart';
import '../screens/vault_lock_screen.dart';
import '../../services/network_connections_service.dart';
import '../../services/remote/remote_paths.dart';
import '../screens/network_connection_wizard_screen.dart';
import '../screens/about_screen.dart';
import '../../providers/media_provider.dart';
import 'quick_categories_grid.dart';
import 'nfile_icon.dart';
import '../screens/internal_file_picker_screen.dart';
import '../screens/recycle_bin_screen.dart';

/// Switches to the Browse tab and starts a search across internal storage.
/// Shared by the drawer's "Global Search" item and the Home screen search button.
Future<void> openGlobalSearch(BuildContext context, Function(int)? onNavigateTab) async {
  onNavigateTab?.call(1);
  final provider = context.read<FileManagerProvider>();
  final media = context.read<MediaProvider>();
  // Global Search searches a whole storage volume (internal first; the storage
  // buttons in the search bar switch it). The folder being browsed and its Back
  // behavior stay as they are.
  var internal = '/storage/emulated/0';
  for (final v in provider.storageVolumes) {
    if (v.isInternal) internal = v.path;
  }
  if (!provider.activeTab.isSearchActive) {
    provider.toggleSearchForActiveTab();
  }
  provider.activeTab.searchScope = internal;
  provider.executeSearchForTab(provider.activeTabIndex, '', 'All', media);
}

class NFileDrawer extends StatelessWidget {
  final VoidCallback toggleTheme;
  final Function(int)? onNavigateTab;

  /// Opened from the Home screen: highlight Home instead of the last browsed volume.
  final bool isHome;

  const NFileDrawer({super.key, required this.toggleTheme, this.onNavigateTab, this.isHome = false});

  /// Number of NFileDrawers currently shown. Home and the embedded directory tab
  /// have separate drawers; Back handlers check this so only the drawer closes.
  static int _openCount = 0;
  static bool get isAnyOpen => _openCount > 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fileManager = context.watch<FileManagerProvider>();
    // Browsing a SAF folder (listed under Local Storage)
    // (a whole drive picked as a folder: the drive's row is highlighted instead)
    bool onFolder(StorageVolume v) =>
        !fileManager.isDriveFolder(v) &&
        (fileManager.rootPath == v.path || RemotePaths.connId(fileManager.rootPath) == v.safConn?.id);
    final inFolder = fileManager.folderVolumes.any(onFolder);
    final mediaProvider = context.watch<MediaProvider>();
    final allCategoriesMap = QuickCategoriesGrid.getAllCategoriesMap(context, isDark, onNavigateTab ?? (index) {});
    final activeList = mediaProvider.categoryOrder
        .where((label) => mediaProvider.activeCategories.contains(label) && allCategoriesMap.containsKey(label))
        .map((label) => allCategoriesMap[label]!)
        .toList();

    return _DrawerOpenTracker(
      child: Drawer(
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(topRight: Radius.circular(28), bottomRight: Radius.circular(28)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // Header Banner
            _buildDrawerHeader(context, theme, isDark),
            const SizedBox(height: 8),

            // Scrollable Menu Items
            Expanded(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildSectionTitle(context, 'Locations'),
                    _buildDrawerTile(
                      context,
                      icon: Icons.home_outlined,
                      title: 'Home',
                      isSelected: isHome,
                      onTap: () {
                        Navigator.pop(context); // Close drawer
                        onNavigateTab?.call(0);
                      },
                    ),
                    // Storage on this phone (internal, SD card, USB drives)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 2.0),
                      child: _expansionRow(theme, ExpansionTile(
                          minTileHeight: _rowHeight,
                          shape: _rowShape,
                          collapsedShape: _rowShape,
                          initiallyExpanded: fileManager.expandDrawerStorage || (!RemotePaths.isRemote(fileManager.rootPath) && !inFolder),
                          leading: NfileIcon(Icons.storage_outlined, size: 22, color: theme.colorScheme.onSurface.withOpacity(0.8)),
                          title: Text(
                            'Local Storage',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface.withOpacity(0.9)),
                          ),
                          iconColor: theme.colorScheme.primary,
                          textColor: theme.colorScheme.primary,
                          collapsedIconColor: theme.colorScheme.onSurface.withOpacity(0.8),
                          tilePadding: const EdgeInsets.symmetric(horizontal: 16.0),
                          children: [
                    for (final vol in fileManager.storageVolumes)
                      _buildDrawerTile(
                        context,
                        icon: vol.isInternal ? Icons.phone_android_outlined : (vol.isUsb ? Icons.usb_rounded : Icons.sd_storage_rounded),
                        title: vol.name,
                        isSelected: !isHome && fileManager.rootPath == vol.path,
                        onTap: () {
                          Navigator.pop(context);
                          fileManager.setRootPath(vol.path);
                          fileManager.loadDirectory(vol.path);
                          onNavigateTab?.call(1);
                        },
                      ),
                          ],
                        ),
                      ),
                    ),
                    // Folders picked with Android's folder picker (Home's Local
                    // Storage (SAF) section), shown even when empty like Home's
                    // (unless turned off in Settings > Customize Drawer)
                    if (fileManager.isDrawerItemVisible('saf'))
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 2.0),
                      child: _expansionRow(theme, ExpansionTile(
                          minTileHeight: _rowHeight,
                          shape: _rowShape,
                          collapsedShape: _rowShape,
                          initiallyExpanded: fileManager.expandDrawerStorage || inFolder,
                          leading: NfileIcon(Icons.folder_outlined, size: 22, color: theme.colorScheme.onSurface.withOpacity(0.8)),
                          title: Text(
                            'Local Storage (SAF)',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface.withOpacity(0.9)),
                          ),
                          iconColor: theme.colorScheme.primary,
                          textColor: theme.colorScheme.primary,
                          collapsedIconColor: theme.colorScheme.onSurface.withOpacity(0.8),
                          tilePadding: const EdgeInsets.symmetric(horizontal: 16.0),
                          children: [
                    for (final vol in fileManager.folderVolumes)
                      _buildDrawerTile(
                        context,
                        icon: Icons.folder_outlined,
                        title: vol.name,
                        isSelected: !isHome && onFolder(vol),
                        trailing: IconButton(
                          icon: Icon(Icons.eject_rounded, size: 22, color: theme.colorScheme.onSurface.withOpacity(0.7)),
                          tooltip: 'Remove',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => confirmUnmount(context, vol.safConn!),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          fileManager.openConnection(vol.safConn!);
                          onNavigateTab?.call(1);
                        },
                      ),
                    // Last row: add another folder (the drawer stays open and
                    // lists it once picked)
                    _buildDrawerTile(
                      context,
                      icon: Icons.create_new_folder_outlined,
                      title: 'Add Folder',
                      onTap: () => addSafFolder(context),
                    ),
                          ],
                        ),
                      ),
                    ),
                    // Saved network connections (SMB / FTP / SFTP / WebDAV, Google Drive), shown
                    // even when empty. StatefulBuilder so unmounting refreshes in place.
                    if (fileManager.isDrawerItemVisible('remote'))
                    StatefulBuilder(
                      builder: (context, setConnState) {
                        final connections = NetworkConnectionsService.getConnections().where((c) => c.type != 'saf').toList();
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 2.0),
                          child: _expansionRow(theme, ExpansionTile(
                              minTileHeight: _rowHeight,
                              shape: _rowShape,
                              collapsedShape: _rowShape,
                              initiallyExpanded: fileManager.expandDrawerStorage || (RemotePaths.isRemote(fileManager.rootPath) && !inFolder),
                              leading: NfileIcon(Icons.lan_outlined, size: 22, color: theme.colorScheme.onSurface.withOpacity(0.8)),
                              title: Text(
                                'Remote Storage',
                                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface.withOpacity(0.9)),
                              ),
                              iconColor: theme.colorScheme.primary,
                              textColor: theme.colorScheme.primary,
                              collapsedIconColor: theme.colorScheme.onSurface.withOpacity(0.8),
                              tilePadding: const EdgeInsets.symmetric(horizontal: 16.0),
                              children: [
                            ...connections.map((conn) {
                              IconData iconData;
                              switch (conn.type) {
                                case 'LAN/SMB':
                                  iconData = Icons.dns_rounded;
                                  break;
                                case 'FTP':
                                  iconData = Icons.swap_horizontal_circle_rounded;
                                  break;
                                case 'SFTP':
                                  iconData = Icons.vpn_lock_rounded;
                                  break;
                                case 'WebDav':
                                  iconData = Icons.web_rounded;
                                  break;
                                case 'GDrive':
                                  iconData = Icons.add_to_drive_rounded;
                                  break;
                                default:
                                  iconData = Icons.wifi;
                              }
                              return _buildDrawerTile(
                                context,
                                icon: iconData,
                                title: conn.shortName,
                                subtitle: conn.hostLabel,
                                isSelected: !isHome && RemotePaths.connId(fileManager.rootPath) == conn.id,
                                trailing: IconButton(
                                  icon: Icon(Icons.eject_rounded, size: 22, color: theme.colorScheme.onSurface.withOpacity(0.7)),
                                  tooltip: 'Unmount',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () async {
                                    if (await confirmUnmount(context, conn)) setConnState(() {});
                                  },
                                ),
                                onTap: () {
                                  Navigator.pop(context);
                                  // Browse it in the normal folder view
                                  fileManager.openConnection(conn);
                                  onNavigateTab?.call(1);
                                },
                              );
                            }),
                            // Last row: add a server (was under Navigation)
                            _buildDrawerTile(
                              context,
                              icon: Icons.add_link_rounded,
                              title: 'Connect to Server',
                              onTap: () {
                                Navigator.pop(context);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => const NetworkConnectionWizardScreen()),
                                );
                              },
                            ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    if (fileManager.isDrawerItemVisible('vault'))
                    _buildDrawerTile(
                      context,
                      icon: Icons.lock_outline,
                      title: 'Secure Vault',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const VaultLockScreen()));
                      },
                    ),
                    if (fileManager.isDrawerItemVisible('recycle'))
                    _buildDrawerTile(
                      context,
                      icon: Icons.delete_outline,
                      title: 'Recycle Bin',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const RecycleBinScreen()));
                      },
                    ),

                    _buildDivider(context),
                    _buildSectionTitle(context, 'Navigation'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 2.0),
                      child: _expansionRow(theme, ExpansionTile(
                          minTileHeight: _rowHeight,
                          shape: _rowShape,
                          collapsedShape: _rowShape,
                          leading: NfileIcon(Icons.category_rounded, size: 22, color: theme.colorScheme.onSurface.withOpacity(0.8)),
                          title: Text(
                            'Categories',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface.withOpacity(0.9)),
                          ),
                          iconColor: theme.colorScheme.primary,
                          textColor: theme.colorScheme.primary,
                          collapsedIconColor: theme.colorScheme.onSurface.withOpacity(0.8),
                          tilePadding: const EdgeInsets.symmetric(horizontal: 16.0),
                          children: [
                            ...activeList.map((cat) {
                              final label = cat['label'] as String;
                              final icon = cat['icon'] as IconData;
                              final action = cat['action'] as VoidCallback;

                              return _buildDrawerTile(
                                context,
                                icon: icon,
                                title: label,
                                onTap: () {
                                  Navigator.pop(context);
                                  action();
                                },
                              );
                            }),
                            _buildDrawerTile(
                              context,
                              icon: Icons.add_rounded,
                              title: 'Add Shortcut',
                              onTap: () async {
                                final fileManager = context.read<FileManagerProvider>();
                                final mediaProvider = context.read<MediaProvider>();
                                final paths = await InternalFilePickerScreen.show(context, rootPath: fileManager.rootPath);
                                if (context.mounted) {
                                  Navigator.pop(context);
                                }
                                if (paths != null && paths.isNotEmpty) {
                                  for (final p in paths) {
                                    mediaProvider.addCustomShortcut(p);
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                    _buildDrawerTile(
                      context,
                      icon: Icons.search,
                      title: 'Search',
                      onTap: () {
                        Navigator.pop(context);
                        openGlobalSearch(context, onNavigateTab);
                      },
                    ),

                    _buildDivider(context),
                    _buildSectionTitle(context, 'Settings'),
                    _buildDrawerTile(
                      context,
                      icon: Icons.settings_outlined,
                      title: 'Settings',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const MoreSettingsScreen()));
                      },
                    ),
                    _buildDrawerTile(
                      context,
                      icon: Icons.info_outline,
                      title: 'About',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => const AboutNFileScreen()),
                        );
                      },
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),

            // Footer Version Info
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12.0),
              child: FutureBuilder<String>(
                future: AppVersion.label,
                builder: (_, snap) => Text(
                  'File Manager ${snap.data ?? ''}',
                  style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface.withOpacity(0.4), fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildDrawerHeader(BuildContext context, ThemeData theme, bool isDark) {
    // Plain app-name title, like Google Calendar's drawer
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(28, 18, 16, 10),
      child: Text(
        'File Manager',
        style: TextStyle(
          color: theme.colorScheme.onSurface,
          fontSize: 22,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildSectionTitle(BuildContext context, String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 20.0, top: 12.0, bottom: 8.0),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: theme.colorScheme.primary.withOpacity(0.8),
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.0,
        ),
      ),
    );
  }

  /// Expandable rows (Remote Storage, Categories) sized like [_buildDrawerTile]:
  /// 22 px icon slot, 16 px gap, ~46 px tall, rounded ink.
  static const double _rowHeight = 46;
  static final _rowShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));

  /// The drawer installs its own ListTileTheme, so the shape must be set here,
  /// not in ThemeData.listTileTheme, to round the header's press highlight.
  Widget _expansionRow(ThemeData theme, ExpansionTile tile) => Theme(
        data: _expansionTheme(theme),
        child: ListTileTheme.merge(shape: _rowShape, child: tile),
      );

  ThemeData _expansionTheme(ThemeData theme) => theme.copyWith(
        dividerColor: Colors.transparent,
        listTileTheme: theme.listTileTheme.copyWith(
          minLeadingWidth: 22,
          horizontalTitleGap: 16,
          minVerticalPadding: 0,
        ),
      );

  Widget _buildDrawerTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    String? subtitle,
    Widget? trailing,
    bool isSelected = false,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 2.0),
      child: Material(
        color: isSelected ? theme.colorScheme.primary.withOpacity(0.15) : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          splashColor: theme.colorScheme.primary.withOpacity(0.15),
          highlightColor: theme.colorScheme.primary.withOpacity(0.08),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: trailing != null ? 4.0 : 12.0),
            child: Row(
              children: [
                NfileIcon(icon, size: 22, color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface.withOpacity(0.8)),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: subtitle == null ? null : 1,
                        overflow: subtitle == null ? null : TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: isSelected ? FontWeight.bold : FontWeight.w600, color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface.withOpacity(0.9)),
                      ),
                      // Host / account, small, one line
                      if (subtitle != null)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withOpacity(0.55)),
                        ),
                    ],
                  ),
                ),
                // ignore: use_null_aware_elements
                if (trailing != null) trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }


  Widget _buildDivider(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 8.0),
      child: Divider(color: Theme.of(context).colorScheme.onSurface.withOpacity(0.1), height: 1),
    );
  }

}

/// Counts itself in [NFileDrawer._openCount] while mounted (the drawer is open).
class _DrawerOpenTracker extends StatefulWidget {
  final Widget child;
  const _DrawerOpenTracker({required this.child});

  @override
  State<_DrawerOpenTracker> createState() => _DrawerOpenTrackerState();
}

class _DrawerOpenTrackerState extends State<_DrawerOpenTracker> {
  @override
  void initState() {
    super.initState();
    NFileDrawer._openCount++;
  }

  @override
  void dispose() {
    NFileDrawer._openCount--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
