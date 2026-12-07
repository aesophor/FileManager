import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:path/path.dart' as p;
import '../../services/remote/remote_paths.dart';
import '../../models/folder_tab_model.dart';
import '../../models/file_item_model.dart';
import '../../providers/file_manager_provider.dart';
import '../../providers/media_provider.dart';
import '../../models/drag_payload.dart';
import '../../services/root_shizuku_service.dart';
import 'drag_drop_action_dialog.dart';
import 'package:flutter/services.dart';

class BreadcrumbSegment {
  final String name;
  final String path;
  BreadcrumbSegment({required this.name, required this.path});
}

/// The search's file type choices (the address bar's filter menu, or the
/// chips under the search bar when the address bar is hidden).
const searchFilters = ['All', 'Folders', 'Images', 'Videos', 'Audio', 'Docs'];

class NFileAddressBar extends StatefulWidget {
  const NFileAddressBar({super.key});

  /// Whether the path text field is currently focused (being edited).
  /// Back handlers use this to unfocus it instead of navigating.
  static bool isEditingFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null && ctx.findAncestorWidgetOfExactType<NFileAddressBar>() != null;
  }

  @override
  State<NFileAddressBar> createState() => _NFileAddressBarState();
}

class _NFileAddressBarState extends State<NFileAddressBar> {
  final FocusNode _focusNode = FocusNode();
  final TextEditingController _controller = TextEditingController();
  final LayerLink _layerLink = LayerLink();
  final ScrollController _breadcrumbsScrollController = ScrollController();
  final Map<String, Timer> _hoverTimers = {};
  
