import 'package:flutter/material.dart';
import '../widgets/operations_button.dart';
import '../widgets/unmount_dialog.dart';
import 'package:flutter/cupertino.dart';
import 'package:provider/provider.dart';
import 'package:path/path.dart' as p;
import '../../providers/file_manager_provider.dart';
import '../../providers/media_provider.dart';
import '../../models/file_filter_type.dart';
import '../../models/folder_tab_model.dart';
import '../../models/drag_payload.dart';
import '../widgets/file_filter_bottom_sheet.dart';
import '../widgets/file_item.dart';
import '../widgets/fast_scrollbar.dart';
import '../widgets/folder_item.dart';
import '../widgets/file_grid_item.dart';
import '../widgets/folder_grid_item.dart';
import '../widgets/drag_drop_handler.dart';
import '../widgets/file_action_dialogs.dart';
import '../widgets/drag_drop_action_dialog.dart';
import '../widgets/create_archive_dialog.dart';
import '../widgets/batch_rename_dialog.dart';
import '../widgets/selection_action_bar.dart';
import '../widgets/file_operation_progress_dialog.dart';
import '../widgets/nfile_drawer.dart';
import 'internal_file_picker_screen.dart';
import '../widgets/restricted_folder_banner.dart';
import '../widgets/directory_tab_bar.dart';
import '../../services/pin_service.dart';
import '../../services/folder_share_service.dart';
import '../widgets/pane_browser.dart';
import '../widgets/nfile_address_bar.dart';
import '../../services/network_connections_service.dart';
import 'network_connection_wizard_screen.dart';
import '../../services/open_with_service.dart';
import '../../services/remote/remote_paths.dart';
import '../widgets/info_dialog.dart';
import 'package:nfile/services/archive_names.dart';

class DirectoryScreen extends StatefulWidget {
  final VoidCallback toggleTheme;
  final Function(int)? onNavigateTab;
  const DirectoryScreen({
    super.key,
    required this.toggleTheme,
    this.onNavigateTab,
  });

  @override
  State<DirectoryScreen> createState() => _DirectoryScreenState();
}

class _DirectoryScreenState extends State<DirectoryScreen> {
  final ScrollController _scrollController = ScrollController();
  // Drawer state: Back closes an open drawer before going up a folder
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;
  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;
  int _lastActiveTabIndex = -1;
  String _lastSearchQuery = '';

