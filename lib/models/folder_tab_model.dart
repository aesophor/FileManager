import 'file_item_model.dart';

class FolderTab {
  final String id;
  String currentPath;
  List<FileItemModel> currentFiles;
  bool isLoading;
  bool isRestrictedMode;
  bool needsPermission;
  bool useRootMode;
  bool useShizukuMode;
  bool isRootAvailable;
  final Set<String> selectedPaths;
  double scrollOffset;
  final Map<String, double> scrollPositions;
  bool isPinned;
  /// Why the folder couldn't be listed (network folders), shown instead of the list.
  String? loadError;
  /// This tab's browsing root (where Back stops), kept while another tab is
  /// active so switching back doesn't re-derive it (not saved).
  String? rootPath;
  /// Bumped by every folder load; a load that finishes after a newer one started
  /// is dropped (a slow network listing must not replace a later folder).
  int loadToken = 0;

  // Tab-specific search state
  String searchQuery;
  String searchFilter;
  List<FileItemModel> searchResults;
  bool isSearching;
  bool isSearchActive;
  /// Global Search scope: a storage volume's path or [searchAllVolumes]; null for
  /// the folder view's own search (the current folder and below).
  String? searchScope;
  static const searchAllVolumes = '*';

  FolderTab({
    required this.id,
    required this.currentPath,
    this.currentFiles = const [],
    this.isLoading = false,
    this.isRestrictedMode = false,
    this.needsPermission = false,
    this.useRootMode = false,
    this.useShizukuMode = false,
    this.isRootAvailable = false,
    Set<String>? selectedPaths,
    this.scrollOffset = 0.0,
    Map<String, double>? scrollPositions,
    this.isPinned = false,
    this.searchQuery = '',
    this.searchFilter = 'All',
    this.searchResults = const [],
    this.isSearching = false,
    this.isSearchActive = false,
  }) : selectedPaths = selectedPaths ?? {},
       scrollPositions = scrollPositions ?? {};

  List<FileItemModel> get displayFiles => isSearchActive ? searchResults : currentFiles;
  bool get displayLoading => isSearchActive ? isSearching : isLoading;
}