  OverlayEntry? _overlayEntry;
  bool _isEditing = false;
  List<FileSystemEntity> _suggestions = [];
  bool _isLoadingSuggestions = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _hideSuggestionsDropdown();
    _focusNode.removeListener(_onFocusChange);
    _controller.removeListener(_onTextChanged);
    _focusNode.dispose();
    _controller.dispose();
    _breadcrumbsScrollController.dispose();
    for (final timer in _hoverTimers.values) {
      timer.cancel();
    }
    _hoverTimers.clear();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus && _isEditing) {
      setState(() {
        _isEditing = false;
      });
      _hideSuggestionsDropdown();
    }
  }

  /// The path the bar shows: Global Search's scope while searching (the tab's
  /// folder can be somewhere else, e.g. a network share opened earlier), else the
  /// current folder; network paths as smb://host/share/... Empty for All Storage.
  String _shownPath(FileManagerProvider provider) {
    final tab = provider.activeTab;
    final path = tab.isSearchActive && tab.searchScope != null ? tab.searchScope! : provider.currentPath;
    if (path == FolderTab.searchAllVolumes) return '';
    return RemotePaths.isRemote(path) ? RemotePaths.display(path) : path;
  }

  void _startEditing() {
    final provider = context.read<FileManagerProvider>();
    _remoteListings.clear(); // fresh network listings each time
    setState(() {
      _isEditing = true;
      // Trailing '/': suggestions list this folder's contents and a name can be
      // typed right after it
      final shown = _shownPath(provider);
      _controller.text = shown.isEmpty || shown.endsWith('/') ? shown : '$shown/';
      _controller.selection = TextSelection.fromPosition(
        TextPosition(offset: _controller.text.length),
      );
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
        _showSuggestionsDropdown();
        _fetchSuggestions();
      }
    });
  }

  void _stopEditing() {
    _focusNode.unfocus();
    setState(() {
      _isEditing = false;
    });
    _hideSuggestionsDropdown();
  }

  void _onTextChanged() {
    if (_focusNode.hasFocus) {
      _fetchSuggestions();
    }
  }

  // --- Breadcrumbs Parser ---
  List<BreadcrumbSegment> _getBreadcrumbs(String path, List<StorageVolume> volumes) {
    final List<BreadcrumbSegment> list = [];

    // Network folder: "<connection name> › share › dir"
    final conn = RemotePaths.connectionFor(path);
    if (conn != null) {
      final start = RemotePaths.rootFor(conn);
      final base = (path == start || path.startsWith('$start/')) ? start : RemotePaths.make(conn.id, '/');
      list.add(BreadcrumbSegment(name: conn.displayName, path: base));
      var current = base;
      for (final part in path.substring(base.length).split('/').where((e) => e.isNotEmpty)) {
        current = '$current/$part';
        list.add(BreadcrumbSegment(name: part, path: current));
      }
      return list;
    }
    
    // Find matched storage volume prefix
    StorageVolume? matchedVol;
    for (final vol in volumes) {
      if (path == vol.path || path.startsWith(vol.path + '/')) {
        if (matchedVol == null || vol.path.length > matchedVol.path.length) {
          matchedVol = vol;
        }
      }
    }

    if (matchedVol != null) {
      list.add(BreadcrumbSegment(name: matchedVol.name, path: matchedVol.path));
      final relative = path.substring(matchedVol.path.length);
      if (relative.isNotEmpty) {
        final parts = relative.split('/').where((e) => e.isNotEmpty).toList();
        String current = matchedVol.path;
        for (final part in parts) {
          current = p.join(current, part);
          list.add(BreadcrumbSegment(name: part, path: current));
        }
      }
    } else {
      // Fallback: Absolute path segments
      list.add(BreadcrumbSegment(name: 'Root', path: '/'));
      final parts = path.split('/').where((e) => e.isNotEmpty).toList();
      String current = '';
      for (final part in parts) {
        current = '$current/$part';
        list.add(BreadcrumbSegment(name: part, path: current));
      }
    }
    return list;
  }

  // --- Dynamic Suggestions Engine ---
  Future<void> _fetchSuggestions() async {
    final provider = context.read<FileManagerProvider>();
    final input = _controller.text.trim();
    if (input.contains('://') || RemotePaths.isRemote(input)) {
      await _fetchRemoteSuggestions(input);
      return;
    }
    _suggestionsError = null;
    if (input.isEmpty) {
      setState(() {
        _suggestions = provider.storageVolumes.map((v) => Directory(v.path)).toList();
        _isLoadingSuggestions = false;
      });
      _overlayEntry?.markNeedsBuild();
      return;
    }

    setState(() {
      _isLoadingSuggestions = true;
    });

    String parentPath;
    String query;

    if (input.endsWith('/')) {
      parentPath = input.substring(0, input.length - 1);
      query = '';
      if (parentPath.isEmpty) parentPath = '/';
    } else {
      // Check if input is a valid existing directory path
      final isDir = await Directory(input).exists();
      if (isDir) {
        parentPath = input;
        query = '';
      } else {
        parentPath = p.dirname(input);
        query = p.basename(input).toLowerCase();
      }
    }

    List<FileSystemEntity> results = [];
    try {
      if (provider.isRestrictedPath(parentPath)) {
        final items = await RootShizukuService.listFiles(
          parentPath,
          useRoot: provider.useRootMode,
          showHiddenFiles: provider.showHiddenFiles,
        );
        for (final item in items) {
          final name = p.basename(item.path);
          if (query.isEmpty || name.toLowerCase().startsWith(query)) {
            results.add(item.isDirectory ? Directory(item.path) : File(item.path));
          }
        }
      } else {
        final dir = Directory(parentPath);
        if (await dir.exists()) {
          await for (final entity in dir.list(recursive: false, followLinks: false)) {
            final name = p.basename(entity.path);
            final isHidden = name.startsWith('.');
            if (!provider.showHiddenFiles && isHidden) {
              continue;
            }
            if (query.isEmpty || name.toLowerCase().startsWith(query)) {
              results.add(entity);
            }
          }
        }
      }

      // Sort folders first, then files
      results.sort((a, b) {
        final aIsDir = a is Directory;
        final bIsDir = b is Directory;
        if (aIsDir && !bIsDir) return -1;
        if (!aIsDir && bIsDir) return 1;
        return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
      });

    } catch (e) {
      debugPrint('Suggestions query error: $e');
    }

    if (mounted) {
      setState(() {
        _suggestions = results;
        _isLoadingSuggestions = false;
      });
      _overlayEntry?.markNeedsBuild();
    }
  }

  /// Suggestions for a network address (smb://host/share/di...): the items of
  /// the folder being typed, as addresses. Listings are cached while editing.
  final Map<String, List<FileItemModel>> _remoteListings = {};

  /// Shown instead of "No matching..." when the server couldn't be listed.
  String? _suggestionsError;

  Future<List<FileItemModel>?> _remoteListing(FileManagerProvider provider, String folder) async {
    final cached = _remoteListings[folder];
    if (cached != null) return cached;
    setState(() => _isLoadingSuggestions = true);
    _overlayEntry?.markNeedsBuild();
    try {
      return _remoteListings[folder] = await provider.listRemoteFolder(folder).timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint('Remote suggestions error: $e');
      return null;
    }
  }

  Future<void> _fetchRemoteSuggestions(String input) async {
    final provider = context.read<FileManagerProvider>();
    final typed = input;
    if (RemotePaths.isRemote(input)) input = RemotePaths.display(input);
    final m = RegExp(r'^([a-zA-Z]+://[^/]+)(/.*)?$').firstMatch(input);
    String? folder;
    var query = '';
    if (m != null) {
      final base = m.group(1)!;
      final rest = m.group(2) ?? '';
      final whole = RemotePaths.parseDisplay(input);
      if (rest.isEmpty || rest == '/') {
        folder = RemotePaths.parseDisplay('$base/');
      } else if (rest.endsWith('/') || whole == provider.currentPath) {
        // "dir/" or the folder being shown: its contents
        folder = whole;
      } else {
        // "dir/na": items of dir starting with "na"; an exact folder name lists
        // that folder instead, like local paths
        folder = RemotePaths.parseDisplay('$base${p.posix.dirname(rest)}');
        query = p.posix.basename(rest).toLowerCase();
        final siblings = folder == null ? null : await _remoteListing(provider, folder);
        if (siblings != null && siblings.any((e) => e.isDirectory && e.name == p.posix.basename(rest))) {
          folder = whole;
          query = '';
        }
      }
    }

    final results = <FileSystemEntity>[];
    String? error;
    if (folder != null) {
      final items = await _remoteListing(provider, folder);
      if (items == null) error = "Can't reach the server";
      for (final item in items ?? const <FileItemModel>[]) {
        if (!provider.showHiddenFiles && item.name.startsWith('.')) continue;
        if (query.isNotEmpty && !item.name.toLowerCase().startsWith(query)) continue;
        final address = RemotePaths.display(item.path);
        results.add(item.isDirectory ? Directory(address) : File(address));
      }
      results.sort((a, b) {
        if ((a is Directory) != (b is Directory)) return a is Directory ? -1 : 1;
        return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
      });
    }
    // A newer keystroke already asked for something else
    if (!mounted || _controller.text.trim() != typed) return;
    setState(() {
      _suggestions = results;
      _suggestionsError = error;
      _isLoadingSuggestions = false;
    });
    _overlayEntry?.markNeedsBuild();
  }

  // --- Show Overlay Dropdown ---
  void _showSuggestionsDropdown() {
    _hideSuggestionsDropdown();
    final provider = context.read<FileManagerProvider>();
    
    _overlayEntry = OverlayEntry(
      builder: (context) {
        final theme = Theme.of(context);
        final size = MediaQuery.of(context).size;
        
        // Tapping anywhere outside the bar and the dropdown applies the typed path.
        // The barrier swallows that tap so it doesn't also hit the file list.
        final bar = _barRect();
        Widget barrier(Rect r) => Positioned.fromRect(
              rect: r,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _commitFromOutsideTap,
              ),
            );
        final dropdown = Positioned(
          width: _layerLink.leaderSize?.width ?? size.width - 32,
          child: CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            offset: const Offset(0, 52), // Float directly under the address bar container
            child: Material(
              elevation: 12,
              borderRadius: BorderRadius.circular(16),
              color: theme.colorScheme.surface.withOpacity(0.95),
              shadowColor: Colors.black.withOpacity(0.4),
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: (size.height * 0.35).clamp(150.0, 300.0),
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: theme.dividerColor.withOpacity(0.15)),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: _isLoadingSuggestions
                      ? const Padding(
                          padding: EdgeInsets.all(16.0),
                          child: Center(
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2.5),
                            ),
                          ),
                        )
                      : _suggestions.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                              child: Text(
                                _suggestionsError ?? 'No matching directories or files found',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurface.withOpacity(0.6),
                                  fontStyle: FontStyle.italic,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              shrinkWrap: true,
                              itemCount: _suggestions.length,
                              itemBuilder: (context, index) {
                                final entity = _suggestions[index];
                                final isDir = entity is Directory;
                                final name = p.basename(entity.path);
                                final fullPath = entity.path;

                                final matchedVol = provider.storageVolumes.firstWhere(
                                  (v) => v.path == fullPath,
                                  orElse: () => StorageVolume(name: '', path: '', isInternal: false),
                                );
                                final displayName = matchedVol.name.isNotEmpty 
                                    ? matchedVol.name 
                                    : (name.isEmpty ? '/' : name);

                                return ListTile(
                                  dense: true,
                                  leading: Icon(
                                    isDir ? Icons.folder : Icons.description_outlined,
                                    size: 20,
                                    color: isDir ? theme.colorScheme.primary : theme.colorScheme.onSurface.withOpacity(0.6),
                                  ),
                                  title: Text(
                                    displayName,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    fullPath,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: theme.colorScheme.onSurface.withOpacity(0.5),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onTap: () {
                                    if (isDir) {
                                      // Tapping a directory suggestion autocompletes the text input
                                      final autocompleted = '$fullPath/';
                                      _controller.text = autocompleted;
                                      _controller.selection = TextSelection.fromPosition(
                                        TextPosition(offset: autocompleted.length),
                                      );
                                      _focusNode.requestFocus(); // Keep focus to allow further diving
                                    } else {
                                      // Tapping a file suggestion closes editor and opens file natively!
                                      _stopEditing();
                                      final remote = fullPath.contains('://') ? RemotePaths.parseDisplay(fullPath) : null;
                                      if (remote != null) {
                                        // The bar's context: the dropdown's is gone once it closes
                                        provider.openFile(this.context, remote);
                                      } else {
                                        provider.openFileNatively(context, fullPath);
                                      }
                                    }
                                  },
                                );
                              },
                            ),
                ),
              ),
            ),
          ),
        );
        if (bar == null) return dropdown;
        // Four strips around the bar, so the bar's own buttons and text stay usable
        return Stack(
          children: [
            barrier(Rect.fromLTRB(0, 0, size.width, bar.top)),
            barrier(Rect.fromLTRB(0, bar.bottom, size.width, size.height)),
            barrier(Rect.fromLTRB(0, bar.top, bar.left, bar.bottom)),
            barrier(Rect.fromLTRB(bar.right, bar.top, size.width, bar.bottom)),
            dropdown,
          ],
        );
      },
    );

    Overlay.of(context).insert(_overlayEntry!);
  }

  /// The address bar's box in the overlay's coordinates.
  Rect? _barRect() {
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null || !box.hasSize) return null;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    return topLeft & box.size;
  }

  /// Tap outside while editing: go to the typed path, or just close when unchanged.
  void _commitFromOutsideTap() {
    if (!_isEditing) return;
    final current = _shownPath(context.read<FileManagerProvider>());
    final typed = _controller.text.trim();
    String norm(String s) => s.length > 1 && s.endsWith('/') ? s.substring(0, s.length - 1) : s;
    if (typed.isEmpty || norm(typed) == norm(current)) {
      _stopEditing();
    } else {
      _stopEditing();
      _submitNavigation();
    }
  }

  void _hideSuggestionsDropdown() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  // --- Go Button & Submitting Navigation ---
  void _submitNavigation() async {
    final path = _controller.text.trim();
    if (path.isEmpty) return;

    final provider = context.read<FileManagerProvider>();
    _focusNode.unfocus();

    // Network address (smb://host/share/dir) of a saved connection
    if (path.contains('://') || RemotePaths.isRemote(path)) {
      final target = RemotePaths.isRemote(path) ? path : RemotePaths.parseDisplay(path);
      if (target != null) {
        provider.loadDirectory(target);
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No saved connection for $path'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    // Check if the path exists
    final isDir = await Directory(path).exists();
    if (isDir) {
      provider.loadDirectory(path);
    } else {
      final isFile = await File(path).exists();
      if (isFile) {
        provider.openFileNatively(context, path);
      } else {
        // Restructured path check for restricted mode folders
        if (provider.isRestrictedPath(path)) {
          provider.loadDirectory(path);
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Path not found: $path', style: const TextStyle(color: Colors.white)),
                behavior: SnackBarBehavior.floating,
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
            );
          }
        }
      }
    }
  }

  /// Icon for the storage volume containing the current path.
  IconData _volumeIcon(FileManagerProvider provider) {
    final tab = provider.activeTab;
    final scope = tab.isSearchActive ? tab.searchScope : null;
    if (scope == FolderTab.searchAllVolumes) return Icons.all_inclusive_rounded;
    final path = scope ?? provider.currentPath;
    if (RemotePaths.isRemote(path)) return Icons.dns_rounded;
    StorageVolume? vol;
    for (final v in provider.storageVolumes) {
      if (path == v.path || path.startsWith('${v.path}/')) {
        if (vol == null || v.path.length > vol.path.length) vol = v;
      }
    }
    if (vol == null) return Icons.folder_outlined;
    if (vol.isInternal) return Icons.phone_android_outlined;
    return vol.isUsb ? Icons.usb_rounded : Icons.sd_card_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final provider = context.watch<FileManagerProvider>();
    // Global Search: show the storage being searched instead of the current folder
    final scope = provider.activeTab.isSearchActive ? provider.activeTab.searchScope : null;
    final breadcrumbs = scope == FolderTab.searchAllVolumes
        ? [BreadcrumbSegment(name: 'All Storage', path: '')]
        : _getBreadcrumbs(scope ?? provider.currentPath, provider.storageVolumes);

    // Auto-scroll breadcrumbs list to the end on path change
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_breadcrumbsScrollController.hasClients && !_isEditing) {
        _breadcrumbsScrollController.animateTo(
          _breadcrumbsScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });

    return CompositedTransformTarget(
      link: _layerLink,
      child: Container(
        height: 48,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceVariant.withOpacity(0.35),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _isEditing ? theme.colorScheme.primary.withOpacity(0.5) : theme.dividerColor.withOpacity(0.1),
            width: _isEditing ? 1.5 : 1.0,
          ),
          boxShadow: _isEditing
              ? [
                  BoxShadow(
                    color: theme.colorScheme.primary.withOpacity(0.08),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  )
                ]
              : null,
        ),
        child: Row(
          children: [
            // Left toggle: shows the current volume (same icons as the Home storage
            // cards); tap to type a path, arrow to cancel while typing
            IconButton(
              tooltip: _isEditing ? 'Cancel' : 'Edit path',
              icon: Icon(
                _isEditing ? Icons.arrow_back : _volumeIcon(provider),
                size: 20,
                color: theme.colorScheme.onSurface.withOpacity(0.6),
              ),
              onPressed: () {
                if (_isEditing) {
                  _stopEditing();
                } else {
                  _startEditing();
                }
              },
            ),
            
            // Editable Input or Segment Breadcrumbs list
            Expanded(
              child: _isEditing
                  ? TextField(
                      focusNode: _focusNode,
                      controller: _controller,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 12),
                        hintText: 'Enter absolute path...',
                      ),
                      textInputAction: TextInputAction.go,
                      keyboardType: TextInputType.text,
                      autocorrect: false,
                      onSubmitted: (_) => _submitNavigation(),
                    )
                  : GestureDetector(
                      onTap: _startEditing,
                      onLongPress: () {
                        final shown = _shownPath(provider);
                        if (shown.isEmpty) return;
                        Clipboard.setData(ClipboardData(text: shown));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Copied: $shown'),
                            behavior: SnackBarBehavior.floating,
                            backgroundColor: theme.colorScheme.secondary,
                            duration: const Duration(seconds: 1),
                          ),
                        );
                      },
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        color: Colors.transparent,
                        alignment: Alignment.centerLeft,
                        child: ListView.builder(
                          controller: _breadcrumbsScrollController,
                          scrollDirection: Axis.horizontal,
                          shrinkWrap: true,
                          physics: const BouncingScrollPhysics(),
                          itemCount: breadcrumbs.length,
                          itemBuilder: (context, index) {
                            final segment = breadcrumbs[index];
                            final isLast = index == breadcrumbs.length - 1;

                            bool isDragOverSegment = false;

                            return Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                StatefulBuilder(
                                  builder: (context, setStateSegment) {
                                    Widget segmentWidget = InkWell(
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () {
                                        // '' = "All Storage" (Global Search): nothing to open
                                        if (segment.path.isNotEmpty) provider.loadDirectory(segment.path);
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                        child: Text(
                                          segment.name,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: isLast ? FontWeight.bold : FontWeight.w500,
                                            color: isLast
                                                ? theme.colorScheme.primary
                                                : theme.colorScheme.onSurface.withOpacity(0.8),
                                          ),
                                        ),
                                      ),
                                    );

                                    if (provider.enableDragDrop) {
                                      final feedback = Material(
                                        color: Colors.transparent,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                                          decoration: BoxDecoration(
                                            color: theme.colorScheme.surface.withOpacity(0.92),
                                            borderRadius: BorderRadius.circular(16),
                                            border: Border.all(color: theme.colorScheme.primary.withOpacity(0.35), width: 1.5),
                                            boxShadow: [
                                              BoxShadow(
                                                color: theme.colorScheme.shadow.withOpacity(0.18),
                                                blurRadius: 16,
                                                offset: const Offset(0, 8),
                                              ),
                                            ],
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.folder,
                                                color: theme.colorScheme.primary,
                                                size: 22,
                                              ),
                                              const SizedBox(width: 10),
                                              Text(
                                                segment.name,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 14,
                                                  color: theme.colorScheme.onSurface,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );

                                      segmentWidget = LongPressDraggable<DragPayload>(
                                        data: DragPayload(path: segment.path, isDirectory: true, paths: [segment.path]),
                                        feedback: feedback,
                                        dragAnchorStrategy: childDragAnchorStrategy,
                                        feedbackOffset: const Offset(0, -30),
                                        delay: const Duration(milliseconds: 500),
                                        child: segmentWidget,
                                      );
                                    }

                                    return DragTarget<DragPayload>(
                                      onWillAccept: (data) {
                                        if (data == null || data.paths.isEmpty) return false;
                                        if (segment.path.isEmpty) return false; // "All Storage"
                                        if (data.paths.contains(segment.path)) return false;
                                        if (data.paths.any((x) => segment.path.startsWith(x + p.separator))) return false;

                                        setStateSegment(() {
                                          isDragOverSegment = true;
                                        });

                                        _hoverTimers[segment.path]?.cancel();
                                        _hoverTimers[segment.path] = Timer(const Duration(milliseconds: 900), () {
                                          if (mounted) {
                                            // '' = "All Storage" (Global Search): nothing to open
                                        if (segment.path.isNotEmpty) provider.loadDirectory(segment.path);
                                          }
                                        });

                                        return true;
                                      },
                                      onLeave: (data) {
                                        setStateSegment(() {
                                          isDragOverSegment = false;
                                        });
                                        _hoverTimers[segment.path]?.cancel();
                                        _hoverTimers.remove(segment.path);
                                      },
                                      onAccept: (data) {
                                        setStateSegment(() {
                                          isDragOverSegment = false;
                                        });
                                        _hoverTimers[segment.path]?.cancel();
                                        _hoverTimers.remove(segment.path);

                                        if (provider.showDragDropDialog) {
                                          DragDropActionDialog.show(
                                            context: context,
                                            sourcePaths: data.paths,
                                            initialTargetPath: segment.path,
                                          );
                                        } else {
                                          Future.wait(data.paths.map((p) => provider.moveItem(context, p, segment.path))).then((_) {
                                            if (mounted) {
                                              provider.loadDirectory(provider.currentPath);
                                            }
                                          });
                                        }
                                      },
                                      builder: (context, candidateData, rejectedData) {
                                        return AnimatedContainer(
                                          duration: const Duration(milliseconds: 200),
                                          decoration: BoxDecoration(
                                            color: isDragOverSegment
                                                ? theme.colorScheme.primary.withOpacity(0.18)
                                                : Colors.transparent,
                                            borderRadius: BorderRadius.circular(8),
                                            border: isDragOverSegment
                                                ? Border.all(color: theme.colorScheme.primary, width: 1.5)
                                                : null,
                                          ),
                                          child: segmentWidget,
                                        );
                                      },
                                    );
                                  },
                                ),
                                if (!isLast)
                                  Icon(
                                    Icons.chevron_right,
                                    size: 14,
                                    color: theme.colorScheme.onSurface.withOpacity(0.35),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
            ),
            
            // Searching: file type filter (All, Folders, Images, ...) as a menu
            if (!_isEditing && provider.activeTab.isSearchActive)
              PopupMenuButton<String>(
                tooltip: 'File type',
                // Under the bar: all six fit on a 720 px screen
                position: PopupMenuPosition.under,
                icon: Icon(
                  Icons.filter_list_rounded,
                  size: 20,
                  // Primary when narrowed to one type, like the selected chip was
                  color: provider.activeTab.searchFilter == 'All'
                      ? theme.colorScheme.onSurface.withOpacity(0.6)
                      : theme.colorScheme.primary,
                ),
                onSelected: (filter) => provider.executeSearchForTab(
                  provider.activeTabIndex,
                  provider.activeTab.searchQuery,
                  filter,
                  context.read<MediaProvider>(),
                ),
                itemBuilder: (context) => [
                  for (final filter in searchFilters)
                    // (Not CheckedPopupMenuItem: its 56 px rows don't fit six
                    // on a 720 px screen)
                    PopupMenuItem(
                      value: filter,
                      height: 40,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 24,
                            child: provider.activeTab.searchFilter == filter
                                ? Icon(Icons.check, size: 20, color: theme.colorScheme.primary)
                                : null,
                          ),
                          const SizedBox(width: 12),
                          Text(filter),
                        ],
                      ),
                    ),
                ],
              ),

            // Right Submit Navigation Button (Visible in edit mode)
            if (_isEditing)
              IconButton(
                icon: Icon(
                  Icons.arrow_forward_rounded,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                onPressed: _submitNavigation,
              ),
          ],
        ),
      ),
    );
  }
}
