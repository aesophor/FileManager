import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../providers/file_manager_provider.dart';
import '../../providers/media_provider.dart';
import '../widgets/swipable_storage_overview.dart';
import '../widgets/quick_categories_grid.dart';
import '../widgets/recent_files_section.dart';
import '../widgets/nfile_drawer.dart';
import '../widgets/nfile_icon.dart';
import 'directory_screen.dart';
import '../widgets/nfile_address_bar.dart';

class HomeScreen extends StatefulWidget {
  final VoidCallback toggleTheme;
  const HomeScreen({super.key, required this.toggleTheme});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  DateTime? _lastPressedAt;
  // Drawer state: Back closes an open drawer before any navigation / exit logic
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;
  late AnimationController _refreshIconController;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshIconController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    );
    _currentIndex = context.read<FileManagerProvider>().defaultToBrowseScreen ? 1 : 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<MediaProvider>().loadMedia();
    });
  }

  @override
  void dispose() {
    _refreshIconController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      context.read<MediaProvider>().refreshMediaBackground();
      // Pick up drives plugged in / removed while the app was in the background
      context.read<FileManagerProvider>().refreshStorageVolumes();
    }
  }

  Future<void> _handleRefresh() async {
    if (_isRefreshing) return;
    setState(() {
      _isRefreshing = true;
    });
    _refreshIconController.repeat();
    try {
      await Future.wait([
        context.read<FileManagerProvider>().updateStorageSpace(),
        context.read<MediaProvider>().loadMedia(forceRefresh: true),
      ]);
    } catch (_) {
    } finally {
      if (mounted) {
        _refreshIconController.stop();
        setState(() {
          _isRefreshing = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Dashboard refreshed successfully'),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 1),
          ),
        );
      }
    }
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
    final canPopHomeScreen = (_currentIndex == 1 && !provider.isSelectionMode && provider.canGoBack) ||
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
                  content: const Text(
                    'Press back again to exit',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                  backgroundColor: theme.colorScheme.primary,
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              );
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
            DirectoryScreen(
              toggleTheme: widget.toggleTheme,
              onNavigateTab: _switchTab,
            ),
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
                  builder: (context) => IconButton(
                    icon: const Icon(Icons.menu),
                    onPressed: () => Scaffold.of(context).openDrawer(),
                  ),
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
                      tooltip: 'Global Search',
                      icon: const Icon(Icons.search),
                    ),
                    IconButton(
                      onPressed: _handleRefresh,
                      tooltip: 'Refresh Dashboard',
                      icon: RotationTransition(
                        turns: _refreshIconController,
                        child: const NfileIcon(Icons.refresh),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Section title, same style as "Recents" / "Categories"
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16.0, 4.0, 16.0, 2.0),
                    child: Text(
                      'Local Storage',
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold, fontSize: 18),
                    ),
                  ),
                  SwipableStorageOverview(
                    onBrowseVolume: (path) {
                      final provider = context.read<FileManagerProvider>();
                      // Make the volume the browsing root (like the drawer does), so Back at
                      // its top returns Home instead of going up into restricted /storage
                      provider.setRootPath(path);
                      provider.loadDirectory(path);
                      setState(() => _currentIndex = 1);
                    },
                  ),
                  const SizedBox(height: 8),
                  RecentFilesSection(
                    onNavigateTab: _switchTab,
                  ),
                  const SizedBox(height: 8),
                  QuickCategoriesGrid(
                    onNavigateTab: _switchTab,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
