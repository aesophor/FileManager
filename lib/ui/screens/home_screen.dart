import 'dart:async';

import '../widgets/add_saf_folder.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../providers/file_manager_provider.dart';
import '../../providers/media_provider.dart';
import '../../services/operations_tracker.dart';
import '../widgets/collapsible_section.dart';
import '../widgets/swipable_storage_overview.dart';
import '../widgets/quick_categories_grid.dart';
import '../widgets/recent_files_section.dart';
import '../widgets/nfile_drawer.dart';
import 'directory_screen.dart';
import '../widgets/nfile_address_bar.dart';
import '../../services/update_service.dart';


class HomeScreen extends StatefulWidget {
  final VoidCallback toggleTheme;
  const HomeScreen({super.key, required this.toggleTheme});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _currentIndex = 0;
  DateTime? _lastPressedAt;
  // Drawer state: Back closes an open drawer before any navigation / exit logic
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _currentIndex = context.read<FileManagerProvider>().defaultToBrowseScreen ? 1 : 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<MediaProvider>().loadMedia();
      UpdateService.autoCheck(context); // (Automatic update on: once a day)
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      context.read<MediaProvider>().refreshMediaBackground();
      // Pick up drives plugged in / removed while the app was in the background
      context.read<FileManagerProvider>().refreshStorageVolumes();
      UpdateService.autoCheck(context);
    }
  }

  /// Pull-to-refresh: waits only for the quick parts (storage usage, drives,
  /// Recents); the slow category scan carries on in the background.
  Future<void> _handleRefresh() async {
    final files = context.read<FileManagerProvider>();
    final media = context.read<MediaProvider>();
    unawaited(media.refreshMediaBackground());
    try {
      await Future.wait([
        files.updateStorageSpace(),
        files.refreshStorageVolumes(),
        files.refreshRemoteSpaces(),
        media.refreshRecents(),
      ]).timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  void _switchTab(int index) {
    if (index == 0) context.read<MediaProvider>().refreshMediaBackground();
    setState(() => _currentIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<FileManagerProvider>();
    final theme = Theme.of(context);
    // Back on Home exits right away (no confirmation popup) unless double-press-to-exit is on
    final canPopHomeScreen =
        (_currentIndex == 1 && !provider.isSelectionMode && provider.canGoBack) ||
        (_currentIndex == 0 && provider.exitOption != 'double_press');

    return PopScope(
      canPop: canPopHomeScreen && !_drawerOpen,
      onPopInvoked: (didPop) {
        if (didPop) return;
        if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
          _scaffoldKey.currentState!.closeDrawer();
          return;
        }
        // The directory tab's own drawer is open: it closes itself, nothing else
        if (NFileDrawer.isAnyOpen) return;
        // Back while editing the address bar only unfocuses it
        if (NFileAddressBar.isEditingFocused()) {
          FocusManager.instance.primaryFocus?.unfocus();
          return;
        }
        if (_currentIndex == 1) {
          if (!provider.canGoBack) {
            setState(() {
              _currentIndex = 0;
            });
            context.read<MediaProvider>().refreshMediaBackground();
          }
        } else {
          if (provider.exitOption == 'double_press') {
            final now = DateTime.now();
            if (_lastPressedAt == null || now.difference(_lastPressedAt!) > const Duration(seconds: 2)) {
              _lastPressedAt = now;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Press back again to exit',
                    style: TextStyle(color: theme.colorScheme.onPrimary, fontWeight: FontWeight.w600),
                  ),
                  backgroundColor: theme.colorScheme.primary,
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              );
            } else if (OperationsTracker.instance.operations.value.isNotEmpty) {
              // Finishing the activity would end the operations still running
              const MethodChannel('dev.aesophor.filemanager/notifications').invokeMethod('moveTaskToBack');
            } else {
              SystemNavigator.pop();
            }
          }
        }
      },
      child: Scaffold(
        key: _scaffoldKey,
        onDrawerChanged: (open) => setState(() => _drawerOpen = open),
        drawer: NFileDrawer(
          toggleTheme: widget.toggleTheme,
          onNavigateTab: _switchTab,
          // This drawer also opens (edge swipe) while browsing a volume in the
          // embedded directory tab, so only highlight Home on the Home tab
          isHome: _currentIndex == 0,
        ),
        body: IndexedStack(
          index: _currentIndex,
          children: [
            _buildHomeTab(),
            DirectoryScreen(toggleTheme: widget.toggleTheme, onNavigateTab: _switchTab),
          ],
        ),
      ),
    );
  }

  Widget _buildHomeTab() {
    final theme = Theme.of(context);
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header stays put while the content below scrolls
          Padding(
            padding: const EdgeInsets.fromLTRB(4.0, 8.0, 16.0, 8.0),
            child: Row(
              children: [
                Builder(
                  builder: (context) =>
                      IconButton(icon: const Icon(Icons.menu), onPressed: () => Scaffold.of(context).openDrawer()),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Home',
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontSize: 22, // same size as the drawer title
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      onPressed: () => openGlobalSearch(context, _switchTab),
                      tooltip: 'Search',
                      icon: const Icon(Icons.search),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            // Same pull-to-refresh as the folder view
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              slivers: [
                CupertinoSliverRefreshControl(onRefresh: _handleRefresh),
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Sections in the order picked in Settings > Home Screen
                      for (final section in context.watch<FileManagerProvider>().homeSectionOrder)
                        if (context.read<FileManagerProvider>().isHomeSectionVisible(section))
                          ..._homeSection(context, section),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// One Home section ([FileManagerProvider.homeSections]) with its spacing.
  List<Widget> _homeSection(BuildContext context, String section) {
    final fileManager = context.read<FileManagerProvider>();
    void browse(String path) {
      final provider = context.read<FileManagerProvider>();
      // Make the volume the browsing root (like the drawer does), so Back at
      // its top returns Home instead of going up into restricted /storage
      provider.setRootPath(path);
      provider.loadDirectory(path);
      setState(() => _currentIndex = 1);
    }

    void showFile(String volumePath, String filePath) {
      final provider = context.read<FileManagerProvider>();
      provider.setRootPath(volumePath);
      provider.showFileInLocation(filePath);
      setState(() => _currentIndex = 1);
    }

    switch (section) {
      case 'local':
        return [
          // Section title, same style as "Recents" / "Categories"
          Padding(
            padding: const EdgeInsets.fromLTRB(16.0, 4.0, 16.0, 2.0),
            child: CollapsibleSectionTitle(
              title: 'Local Storage',
              collapsed: fileManager.isHomeSectionCollapsed('local'),
              onTap: () => fileManager.toggleHomeSectionCollapsed('local'),
            ),
          ),
          CollapsibleSectionBody(
            collapsed: fileManager.isHomeSectionCollapsed('local'),
            child: SwipableStorageOverview(section: StorageSection.local, onBrowseVolume: browse, onShowFile: showFile),
          ),
          const SizedBox(height: 8),
        ];
      case 'saf':
        // Folders picked with Android's folder picker. The title (with its add
        // button) shows even with no folders yet, so one can be added
        return [
          Padding(
            // Same layout as the "Remote Storage" title and its add button
            padding: const EdgeInsets.fromLTRB(16.0, 4.0, 4.0, 2.0),
            child: Row(
              children: [
                CollapsibleSectionTitle(
                  title: 'Local Storage (SAF)',
                  collapsed: fileManager.isHomeSectionCollapsed('saf'),
                  onTap: () => fileManager.toggleHomeSectionCollapsed('saf'),
                ),
                const Spacer(),
                // Add a folder with Android's folder picker (SAF)
                IconButton(
                  icon: const Icon(Icons.create_new_folder_outlined, size: 20),
                  tooltip: 'Add Folder',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 44, height: 20),
                  style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  onPressed: () => addSafFolder(context),
                ),
              ],
            ),
          ),
          CollapsibleSectionBody(
            collapsed: fileManager.isHomeSectionCollapsed('saf'),
            child: SwipableStorageOverview(section: StorageSection.saf, onBrowseVolume: browse, onShowFile: showFile),
          ),
          const SizedBox(height: 8),
        ];
      case 'remote':
        return [
          SwipableStorageOverview(section: StorageSection.remote, onBrowseVolume: browse, onShowFile: showFile),
          const SizedBox(height: 8),
        ];
      case 'recents':
        return [RecentFilesSection(onNavigateTab: _switchTab), const SizedBox(height: 8)];
      case 'categories':
        return [QuickCategoriesGrid(onNavigateTab: _switchTab), const SizedBox(height: 8)];
    }
    return const [];
  }
}