  final List<String> _filters = [
    'All',
    'Folders',
    'Images',
    'Videos',
    'Audio',
    'Docs',
  ];

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onGlobalFocusChanged);
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = context.read<FileManagerProvider>();
      provider.init();
      _lastActiveTabIndex = provider.activeTabIndex;
      _lastSearchQuery = provider.activeTab.searchQuery;
      _searchController.text = _lastSearchQuery;
      provider.addListener(_onProviderChanged);
      _messageProvider = provider;
      provider.remoteMessage.addListener(_onRemoteMessage);
    });
  }

  FileManagerProvider? _messageProvider;

  /// Results / failures of network folder operations.
  void _onRemoteMessage() {
    final msg = _messageProvider?.remoteMessage.value;
    if (msg == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }

  /// True while the address bar (breadcrumb) text field has focus, so Back
  /// unfocuses it instead of navigating.
  bool _addressBarFocused = false;

  void _onGlobalFocusChanged() {
    final focused = NFileAddressBar.isEditingFocused();
    if (focused != _addressBarFocused && mounted) {
      setState(() => _addressBarFocused = focused);
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onGlobalFocusChanged);
    _messageProvider?.remoteMessage.removeListener(_onRemoteMessage);
    try {
      context.read<FileManagerProvider>().removeListener(_onProviderChanged);
    } catch (_) {}
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onProviderChanged() {
    if (!mounted) return;
    final provider = context.read<FileManagerProvider>();
    if (provider.tabs.isEmpty) return;

    // Sync search controller if tab index changed or search query changed
    if (provider.activeTabIndex != _lastActiveTabIndex) {
      _lastActiveTabIndex = provider.activeTabIndex;
      _lastSearchQuery = provider.activeTab.searchQuery;
      _searchController.text = _lastSearchQuery;
    } else if (provider.activeTab.searchQuery != _lastSearchQuery) {
      _lastSearchQuery = provider.activeTab.searchQuery;
      _searchController.text = _lastSearchQuery;
    }
  }

  /// Key on the item [_scrollToItem] is looking for; lists are lazy, so it
  /// only has a context once that item is built.
  final _scrollTargetKey = GlobalKey();
  String? _scrollTargetPath;

  Widget _keyIfTarget(FileManagerProvider provider, int index, Widget Function() build) {
    final child = build();
    final path = _scrollTargetPath;
    if (path == null || index >= provider.currentFiles.length || provider.currentFiles[index].path != path) {
      return child;
    }
    return KeyedSubtree(key: _scrollTargetKey, child: child);
  }

  /// Brings item [index] ([path]) into view. Rows differ in height (wrapped
  /// names, grid vs list, padding), so: jump to where it should be from the
  /// list's own size estimate, repeat until the item is built, then let
  /// ensureVisible place it exactly.
  Future<void> _scrollToItem(FileManagerProvider provider, String path, int index) async {
    setState(() => _scrollTargetPath = path);
    try {
      for (var attempt = 0; attempt < 8; attempt++) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !_scrollController.hasClients || provider.currentPath != p.dirname(path)) return;
        final ctx = _scrollTargetKey.currentContext;
        if (ctx != null && ctx.mounted) {
          await Scrollable.ensureVisible(ctx, alignment: 0.3, duration: Duration.zero);
          return;
        }
        final pos = _scrollController.position;
        final count = provider.currentFiles.length;
        if (count == 0) return;
        // Content height ≈ maxScrollExtent + viewport; Flutter refines its
        // estimate from the items built so far, so this converges
        final content = pos.maxScrollExtent + pos.viewportDimension;
        final target = content * index / count - pos.viewportDimension * 0.3;
        _scrollController.jumpTo(target.clamp(0.0, pos.maxScrollExtent));
      }
    } finally {
      if (mounted && _scrollTargetPath == path) setState(() => _scrollTargetPath = null);
    }
  }

  void _openFolder(FileManagerProvider provider, String path) {
    if (_scrollController.hasClients) {
      provider.saveScrollOffset(provider.currentPath, _scrollController.offset);
    }
    provider.loadDirectory(path).then((_) {
      if (_scrollController.hasClients) {
        final savedOffset = provider.getSavedScrollOffset(path);
        _scrollController.jumpTo(savedOffset);
      }
    });
  }

  void _goBack(FileManagerProvider provider) async {
    if (_scrollController.hasClients) {
      provider.saveScrollOffset(provider.currentPath, _scrollController.offset);
    }
    final prevPath = p.dirname(provider.currentPath);
    final handled = await provider.goBack();
    if (handled && _scrollController.hasClients) {
      final savedOffset = provider.getSavedScrollOffset(prevPath);
      _scrollController.jumpTo(savedOffset);
    }
  }

  void _handleAction(BuildContext context, String action, String path) async {
    final provider = context.read<FileManagerProvider>();
    switch (action) {
      case 'archive':
        final res = await CreateArchiveDialog.show(
          context,
          initialName: archiveBaseName(path),
          isMultiSelection: false,
        );
        if (res != null) {
          await provider.createArchive(
            archiveName: res.archiveName,
            format: res.format,
            compressionLevel: res.compressionLevel,
            password: res.password,
            splitSizeMB: res.splitSizeMB,
            deleteSource: res.deleteSource,
            separateArchives: res.separateArchives,
            targetPaths: [path],
            context: context,
          );
        }
        break;
      case 'extract':
        await provider.extractArchiveDirectly(context, path);
        break;
      case 'open_with':
        // Network file: download a copy first
        final local = await provider.localPathFor(context, path);
        if (local != null && context.mounted) {
          OpenWithService.open(context, local, ask: true);
        }
        break;
      case 'edit_text':
        provider.openInTextEditor(context, path);
        break;
      case 'copy':
        provider.copyFile(path);
        // ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied to clipboard')));
        break;
      case 'cut':
        provider.cutFile(path);
        // ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cut to clipboard')));
        break;
      case 'rename':
        final isMulti =
            provider.selectedPaths.isNotEmpty &&
            provider.selectedPaths.contains(path);
        if (isMulti && provider.selectedPaths.length > 1) {
          await BatchRenameDialog.show(context, provider);
        } else {
          final currentName = p.basename(path);
          final newName = await FileActionDialogs.showTextInputDialog(
            context,
            title: 'Rename',
            hint: 'Enter new name',
            initialValue: currentName,
            actionText: 'Rename',
          );
          if (newName != null && newName.isNotEmpty) {
            await provider.renameFile(path, newName);
            if (isMulti) {
              provider.clearSelection();
            }
          }
        }
        break;
      case 'delete':
        final isMulti =
            provider.selectedPaths.isNotEmpty &&
            provider.selectedPaths.contains(path);
        final confirm = await FileActionDialogs.showConfirmDialog(
          context,
          title: isMulti ? 'Delete Selected' : 'Delete Item',
          content: FileActionDialogs.deleteMessage(isMulti ? provider.selectedPaths : [path]),
        );
        if (confirm) {
          if (isMulti) {
            await provider.deleteSelected();
          } else {
            await provider.deleteFile(path);
          }
        }
        break;
      case 'share':
        final paths =
            (provider.selectedPaths.isNotEmpty &&
                provider.selectedPaths.contains(path))
            ? provider.selectedPaths.toList()
            : [path];
        await FolderShareService.sharePaths(context, paths);
        break;
      case 'pin':
        await provider.togglePinPath(path);
        break;
    }
  }

  void _handleMenuAction(
    BuildContext context,
    String action,
    FileManagerProvider provider,
  ) async {
    switch (action) {
      case 'file':
        final fileName = await FileActionDialogs.showTextInputDialog(
          context,
          title: 'New File',
          hint: 'File name',
          actionText: 'Create',
        );
        if (fileName != null && fileName.isNotEmpty) {
          final createdName = await provider.createFile(fileName);
          if (createdName != null &&
              createdName != fileName &&
              context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '"$fileName" already exists. Created "$createdName" instead.',
                ),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }
        break;
      case 'folder':
        final folderName = await FileActionDialogs.showTextInputDialog(
          context,
          title: 'New Folder',
          hint: 'Folder name',
          actionText: 'Create',
        );
        if (folderName != null && folderName.isNotEmpty) {
          final createdName = await provider.createFolder(folderName);
          if (createdName != null &&
              createdName != folderName &&
              context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '"$folderName" already exists. Created "$createdName" instead.',
                ),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }
        break;
      case 'archive':
        final currentFolderName = p.basename(provider.currentPath);
        final res = await CreateArchiveDialog.show(
          context,
          initialName: currentFolderName.isEmpty
              ? 'archive'
              : currentFolderName,
          isMultiSelection: false,
        );
        if (res != null) {
          await provider.createArchive(
            archiveName: res.archiveName,
            format: res.format,
            compressionLevel: res.compressionLevel,
            password: res.password,
            splitSizeMB: res.splitSizeMB,
            deleteSource: res.deleteSource,
            separateArchives: res.separateArchives,
            targetPaths: [provider.currentPath],
            context: context,
          );
        }
        break;
    }
  }

  void _showAddBottomSheet(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(28),
          topRight: Radius.circular(28),
        ),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.grey.withOpacity(0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 4,
                ),
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.create_new_folder_outlined,
                    color: theme.colorScheme.primary,
                    size: 24,
                  ),
                ),
                title: const Text(
                  'New Folder',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                ),
                subtitle: Text(
                  'Create a new directory',
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurface.withOpacity(0.6),
                  ),
                ),
                onTap: () {
                  Navigator.pop(context);
                  _handleMenuAction(context, 'folder', provider);
                },
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 4,
                ),
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.description_outlined,
                    color: theme.colorScheme.primary,
                    size: 24,
                  ),
                ),
                title: const Text(
                  'New File',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                ),
                subtitle: Text(
                  'Create a new empty text document',
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurface.withOpacity(0.6),
                  ),
                ),
                onTap: () {
                  Navigator.pop(context);
                  _handleMenuAction(context, 'file', provider);
                },
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 4,
                ),
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.folder_zip_outlined,
                    color: theme.colorScheme.primary,
                    size: 24,
                  ),
                ),
                title: const Text(
                  'New Archive',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                ),
                subtitle: Text(
                  'Compress current folder contents',
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurface.withOpacity(0.6),
                  ),
                ),
                onTap: () {
                  Navigator.pop(context);
                  _handleMenuAction(context, 'archive', provider);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSortModal(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    bool isAppearanceExpanded = false;
    showModalBottomSheet(
      context: context,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateModal) {
            return SafeArea(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'View & Sort Options',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.cancel_outlined),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Layout Mode',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: () {
                                provider.setGridView(false);
                                setStateModal(() {});
                              },
                              borderRadius: BorderRadius.circular(16),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: !provider.isGridView
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.surfaceVariant,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.view_agenda_outlined,
                                      color: !provider.isGridView
                                          ? theme.colorScheme.onPrimary
                                          : theme.colorScheme.onSurface,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'List View',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: !provider.isGridView
                                            ? theme.colorScheme.onPrimary
                                            : theme.colorScheme.onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: InkWell(
                              onTap: () {
                                provider.setGridView(true);
                                setStateModal(() {});
                              },
                              borderRadius: BorderRadius.circular(16),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: provider.isGridView
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.surfaceVariant,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.grid_view,
                                      color: provider.isGridView
                                          ? theme.colorScheme.onPrimary
                                          : theme.colorScheme.onSurface,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Grid View',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: provider.isGridView
                                            ? theme.colorScheme.onPrimary
                                            : theme.colorScheme.onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Theme(
                        data: theme.copyWith(dividerColor: Colors.transparent),
                        child: Container(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceVariant.withOpacity(
                              0.5,
                            ),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: theme.dividerColor.withOpacity(0.1),
                            ),
                          ),
                          child: ExpansionTile(
                            initiallyExpanded: isAppearanceExpanded,
                            onExpansionChanged: (exp) {
                              isAppearanceExpanded = exp;
                            },
                            leading: Icon(
                              Icons.settings_outlined,
                              color: theme.colorScheme.primary,
                            ),
                            title: Text(
                              'Size & Padding Options',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            childrenPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Icon & Folder Size',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    '${(provider.iconScale * 100).round()}%',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                              Slider(
                                value: provider.iconScale,
                                min: 0.7,
                                max: 1.5,
                                divisions: 8,
                                activeColor: theme.colorScheme.primary,
                                onChanged: (val) {
                                  provider.setIconScale(val);
                                  setStateModal(() {});
                                },
                              ),
                              const SizedBox(height: 12),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Item Padding & Spacing',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    '${(provider.itemPaddingSetting * 100).round()}%',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                              Slider(
                                value: provider.itemPaddingSetting,
                                min: 0.4,
                                max: 2.0,
                                divisions: 16,
                                activeColor: theme.colorScheme.primary,
                                onChanged: (val) {
                                  provider.setItemPaddingSetting(val);
                                  setStateModal(() {});
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Sort By',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Name (A-Z)',
                            FileSortType.nameAsc,
                          ),
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Name (Z-A)',
                            FileSortType.nameDesc,
                          ),
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Newest',
                            FileSortType.dateNewest,
                          ),
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Oldest',
                            FileSortType.dateOldest,
                          ),
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Size (Large)',
                            FileSortType.sizeLargest,
                          ),
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Size (Small)',
                            FileSortType.sizeSmallest,
                          ),
                          _buildSortChip(
                            context,
                            provider,
                            setStateModal,
                            'Type',
                            FileSortType.type,
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: provider.showHiddenFiles
                              ? theme.colorScheme.primary.withOpacity(0.08)
                              : theme.colorScheme.surfaceVariant.withOpacity(
                                  0.4,
                                ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: provider.showHiddenFiles
                                ? theme.colorScheme.primary.withOpacity(0.25)
                                : theme.dividerColor.withOpacity(0.08),
                            width: 1.5,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              provider.showHiddenFiles
                                  ? Icons.visibility_rounded
                                  : Icons.visibility_off_rounded,
                              color: provider.showHiddenFiles
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurface.withOpacity(
                                      0.65,
                                    ),
                              size: 24,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Show Hidden Files',
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 15,
                                        ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Display system files and folders starting with a dot (.)',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurface
                                          .withOpacity(0.55),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch.adaptive(
                              value: provider.showHiddenFiles,
                              activeColor: theme.colorScheme.primary,
                              onChanged: (val) {
                                provider.toggleHiddenFiles();
                                setStateModal(() {});
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color:
                              provider.isFolderOverrideEnabled(
                                provider.currentPath,
                              )
                              ? theme.colorScheme.primary.withOpacity(0.08)
                              : theme.colorScheme.surfaceVariant.withOpacity(
                                  0.4,
                                ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color:
                                provider.isFolderOverrideEnabled(
                                  provider.currentPath,
                                )
                                ? theme.colorScheme.primary.withOpacity(0.25)
                                : theme.dividerColor.withOpacity(0.08),
                            width: 1.5,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.folder_special_outlined,
                              color:
                                  provider.isFolderOverrideEnabled(
                                    provider.currentPath,
                                  )
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurface.withOpacity(
                                      0.65,
                                    ),
                              size: 24,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Only this folder',
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 15,
                                        ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Enable custom sorting specific to this folder',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurface
                                          .withOpacity(0.55),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch.adaptive(
                              value: provider.isFolderOverrideEnabled(
                                provider.currentPath,
                              ),
                              activeColor: theme.colorScheme.primary,
                              onChanged: (val) {
                                provider.setFolderOverrideEnabled(
                                  provider.currentPath,
                                  val,
                                );
                                setStateModal(() {});
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSortChip(
    BuildContext context,
    FileManagerProvider provider,
    StateSetter setStateModal,
    String label,
    FileSortType sortType,
  ) {
    final theme = Theme.of(context);
    final activeSort = provider.getSortTypeForPath(provider.currentPath);
    final isSelected = activeSort == sortType;
    return ActionChip(
      label: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.bold,
          color: isSelected
              ? theme.colorScheme.onPrimary
              : theme.colorScheme.onSurface,
        ),
      ),
      backgroundColor: isSelected
          ? theme.colorScheme.primary
          : theme.colorScheme.surfaceVariant,
      onPressed: () {
        provider.setSortType(sortType);
        if (sortType == FileSortType.type) {
          Navigator.pop(context); // Close the sort sheet
          FileFilterBottomSheet.show(context); // Open filter sheet
        } else {
          setStateModal(() {});
        }
      },
    );
  }

  void _showStorageVolumeModal(
    BuildContext context,
    FileManagerProvider provider,
  ) {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      // Size to content (default caps at 9/16 of the square screen) and scroll if long
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        final connections = NetworkConnectionsService.getConnections().where((c) => c.type != 'saf').toList();
        return SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.grey.withOpacity(0.3),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            'Storage Volumes',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 4.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Local Storage',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        // Same size as Remote Storage's add button, in line with ✓ / 🗑
                        IconButton(
                          icon: const Icon(Icons.create_new_folder_outlined, size: 20),
                          tooltip: 'Add Shortcut',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(width: 48, height: 20),
                          style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                          onPressed: () async {
                            Navigator.pop(ctx);
                            final picked = await InternalFilePickerScreen.show(
                              context,
                              rootPath: provider.storageVolumes.isNotEmpty
                                  ? provider.storageVolumes.first.path
                                  : '/storage/emulated/0',
                              pickDirectory: true,
                              title: 'Add Shortcut',
                              folderActionLabel: 'Add Shortcut',
                            );
                            if (picked != null && picked.isNotEmpty) {
                              for (final path in picked) {
                                final label = p.basename(path).isEmpty
                                    ? path
                                    : p.basename(path);
                                provider.addPinnedFolderShortcut(path, label);
                              }
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  ...provider.storageVolumes.map((vol) {
                    final isSelected = provider.rootPath == vol.path;
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? theme.colorScheme.primary.withOpacity(0.2)
                              : theme.colorScheme.surfaceVariant,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          // Same glyphs as the Home storage cards
                          vol.isInternal
                              ? Icons.phone_android_outlined
                              : (vol.isUsb ? Icons.usb_rounded : Icons.sd_card_outlined),
                          color: isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurface,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        vol.name,
                        style: TextStyle(
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      subtitle: Text(
                        vol.path,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurface.withOpacity(0.6),
                        ),
                      ),
                      trailing: isSelected
                          ? Icon(
                              Icons.check_circle,
                              color: theme.colorScheme.primary,
                            )
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        provider.setRootPath(vol.path);
                        provider.loadDirectory(vol.path);
                      },
                    );
                  }),
                  // Folders picked with Android's folder picker: ⏏ left of ✓
                  ...provider.folderVolumes.map((vol) {
                    // A whole drive picked as a folder: the drive's row has the ✓
                    final isSelected = !provider.isDriveFolder(vol) &&
                        (provider.rootPath == vol.path ||
                            RemotePaths.connId(provider.rootPath) == vol.safConn!.id);
                    final local = !RemotePaths.isRemote(vol.path);
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? theme.colorScheme.primary.withOpacity(0.2)
                              : theme.colorScheme.surfaceVariant,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.folder_outlined,
                          color: isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurface,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        vol.name,
                        style: TextStyle(
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      subtitle: Text(
                        local ? vol.path : 'Android folder',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurface.withOpacity(0.6),
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkResponse(
                            radius: 20,
                            child: Tooltip(
                              message: 'Remove',
                              child: Icon(
                                Icons.eject_rounded,
                                size: 24,
                                color: theme.colorScheme.onSurface.withOpacity(0.7),
                              ),
                            ),
                            onTap: () async {
                              if (!await confirmUnmount(ctx, vol.safConn!) || !ctx.mounted) return;
                              Navigator.pop(ctx);
                              _showStorageVolumeModal(context, provider);
                            },
                          ),
                          if (isSelected) ...[
                            const SizedBox(width: 12),
                            Icon(Icons.check_circle, color: theme.colorScheme.primary),
                          ],
                        ],
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        provider.openConnection(vol.safConn!);
                      },
                    );
                  }),
                  ...provider.pinnedFolderShortcuts.map((item) {
                    final isSelected =
                        provider.rootPath == item.path ||
                        provider.currentPath == item.path;
                    // Same row layout as the volumes above, so icons and text line up
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? theme.colorScheme.primary.withOpacity(0.2)
                              : theme.colorScheme.surfaceVariant,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.folder_special_outlined,
                          color: isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurface,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        item.label,
                        style: TextStyle(
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      subtitle: Text(
                        item.path,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurface.withOpacity(0.6),
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // 🗑 left of ✓, so ✓ stays in the ✓ column of the volumes above.
                          // Bare 24 px icon; an IconButton's 40 px box misaligned it
                          InkResponse(
                            radius: 20,
                            child: const Tooltip(
                              message: 'Remove shortcut',
                              child: Icon(Icons.delete_outline, size: 24, color: Colors.red),
                            ),
                            onTap: () {
                              provider.removePinnedFolderShortcut(item.id);
                              Navigator.pop(ctx);
                              _showStorageVolumeModal(context, provider);
                            },
                          ),
                          if (isSelected) ...[
                            const SizedBox(width: 12),
                            Icon(
                              Icons.check_circle,
                              color: theme.colorScheme.primary,
                            ),
                          ],
                        ],
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        provider.setRootPath(item.path);
                        provider.loadDirectory(item.path);
                      },
                    );
                  }),

                  // Network Connections Section
                  ...[ // shown even with no connections: its title has the add button
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12.0,
                        vertical: 4.0,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Remote Storage',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          // Only as tall as the title, so the gap to the items
                          // below matches "Local Storage" (width kept: lines up with ⏏)
                          IconButton(
                            icon: const Icon(Icons.add_link_rounded, size: 20),
                            tooltip: 'Add Network Connection',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 48, height: 20),
                            style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                            onPressed: () async {
                              Navigator.pop(ctx);
                              final added = await Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) =>
                                      const NetworkConnectionWizardScreen(),
                                ),
                              );
                              if (added == true) {
                                _showStorageVolumeModal(context, provider);
                              }
                            },
                          ),
                        ],
                      ),
                    ),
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
                      // Same row layout as the Local Storage rows above, so icons line up
                      return ListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        leading: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            iconData,
                            color: theme.colorScheme.primary,
                            size: 22,
                          ),
                        ),
                        title: Text(
                          conn.shortName,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                        subtitle: Text(
                          conn.address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurface.withOpacity(0.6),
                          ),
                        ),
                        // No button padding: lines up with the ✓ / 🔗 icons above
                        // A bare icon (an M3 IconButton keeps a 40 px minimum size and
                        // centers the icon in it, which pushed ⏏ left of ✓ / 🔗)
                        // ⏏ left of the ✓ for the connection being browsed, so ✓ stays
                        // in the ✓ column of the volumes above (like a shortcut's 🗑)
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            InkResponse(
                              radius: 20,
                              child: Tooltip(
                                message: 'Unmount',
                                child: Icon(
                                  Icons.eject_rounded,
                                  size: 24,
                                  color: theme.colorScheme.onSurface.withOpacity(0.7),
                                ),
                              ),
                              onTap: () async {
                                if (!await confirmUnmount(ctx, conn) || !ctx.mounted) return;
                                Navigator.pop(ctx);
                                _showStorageVolumeModal(context, provider);
                              },
                            ),
                            if (RemotePaths.connId(provider.rootPath) == conn.id) ...[
                              const SizedBox(width: 12),
                              Icon(Icons.check_circle, color: theme.colorScheme.primary),
                            ],
                          ],
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          provider.openConnection(conn);
                        },
                      );
                    }),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// A network folder that could not be listed: the reason and a Retry button.
  Widget _buildLoadError(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 56, color: theme.colorScheme.error),
            const SizedBox(height: 12),
            Text(
              "Couldn't open this folder",
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              provider.activeTab.loadError ?? '',
              textAlign: TextAlign.center,
              maxLines: 6,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withOpacity(0.7),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => provider.loadDirectory(provider.currentPath),
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<FileManagerProvider>(
      builder: (context, provider, child) {
        final theme = Theme.of(context);
        final isSelectionMode = provider.isSelectionMode;

        if (provider.shouldScrollToHighlight) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_scrollController.hasClients || !provider.shouldScrollToHighlight) return;
            provider.resetScrollToHighlight();
            final index = provider.currentFiles.indexWhere((f) => provider.highlightedPaths.contains(f.path));
            if (index != -1) _scrollToItem(provider, provider.currentFiles[index].path, index);
          });
        }

        return PopScope(
          canPop: !isSelectionMode && !provider.canGoBack && !_addressBarFocused && !_drawerOpen,
          onPopInvoked: (didPop) {
            if (didPop) return;
            if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
              _scaffoldKey.currentState!.closeDrawer();
            } else if (_addressBarFocused) {
              FocusManager.instance.primaryFocus?.unfocus();
            } else if (isSelectionMode) {
              provider.clearSelection();
            } else if (provider.canGoBack) {
              _goBack(provider);
            }
          },
          child: Scaffold(
            key: _scaffoldKey,
            onDrawerChanged: (open) => setState(() => _drawerOpen = open),
            drawer: NFileDrawer(
              toggleTheme: widget.toggleTheme,
              onNavigateTab: widget.onNavigateTab,
            ),
            appBar: AppBar(
              titleSpacing: 0,
              centerTitle: false,
              title: isSelectionMode
                  ? Text(
                      '${provider.selectedPaths.length}/${provider.currentFiles.length}',
                    )
                  : provider.activeTab.isSearchActive
                  ? TextField(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      autofocus: true,
                      style: theme.textTheme.titleMedium,
                      decoration: InputDecoration(
                        hintText: provider.activeTab.searchScope != null
                            ? 'Search ${_scopeLabel(provider, provider.activeTab.searchScope!)}...'
                            : provider.activeTab.currentPath == '/storage/emulated/0'
                                ? 'Search internal storage...'
                                : 'Search in this folder...',
                        hintStyle: TextStyle(
                          color: theme.colorScheme.onSurface.withAlpha(102),
                        ),
                        border: InputBorder.none,
                        suffixIcon: provider.activeTab.searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close, size: 20),
                                onPressed: () {
                                  _searchController.clear();
                                  provider.executeSearchForTab(
                                    provider.activeTabIndex,
                                    '',
                                    provider.activeTab.searchFilter,
                                    context.read<MediaProvider>(),
                                  );
                                },
                              )
                            : null,
                      ),
                      onChanged: (val) {
                        provider.executeSearchForTab(
                          provider.activeTabIndex,
                          val,
                          provider.activeTab.searchFilter,
                          context.read<MediaProvider>(),
                        );
                      },
                    )
                  : _AnimatedTitleButton(
                      onTap: () => _showStorageVolumeModal(context, provider),
                    ),
              bottom: (isSelectionMode || !provider.enableMultipleTabs)
                  ? null
                  : DirectoryTabBar(provider: provider),
              leading: isSelectionMode
                  ? IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => provider.clearSelection(),
                    )
                  : provider.activeTab.isSearchActive
                  ? IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () {
                        provider.toggleSearchForActiveTab();
                      },
                    )
                  : provider.canGoBack
                  ? IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => _goBack(provider),
                    )
                  : Builder(
                      builder: (context) => IconButton(
                        icon: const Icon(Icons.menu),
                        onPressed: () => Scaffold.of(context).openDrawer(),
                      ),
                    ),
              actions: isSelectionMode
                  ? provider.showBottomActionBar
                        ? [
                            IconButton(
                              icon: const Icon(Icons.select_all),
                              tooltip: 'Select All',
                              onPressed: () => provider.selectAll(),
                            ),
                          ]
                        : [
                            IconButton(
                              icon: const Icon(Icons.content_copy),
                              tooltip: 'Copy',
                              onPressed: () {
                                provider.copySelected();
                                // ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied selected items')));
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.content_cut),
                              tooltip: 'Cut',
                              onPressed: () {
                                provider.cutSelected();
                                // ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cut selected items')));
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.edit_outlined),
                              tooltip: 'Rename',
                              onPressed: () async {
                                if (provider.selectedPaths.length == 1) {
                                  final path = provider.selectedPaths.first;
                                  final currentName = p.basename(path);
                                  final newName =
                                      await FileActionDialogs.showTextInputDialog(
                                        context,
                                        title: 'Rename',
                                        hint: 'Enter new name',
                                        initialValue: currentName,
                                        actionText: 'Rename',
                                      );
                                  if (newName != null && newName.isNotEmpty) {
                                    await provider.renameFile(path, newName);
                                    provider.clearSelection();
                                  }
                                } else if (provider.selectedPaths.length > 1) {
                                  await BatchRenameDialog.show(
                                    context,
                                    provider,
                                  );
                                }
                              },
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                color: Colors.redAccent,
                              ),
                              tooltip: 'Delete Selected',
                              onPressed: () async {
                                final confirm =
                                    await FileActionDialogs.showConfirmDialog(
                                      context,
                                      title: 'Delete Selected',
                                      content: FileActionDialogs.deleteMessage(provider.selectedPaths),
                                    );
                                if (confirm) {
                                  await provider.deleteSelected();
                                }
                              },
                            ),
                            PopupMenuButton<String>(
                              icon: const Icon(Icons.more_vert),
                              tooltip: 'More Actions',
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                              position: PopupMenuPosition.under,
                              elevation: 8,
                              onSelected: (action) async {
                                if (action == 'select_all') {
                                  provider.selectAll();
                                } else if (action == 'evict') {
                                  // Drop the cached copies; the files stay on the server
                                  for (final path in provider.selectedPaths.toList()) {
                                    await provider.evictRemoteCache(path);
                                  }
                                  provider.clearSelection();
                                } else if (action == 'share') {
                                  final selectedPaths = provider.selectedPaths
                                      .toList();
                                  await FolderShareService.sharePaths(
                                    context,
                                    selectedPaths,
                                  );
                                  provider.clearSelection();
                                } else if (action == 'pin_to_top') {
                                  final selected = provider.selectedPaths
                                      .toList();
                                  final allPinned = selected.every(
                                    (p) => PinService.isPinned(p),
                                  );
                                  for (final path in selected) {
                                    if (allPinned) {
                                      await PinService.unpin(path);
                                    } else {
                                      await PinService.pin(path);
                                    }
                                  }
                                  provider.refreshDirectoryView();
                                  provider.clearSelection();
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          allPinned
                                              ? 'Unpinned selected item(s)'
                                              : 'Pinned selected item(s) to top',
                                        ),
                                        behavior: SnackBarBehavior.floating,
                                      ),
                                    );
                                  }
                                } else if (action == 'archive') {
                                  final targets = provider.selectedPaths.toList();
                                  final res = await CreateArchiveDialog.show(
                                    context,
                                    initialName: targets.length == 1
                                        ? archiveBaseName(targets.first)
                                        : (p.basename(provider.currentPath).isEmpty ? 'archive' : p.basename(provider.currentPath)),
                                    isMultiSelection: targets.length > 1,
                                    itemCount: targets.length,
                                  );
                                  if (res != null && context.mounted) {
                                    await provider.createArchive(
                                      archiveName: res.archiveName,
                                      format: res.format,
                                      compressionLevel: res.compressionLevel,
                                      password: res.password,
                                      splitSizeMB: res.splitSizeMB,
                                      deleteSource: res.deleteSource,
                                      separateArchives: res.separateArchives,
                                      targetPaths: targets,
                                      context: context,
                                    );
                                    provider.clearSelection();
                                  }
                                } else if (action == 'properties') {
                                  final selectedPaths = provider.selectedPaths
                                      .toList();
                                  if (selectedPaths.isNotEmpty) {
                                    InfoDialog.show(context, selectedPaths);
                                  }
                                }
                              },
                              itemBuilder: (context) {
                                final selected = provider.selectedPaths
                                    .toList();
                                final allPinned =
                                    selected.isNotEmpty &&
                                    selected.every(
                                      (p) => PinService.isPinned(p),
                                    );
                                return [
                                  const PopupMenuItem<String>(
                                    value: 'select_all',
                                    child: Row(
                                      children: [
                                        Icon(Icons.select_all, size: 20),
                                        SizedBox(width: 12),
                                        Text(
                                          'Select All',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  // Any selected network file with a cached copy
                                  if (selected.any(provider.isRemoteCached))
                                    const PopupMenuItem<String>(
                                      value: 'evict',
                                      child: Row(
                                        children: [
                                          Icon(Icons.cloud_rounded, size: 20),
                                          SizedBox(width: 12),
                                          Text(
                                            'Evict cache',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  const PopupMenuItem<String>(
                                    value: 'archive',
                                    child: Row(
                                      children: [
                                        Icon(Icons.folder_zip_outlined, size: 20),
                                        SizedBox(width: 12),
                                        Text(
                                          'Archive',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const PopupMenuItem<String>(
                                    value: 'share',
                                    child: Row(
                                      children: [
                                        Icon(Icons.share_outlined, size: 20),
                                        SizedBox(width: 12),
                                        Text(
                                          'Share',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  PopupMenuItem<String>(
                                    value: 'pin_to_top',
                                    child: Row(
                                      children: [
                                        Icon(
                                          allPinned
                                              ? Icons.push_pin_rounded
                                              : Icons.push_pin_outlined,
                                          size: 20,
                                          color: allPinned
                                              ? Colors.orange
                                              : null,
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          allPinned
                                              ? 'Unpin from Top'
                                              : 'Pin to Top',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const PopupMenuItem<String>(
                                    value: 'properties',
                                    child: Row(
                                      children: [
                                        Icon(Icons.info_outline, size: 20),
                                        const SizedBox(width: 12),
                                        Text(
                                          'Info',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ];
                              },
                            ),
                          ]
                  : provider.showBottomActionBar
                  ? [
                      // Hidden when the floating '+' button is enabled (avoid two add buttons)
                      if (!provider.showFloatingAddButton)
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.add),
                        tooltip: 'Create New',
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        position: PopupMenuPosition.under,
                        elevation: 8,
                        onSelected: (val) =>
                            _handleMenuAction(context, val, provider),
                        itemBuilder: (context) => [
                          const PopupMenuItem(
                            value: 'file',
                            child: Row(
                              children: [
                                Icon(Icons.description_outlined, size: 20),
                                SizedBox(width: 12),
                                Text(
                                  'New File',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'folder',
                            child: Row(
                              children: [
                                Icon(Icons.folder, size: 20),
                                SizedBox(width: 12),
                                Text(
                                  'New Folder',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'archive',
                            child: Row(
                              children: [
                                Icon(Icons.archive_outlined, size: 20),
                                SizedBox(width: 12),
                                Text(
                                  'New Archive',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ]
                  : provider.activeTab.isSearchActive
                  ? null
                  : [
                      // Copies / moves / archive jobs on this folder's storage
                      OperationsButton(provider: provider),
                      IconButton(
                        icon: const Icon(Icons.search),
                        tooltip: 'Global Search',
                        onPressed: () {
                          provider.toggleSearchForActiveTab();
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.settings_outlined),
                        tooltip: 'View & Sort Options',
                        onPressed: () => _showSortModal(context, provider),
                      ),
                      // Hidden when the floating '+' button is enabled (avoid two add buttons)
                      if (!provider.showFloatingAddButton)
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.add),
                        tooltip: 'Create New',
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        position: PopupMenuPosition.under,
                        elevation: 8,
                        onSelected: (val) =>
                            _handleMenuAction(context, val, provider),
                        itemBuilder: (context) => [
                          const PopupMenuItem(
                            value: 'file',
                            child: Row(
                              children: [
                                Icon(Icons.description_outlined, size: 20),
                                SizedBox(width: 12),
                                Text(
                                  'New File',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'folder',
                            child: Row(
                              children: [
                                Icon(Icons.folder, size: 20),
                                SizedBox(width: 12),
                                Text(
                                  'New Folder',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'archive',
                            child: Row(
                              children: [
                                Icon(Icons.archive_outlined, size: 20),
                                SizedBox(width: 12),
                                Text(
                                  'New Archive',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
            ),
            body: Column(
              children: [
                if (provider.showAddressBar) const NFileAddressBar(),
                if (provider.filterType != FileFilterType.all)
                  _buildActiveFilterBanner(context, provider),
                if (provider.activeTab.isSearchActive &&
                    provider.activeTab.searchScope != null)
                  _buildSearchScopeChips(context, provider),
                if (provider.activeTab.isSearchActive)
                  _buildSearchFilterChips(context, provider),
                if (provider.isLoading && provider.currentFiles.isNotEmpty)
                  LinearProgressIndicator(
                    minHeight: 2.5,
                    backgroundColor: theme.colorScheme.primary.withOpacity(0.1),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      theme.colorScheme.primary,
                    ),
                  ),
                Expanded(
                  child: DragTarget<DragPayload>(
                    onWillAccept: (data) {
                      if (data == null || data.paths.isEmpty) return false;
                      final sourceParent = p.dirname(data.paths.first);
                      if (sourceParent == provider.currentPath) return false;
                      if (data.paths.any(
                        (x) =>
                            provider.currentPath == x ||
                            provider.currentPath.startsWith(x + p.separator),
                      ))
                        return false;
                      return true;
                    },
                    onAccept: (data) {
                      if (provider.showDragDropDialog) {
                        DragDropActionDialog.show(
                          context: context,
                          sourcePaths: data.paths,
                          initialTargetPath: provider.currentPath,
                        );
                      } else {
                        for (final path in data.paths) {
                          provider.moveItem(
                            context,
                            path,
                            provider.currentPath,
                          );
                        }
                      }
                    },
                    builder: (context, candidateData, rejectedData) {
                      return GestureDetector(
                        onHorizontalDragEnd: (details) {
                          if (!provider.enableMultipleTabs ||
                              provider.enableSplitScreen ||
                              isSelectionMode) {
                            return;
                          }
                          final velocity = details.primaryVelocity ?? 0.0;
                          // Swipe Left (moves right-to-left) -> Next Tab
                          if (velocity < -300) {
                            if (provider.activeTabIndex <
                                provider.tabs.length - 1) {
                              provider.setActiveTab(
                                provider.activeTabIndex + 1,
                              );
                            } else if (provider.activeTabIndex ==
                                provider.tabs.length - 1) {
                              provider.addTab(provider.rootPath);
                            }
                          }
                          // Swipe Right (moves left-to-right) -> Previous Tab
                          else if (velocity > 300) {
                            if (provider.activeTabIndex > 0) {
                              provider.setActiveTab(
                                provider.activeTabIndex - 1,
                              );
                            }
                          }
                        },
                        behavior: HitTestBehavior.translucent,
                        child: provider.enableSplitScreen
                            ? const Row(
                                children: [
                                  Expanded(child: PaneBrowser(tabIndex: 0)),
                                  Expanded(child: PaneBrowser(tabIndex: 1)),
                                ],
                              )
                            : (provider.isLoading &&
                                  provider.currentFiles.isEmpty)
                            ? const Center(child: CircularProgressIndicator())
                            : provider.needsPermission
                            ? RestrictedFolderBanner(
                                onEnableRoot: () => provider.enableRootMode(),
                                onEnableShizuku: () =>
                                    provider.enableShizukuMode(),
                                isRootAvailable: provider.isRootAvailable,
                              )
                            : (provider.activeTab.loadError != null &&
                                  !provider.activeTab.isSearchActive)
                            ? _buildLoadError(context, provider)
                            : FastScrollbar(
                                controller: _scrollController,
                                enabled: provider.showScrollbar,
                                child: CustomScrollView(
                                controller: _scrollController,
                                physics: const BouncingScrollPhysics(
                                  parent: AlwaysScrollableScrollPhysics(),
                                ),
                                slivers: [
                                  CupertinoSliverRefreshControl(
                                    onRefresh: () => provider.loadDirectory(
                                      provider.currentPath,
                                      showLoading: false,
                                      clearCache: true,
                                    ),
                                  ),
                                  if (!isSelectionMode &&
                                      provider.showFolderFileCount)
                                    SliverToBoxAdapter(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .surfaceVariant
                                              .withOpacity(0.4),
                                          border: Border(
                                            bottom: BorderSide(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .outline
                                                  .withOpacity(0.1),
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.folder,
                                              size: 16,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface
                                                  .withOpacity(0.7),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              'folders: ${provider.currentFiles.where((e) => e.isDirectory).length}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurface
                                                    .withOpacity(0.8),
                                              ),
                                            ),
                                            const SizedBox(width: 20),
                                            Icon(
                                              Icons.description_outlined,
                                              size: 16,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface
                                                  .withOpacity(0.7),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              'files: ${provider.currentFiles.where((e) => !e.isDirectory).length}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurface
                                                    .withOpacity(0.8),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (provider.currentFiles.isEmpty)
                                    SliverFillRemaining(
                                      hasScrollBody: false,
                                      child: Center(
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 24,
                                            vertical: 32,
                                          ),
                                          child:
                                              provider.activeTab.isSearchActive
                                              ? provider
                                                        .activeTab
                                                        .searchQuery
                                                        .isEmpty
                                                    ? Column(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        children: [
                                                          Container(
                                                            padding:
                                                                const EdgeInsets.all(
                                                                  24,
                                                                ),
                                                            decoration: BoxDecoration(
                                                              color:
                                                                  Theme.of(
                                                                        context,
                                                                      )
                                                                      .colorScheme
                                                                      .primary
                                                                      .withOpacity(
                                                                        0.08,
                                                                      ),
                                                              shape: BoxShape
                                                                  .circle,
                                                            ),
                                                            child: Icon(
                                                              Icons.search,
                                                              size: 72,
                                                              color:
                                                                  Theme.of(
                                                                        context,
                                                                      )
                                                                      .colorScheme
                                                                      .primary
                                                                      .withOpacity(
                                                                        0.6,
                                                                      ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 24,
                                                          ),
                                                          Text(
                                                            provider.activeTab.currentPath ==
                                                                        '/storage/emulated/0' ||
                                                                    provider
                                                                            .activeTab
                                                                            .currentPath ==
                                                                        '/' ||
                                                                    provider
                                                                        .activeTab
                                                                        .currentPath
                                                                        .isEmpty
                                                                ? 'Search your storage'
                                                                : 'Search this folder',
                                                            style: Theme.of(context)
                                                                .textTheme
                                                                .titleLarge
                                                                ?.copyWith(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  color: Theme.of(
                                                                    context,
                                                                  ).colorScheme.onSurface,
                                                                ),
                                                          ),
                                                          const SizedBox(
                                                            height: 8,
                                                          ),
                                                          Text(
                                                            provider.activeTab.currentPath ==
                                                                        '/storage/emulated/0' ||
                                                                    provider
                                                                            .activeTab
                                                                            .currentPath ==
                                                                        '/' ||
                                                                    provider
                                                                        .activeTab
                                                                        .currentPath
                                                                        .isEmpty
                                                                ? 'Find any file, folder, document or media instantly across your device'
                                                                : 'Search files and subfolders in this directory',
                                                            textAlign: TextAlign
                                                                .center,
                                                            style: Theme.of(context)
                                                                .textTheme
                                                                .bodyMedium
                                                                ?.copyWith(
                                                                  color: Theme.of(context)
                                                                      .colorScheme
                                                                      .onSurface
                                                                      .withOpacity(0.55),
                                                                ),
                                                          ),
                                                        ],
                                                      )
                                                    : Column(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        children: [
                                                          Container(
                                                            padding:
                                                                const EdgeInsets.all(
                                                                  24,
                                                                ),
                                                            decoration: BoxDecoration(
                                                              color:
                                                                  Theme.of(
                                                                        context,
                                                                      )
                                                                      .colorScheme
                                                                      .primary
                                                                      .withOpacity(
                                                                        0.08,
                                                                      ),
                                                              shape: BoxShape
                                                                  .circle,
                                                            ),
                                                            child: Icon(
                                                              Icons.filter_list,
                                                              size: 72,
                                                              color:
                                                                  Theme.of(
                                                                        context,
                                                                      )
                                                                      .colorScheme
                                                                      .primary
                                                                      .withOpacity(
                                                                        0.6,
                                                                      ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 24,
                                                          ),
                                                          Text(
                                                            'No results found',
                                                            style: Theme.of(context)
                                                                .textTheme
                                                                .titleLarge
                                                                ?.copyWith(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  color: Theme.of(
                                                                    context,
                                                                  ).colorScheme.onSurface,
                                                                ),
                                                          ),
                                                          const SizedBox(
                                                            height: 8,
                                                          ),
                                                          Text(
                                                            'We could not find anything matching "${provider.activeTab.searchQuery}" under ${provider.activeTab.searchFilter}',
                                                            textAlign: TextAlign
                                                                .center,
                                                            style: Theme.of(context)
                                                                .textTheme
                                                                .bodyMedium
                                                                ?.copyWith(
                                                                  color: Theme.of(context)
                                                                      .colorScheme
                                                                      .onSurface
                                                                      .withOpacity(0.55),
                                                                ),
                                                          ),
                                                        ],
                                                      )
                                              : Column(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  children: [
                                                    Container(
                                                      padding:
                                                          const EdgeInsets.all(
                                                            24,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .primary
                                                            .withOpacity(0.08),
                                                        shape: BoxShape.circle,
                                                      ),
                                                      child: Icon(
                                                        Icons.folder_open,
                                                        size: 72,
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .primary
                                                            .withOpacity(0.6),
                                                      ),
                                                    ),
                                                    const SizedBox(height: 24),
                                                    Text(
                                                      'Empty Folder',
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .titleLarge
                                                          ?.copyWith(
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color:
                                                                Theme.of(
                                                                      context,
                                                                    )
                                                                    .colorScheme
                                                                    .onSurface,
                                                          ),
                                                    ),
                                                    const SizedBox(height: 8),
                                                    Text(
                                                      'This directory does not contain any files or subfolders.',
                                                      textAlign:
                                                          TextAlign.center,
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .bodyMedium
                                                          ?.copyWith(
                                                            color:
                                                                Theme.of(
                                                                      context,
                                                                    )
                                                                    .colorScheme
                                                                    .onSurface
                                                                    .withOpacity(
                                                                      0.55,
                                                                    ),
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                        ),
                                      ),
                                    )
                                  else
                                    SliverPadding(
                                      padding: EdgeInsets.only(
                                        bottom: 80,
                                        left: provider.isGridView ? 16 : 0,
                                        right: provider.isGridView ? 16 : 0,
                                        top: 8,
                                      ),
                                      sliver: provider.isGridView
                                          ? SliverGrid(
                                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                                crossAxisCount:
                                                    (MediaQuery.of(
                                                              context,
                                                            ).size.width /
                                                            (110 *
                                                                provider
                                                                    .iconScale))
                                                        .floor()
                                                        .clamp(2, 6),
                                                mainAxisSpacing:
                                                    (12 *
                                                            provider
                                                                .itemPaddingMultiplier)
                                                        .clamp(4.0, 24.0),
                                                crossAxisSpacing:
                                                    (12 *
                                                            provider
                                                                .itemPaddingMultiplier)
                                                        .clamp(4.0, 24.0),
                                                childAspectRatio: 0.75,
                                              ),
                                              delegate: SliverChildBuilderDelegate(
                                                (context, index) => _keyIfTarget(provider, index, () {
                                                  final item = provider
                                                      .currentFiles[index];
                                                  final isSelected = provider
                                                      .selectedPaths
                                                      .contains(item.path);
                                                  if (item.isDirectory) {
                                                    final itemLongPress = () {
                                                      // Checked items uncheck too (no action sheet)
                                                      provider.toggleSelection(item.path);
                                                    };
                                                    return DragDropHandler(
                                                      path: item.path,
                                                      isDirectory: true,
                                                      onLongPress:
                                                          itemLongPress,
                                                      child: FolderGridItem(
                                                        folder: item,
                                                        isSelected: isSelected,
                                                        iconScale:
                                                            provider.iconScale,
                                                        itemPaddingMultiplier:
                                                            provider
                                                                .itemPaddingMultiplier,
                                                        onTap: () {
                                                          if (isSelectionMode) {
                                                            provider
                                                                .toggleSelection(
                                                                  item.path,
                                                                );
                                                          } else {
                                                            _openFolder(
                                                              provider,
                                                              item.path,
                                                            );
                                                          }
                                                        },
                                                        onLongPress:
                                                            provider
                                                                .enableDragDrop
                                                            ? null
                                                            : itemLongPress,
                                                        onIconTap:
                                                            itemLongPress,
                                                        onAction: (action) =>
                                                            _handleAction(
                                                              context,
                                                              action,
                                                              item.path,
                                                            ),
                                                      ),
                                                    );
                                                  } else {
                                                    final itemLongPress = () {
                                                      // Checked items uncheck too (no action sheet)
                                                      provider.toggleSelection(item.path);
                                                    };
                                                    return DragDropHandler(
                                                      path: item.path,
                                                      isDirectory: false,
                                                      onLongPress:
                                                          itemLongPress,
                                                      child: FileGridItem(
                                                        file: item,
                                                        isSelected: isSelected,
                                                        iconScale:
                                                            provider.iconScale,
                                                        itemPaddingMultiplier:
                                                            provider
                                                                .itemPaddingMultiplier,
                                                        onTap: () {
                                                          if (isSelectionMode) {
                                                            provider
                                                                .toggleSelection(
                                                                  item.path,
                                                                );
                                                          } else {
                                                            provider.openFile(
                                                              context,
                                                              item.path,
                                                            );
                                                          }
                                                        },
                                                        onLongPress:
                                                            provider
                                                                .enableDragDrop
                                                            ? null
                                                            : itemLongPress,
                                                        onIconTap:
                                                            itemLongPress,
                                                        onAction: (action) =>
                                                            _handleAction(
                                                              context,
                                                              action,
                                                              item.path,
                                                            ),
                                                      ),
                                                    );
                                                  }
                                                }),
                                                childCount: provider
                                                    .currentFiles
                                                    .length,
                                              ),
                                            )
                                          : SliverList(
                                              delegate: SliverChildBuilderDelegate(
                                                (context, index) => _keyIfTarget(provider, index, () {
                                                  final item = provider
                                                      .currentFiles[index];
                                                  final isSelected = provider
                                                      .selectedPaths
                                                      .contains(item.path);
                                                  if (item.isDirectory) {
                                                    final itemLongPress = () {
                                                      // Checked items uncheck too (no action sheet)
                                                      provider.toggleSelection(item.path);
                                                    };
                                                    return DragDropHandler(
                                                      path: item.path,
                                                      isDirectory: true,
                                                      onLongPress:
                                                          itemLongPress,
                                                      child: FolderItem(
                                                        folder: item,
                                                        isSelected: isSelected,
                                                        iconScale:
                                                            provider.iconScale,
                                                        itemPaddingMultiplier:
                                                            provider
                                                                .itemPaddingMultiplier,
                                                        onTap: () {
                                                          if (isSelectionMode) {
                                                            provider
                                                                .toggleSelection(
                                                                  item.path,
                                                                );
                                                          } else {
                                                            _openFolder(
                                                              provider,
                                                              item.path,
                                                            );
                                                          }
                                                        },
                                                        onLongPress:
                                                            provider
                                                                .enableDragDrop
                                                            ? null
                                                            : itemLongPress,
                                                        onIconTap:
                                                            itemLongPress,
                                                        onAction: (action) =>
                                                            _handleAction(
                                                              context,
                                                              action,
                                                              item.path,
                                                            ),
                                                      ),
                                                    );
                                                  } else {
                                                    final itemLongPress = () {
                                                      // Checked items uncheck too (no action sheet)
                                                      provider.toggleSelection(item.path);
                                                    };
                                                    return DragDropHandler(
                                                      path: item.path,
                                                      isDirectory: false,
                                                      onLongPress:
                                                          itemLongPress,
                                                      child: FileItem(
                                                        file: item,
                                                        isSelected: isSelected,
                                                        iconScale:
                                                            provider.iconScale,
                                                        itemPaddingMultiplier:
                                                            provider
                                                                .itemPaddingMultiplier,
                                                        onTap: () {
                                                          if (isSelectionMode) {
                                                            provider
                                                                .toggleSelection(
                                                                  item.path,
                                                                );
                                                          } else {
                                                            provider.openFile(
                                                              context,
                                                              item.path,
                                                            );
                                                          }
                                                        },
                                                        onLongPress:
                                                            provider
                                                                .enableDragDrop
                                                            ? null
                                                            : itemLongPress,
                                                        onIconTap:
                                                            itemLongPress,
                                                        onAction: (action) =>
                                                            _handleAction(
                                                              context,
                                                              action,
                                                              item.path,
                                                            ),
                                                      ),
                                                    );
                                                  }
                                                }),
                                                childCount: provider
                                                    .currentFiles
                                                    .length,
                                              ),
                                            ),
                                    ),
                                ],
                              ),
                              ),
                      );
                    },
                  ),
                ),
              ],
            ),
            floatingActionButtonLocation: isSelectionMode
                ? null
                : provider.showBottomActionBar
                ? FloatingActionButtonLocation.centerDocked
                : FloatingActionButtonLocation.endFloat,
            floatingActionButton: (() {
              if (provider.hasClipboard) {
                return Padding(
                  padding: EdgeInsets.only(
                    bottom: provider.showBottomActionBar ? 0 : 16,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                  // Cancel: drop the copied / cut items
                  FloatingActionButton.small(
                    heroTag: 'cancel_paste',
                    tooltip: 'Cancel',
                    onPressed: () => provider.clearClipboard(),
                    child: const Icon(Icons.close),
                  ),
                  const SizedBox(width: 12),
                  GestureDetector(
                    onDoubleTap: () async {
                      FileOperationProgressDialog.show(context, provider);
                      // (Hidden: it ended in the background; its notification tells)
                      final shown = await provider.pasteFile(context, clearAfterPaste: false);
                      if (shown && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Pasted (holding clipboard for multiple pastes)',
                            ),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
                    child: FloatingActionButton.extended(
                      heroTag: 'paste_here',
                      onPressed: () async {
                        FileOperationProgressDialog.show(context, provider);
                        final shown = await provider.pasteFile(
                          context,
                          clearAfterPaste: true,
                        );
                        if (shown && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Pasted successfully'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.content_paste),
                      label: const Text('Paste Here'),
                    ),
                  ),
                    ],
                  ),
                );
              }
              if (!isSelectionMode && provider.showFloatingAddButton) {
                return Padding(
                  padding: EdgeInsets.only(
                    bottom: provider.showBottomActionBar ? 0 : 16,
                  ),
                  child: FloatingActionButton(
                    onPressed: () => _showAddBottomSheet(context, provider),
                    // Theme colors, like Paste Here / Cancel (white on the
                    // light dark-mode accent was hard to see)
                    shape: provider.showBottomActionBar
                        ? RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          )
                        : null,
                    child: const Icon(Icons.add, size: 28),
                  ),
                );
              }
              return null;
            })(),
            bottomNavigationBar:
                (isSelectionMode && provider.showBottomActionBar)
                ? SelectionActionBar(provider: provider)
                : !provider.showBottomActionBar
                ? null
                : BottomAppBar(
                    elevation: 8,
                    color: Theme.of(context).colorScheme.surface,
                    shape: const CircularNotchedRectangle(),
                    notchMargin: 8,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.check_box_outlined),
                          tooltip: 'Select Mode',
                          onPressed: () {
                            if (provider.currentFiles.isNotEmpty) {
                              provider.toggleSelection(
                                provider.currentFiles.first.path,
                              );
                            }
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.search),
                          tooltip: 'Global Search',
                          onPressed: () {
                            provider.toggleSearchForActiveTab();
                          },
                        ),
                        const SizedBox(width: 48), // Center dock slot for FAB
                        IconButton(
                          icon: const Icon(Icons.filter_list),
                          tooltip: 'View & Sort Options',
                          onPressed: () => _showSortModal(context, provider),
                        ),
                        IconButton(
                          icon: const Icon(Icons.sd_storage_rounded),
                          tooltip: 'Storage Volumes & SD Card',
                          onPressed: () =>
                              _showStorageVolumeModal(context, provider),
                        ),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _buildActiveFilterBanner(
    BuildContext context,
    FileManagerProvider provider,
  ) {
    final theme = Theme.of(context);
    final filter = provider.filterType;
    String label = '';
    IconData icon = Icons.category_outlined;
    Color color = theme.colorScheme.primary;

    switch (filter) {
      case FileFilterType.all:
        break;
      case FileFilterType.documents:
        label = 'Documents only';
        icon = Icons.description_outlined;
        color = Colors.blueAccent;
        break;
      case FileFilterType.images:
        label = 'Images only';
        icon = Icons.image_outlined;
        color = Colors.purpleAccent;
        break;
      case FileFilterType.audio:
        label = 'Audio only';
        icon = Icons.music_note;
        color = Colors.greenAccent;
        break;
      case FileFilterType.videos:
        label = 'Videos only';
        icon = Icons.movie_outlined;
        color = Colors.redAccent;
        break;
      case FileFilterType.archives:
        label = 'Archives only';
        icon = Icons.archive_outlined;
        color = Colors.brown;
        break;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withOpacity(0.25), width: 1.5),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '$label Filter Active',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: theme.colorScheme.onSurface.withOpacity(0.9),
                ),
              ),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                backgroundColor: color.withOpacity(0.15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () => provider.toggleHideFoldersInFilter(),
              icon: Icon(
                provider.hideFoldersInFilter
                    ? Icons.folder
                    : Icons.lan_outlined,
                color: color,
                size: 15,
              ),
              label: Text(
                provider.hideFoldersInFilter ? 'Show Folders' : 'Hide Folders',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ),
            const SizedBox(width: 10),
            InkWell(
              onTap: () => provider.setFilterType(FileFilterType.all),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.2),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.close, color: color, size: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _scopeLabel(FileManagerProvider provider, String scope) {
    if (scope == FolderTab.searchAllVolumes) return 'all storage';
    for (final v in provider.storageVolumes) {
      if (v.path == scope) return v.name;
    }
    return p.basename(scope);
  }

  /// Global Search only: which storage to search (the folder view's own search
  /// always uses the current folder).
  Widget _buildSearchScopeChips(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    final scopes = <(String, String, IconData)>[
      for (final v in provider.storageVolumes)
        (
          v.path,
          v.name,
          v.isInternal ? Icons.phone_android_outlined : (v.isUsb ? Icons.usb_rounded : Icons.sd_card_outlined),
        ),
      if (provider.storageVolumes.length > 1) (FolderTab.searchAllVolumes, 'All', Icons.all_inclusive_rounded),
    ];
    final current = provider.activeTab.searchScope;
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        children: [
          for (final (path, label, icon) in scopes)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                avatar: Icon(icon, size: 16, color: path == current ? theme.colorScheme.primary : null),
                label: Text(label),
                selected: path == current,
                showCheckmark: false,
                onSelected: (_) => provider.setSearchScope(path, context.read<MediaProvider>()),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchFilterChips(
    BuildContext context,
    FileManagerProvider provider,
  ) {
    final theme = Theme.of(context);
    final activeTab = provider.activeTab;
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: _filters.length,
        itemBuilder: (context, index) {
          final filter = _filters[index];
          final isSelected = filter == activeTab.searchFilter;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              onTap: () {
                provider.executeSearchForTab(
                  provider.activeTabIndex,
                  activeTab.searchQuery,
                  filter,
                  context.read<MediaProvider>(),
                );
              },
              borderRadius: BorderRadius.circular(16),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: isSelected
                      ? theme.colorScheme.primary.withAlpha(38)
                      : theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isSelected
                        ? theme.colorScheme.primary
                        : theme.dividerColor.withAlpha(51),
                    width: 1.5,
                  ),
                ),
                child: Row(
                  children: [
                    if (isSelected) ...[
                      Icon(
                        Icons.check_circle,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      filter,
                      style: TextStyle(
                        fontWeight: isSelected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: isSelected
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurface.withAlpha(178),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _AnimatedTitleButton extends StatefulWidget {
  final VoidCallback onTap;
  const _AnimatedTitleButton({required this.onTap});

  @override
  State<_AnimatedTitleButton> createState() => _AnimatedTitleButtonState();
}

class _AnimatedTitleButtonState extends State<_AnimatedTitleButton>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 100),
    );
    _scaleAnimation = Tween<double>(
      begin: 1.0,
      end: 0.94,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _volumeTitle(FileManagerProvider provider) {
    final path = provider.currentPath;
    // Network folder: the connection's name, e.g. "SMB (192.168.1.10)"
    final conn = RemotePaths.connectionFor(path);
    if (conn != null) return conn.displayName;
    StorageVolume? vol;
    for (final v in provider.storageVolumes) {
      if (path == v.path || path.startsWith('${v.path}/')) {
        if (vol == null || v.path.length > vol.path.length) vol = v;
      }
    }
    return vol?.name ?? 'Files';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Transform.scale(
        scale: _scaleAnimation.value,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            splashColor: theme.colorScheme.primary.withOpacity(0.3),
            highlightColor: theme.colorScheme.primary.withOpacity(0.15),
            onTapDown: (_) => _controller.forward(),
            onTapCancel: () => _controller.reverse(),
            onTap: () {
              _controller.reverse();
              widget.onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: 6.0,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Name of the storage volume being browsed ("Internal Storage",
                  // "SD Card (F929-FA97)", ...); "Files" outside any volume
                  Flexible(
                    child: Text(
                      _volumeTitle(context.watch<FileManagerProvider>()),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 22,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      Icons.keyboard_arrow_down,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
