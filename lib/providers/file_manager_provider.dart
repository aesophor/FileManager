import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import '../models/file_item_model.dart';
import '../models/folder_tab_model.dart';
import '../models/file_filter_type.dart';
import 'package:mime/mime.dart';
import 'package:open_filex/open_filex.dart';
import '../ui/screens/image_viewer_screen.dart';
import '../ui/screens/text_editor_screen.dart';
import '../ui/screens/document_viewer_screen.dart';
import '../ui/screens/archive_viewer_screen.dart';
import '../ui/screens/database_reader_screen.dart';
import '../services/native_archive_service.dart';
import '../services/archive_service.dart';
import '../services/apk_installer_service.dart';
import '../ui/widgets/extract_archive_dialog.dart';
import '../core/utils.dart';
import '../services/preferences_service.dart';
import '../services/root_shizuku_service.dart';
import '../services/recycle_bin_service.dart';
import '../ui/widgets/conflict_dialog.dart';
import '../ui/widgets/file_action_dialogs.dart';
import '../services/background_archive_service.dart';
import '../services/pin_service.dart';
import '../models/network_connection_model.dart';
import '../services/remote/google_drive_client.dart';
import '../services/remote/remote_client.dart';
import '../services/remote/on_phone_files.dart';
import '../services/remote/remote_paths.dart';
import '../services/network_connections_service.dart';
import '../services/remote/remote_sessions.dart';
import '../services/remote/saf_client.dart';
import '../ui/widgets/file_operation_progress_dialog.dart';
import 'media_provider.dart';
import '../services/operations_tracker.dart';
import '../services/progress_notifications.dart';
import '../services/open_with_service.dart';

enum FileSortType {
  nameAsc,
  nameDesc,
  dateNewest,
  dateOldest,
  sizeLargest,
  sizeSmallest,
  type,
}

class StorageVolume {
  final String name;
  final String path;
  final bool isInternal;
  /// USB drive (OTG) rather than an SD card
  final bool isUsb;
  /// A folder picked with Android's folder picker (SAF), listed with the
  /// local storage. [path] is its real folder when it has one, else its
  /// /@remote path.
  final NetworkConnectionModel? safConn;
  int totalBytes;
  int usedBytes;

  StorageVolume({
    required this.name,
    required this.path,
    required this.isInternal,
    this.isUsb = false,
    this.safConn,
    this.totalBytes = 0,
    this.usedBytes = 0,
  });

  /// Second line of its storage card and drawer row: its folder; another
  /// app's storage (Termux): where its files really are when the app says,
  /// else its saf:// address.
  String get subtitle => safConn != null && RemotePaths.isRemote(path) ? safConn!.hostLabel : path;
}

int _calculateDirectorySizeSync(String path) {
  int totalSize = 0;
  try {
    final dir = Directory(path);
    if (dir.existsSync()) {
      final List<FileSystemEntity> entities = dir.listSync(followLinks: false);
      for (final entity in entities) {
        if (entity is File) {
          try {
            totalSize += entity.lengthSync();
          } catch (_) {}
        } else if (entity is Directory) {
          try {
            totalSize += _calculateDirectorySizeSync(entity.path);
          } catch (_) {}
        }
      }
    }
  } catch (_) {}
  return totalSize;
}

class FileManagerProvider extends ChangeNotifier {
  late final AppLifecycleListener _lifecycle;
  Timer? _editSweep;

  @override
  void dispose() {
    _lifecycle.dispose();
    _editSweep?.cancel();
    super.dispose();
  }

  static const MethodChannel _storageChannel = MethodChannel('dev.aesophor.filemanager/storage');

  FileManagerProvider() {
    // Back from another app: upload what it changed in cached network files
    _lifecycle = AppLifecycleListener(onResume: () {
      unawaited(syncEditedRemoteCopies());
      // Many editors save only once they are off screen, i.e. after we are shown
      _sweepEditsLater();
    });
    // SD card / USB drive mounted or removed while the app runs: refresh the volumes
    _storageChannel.setMethodCallHandler((call) async {
      if (call.method == 'storageVolumesChanged') await _onStorageVolumesChanged();
    });
    _sortType = PreferencesService.getSortType();
    _isGridView = PreferencesService.getIsGridView();
    _iconScale = PreferencesService.getIconScale();
    _itemPaddingSetting = PreferencesService.getItemPaddingSetting();
    _showHiddenFiles = PreferencesService.getShowHiddenFiles();
    _showFloatingAddButton = PreferencesService.getShowFloatingAddButton();
    _defaultToBrowseScreen = PreferencesService.getDefaultToBrowseScreen();
    _showFolderFileCount = PreferencesService.getShowFolderFileCount();
    _showBottomActionBar = PreferencesService.getShowBottomActionBar();
    _showMediaPreviews = PreferencesService.getShowMediaPreviews();
    _enableMultipleTabs = PreferencesService.getEnableMultipleTabs();
    _enableSplitScreen = PreferencesService.getEnableSplitScreen();
    // Multiple tabs and split screen are one or the other (both were on
    // before they excluded each other: split screen stays)
    if (_enableMultipleTabs && _enableSplitScreen) {
      _enableMultipleTabs = false;
      PreferencesService.saveEnableMultipleTabs(false);
    }
    _accentColorOption = PreferencesService.getAccentColor();
    _fontFamilyOption = PreferencesService.getFontFamily();
    _customFontPath = PreferencesService.getCustomFontPath();
    _folderIconOption = PreferencesService.getFolderIconStyle();
    unawaited(PreferencesService.dropPinnedFolderShortcuts());
    unawaited(_dropOwnProviderBookmarks());
    _hideNavigationBar = PreferencesService.getHideNavigationBar();
    _skipOpenWithDialog = PreferencesService.getSkipOpenWithDialog();
    _showAddressBar = PreferencesService.getShowAddressBar();
    _amoledMode = PreferencesService.getAmoledMode();
    _showRecentFiles = PreferencesService.getShowRecentFiles();
    _enableFolderHighlight = PreferencesService.getEnableFolderHighlight();
    _folderSortTypes = PreferencesService.getFolderSortTypes();
    _enableDragDrop = PreferencesService.getEnableDragDrop();
    _showDragDropDialog = PreferencesService.getShowDragDropDialog();
    _use24HourFormat = PreferencesService.getUse24HourFormat();
    _hideTimeAndDate = PreferencesService.getHideTimeAndDate();
    _showFolderContentsCount = PreferencesService.getShowFolderContentsCount();
    _showFolderSizes = PreferencesService.getShowFolderSizes();
    _adaptiveMultiLineNames = PreferencesService.getAdaptiveMultiLineNames();
    _hideActionMenuButtons = PreferencesService.getHideActionMenuButtons();
    _trailingInfoType = PreferencesService.getTrailingInfoType();
    _hideActionText = PreferencesService.getHideActionText();
    _disableLeftBackGesture = PreferencesService.getDisableLeftBackGesture();
    _rememberLastFolder = PreferencesService.getRememberLastFolder();
    _exitOption = PreferencesService.getExitOption();

    // One-time migration: reset PDF (and other documents) default open action to 'native' if it was set to 'external'
    if (!PreferencesService.getPdfResetDone()) {
      const docExts = ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.epub', '.odt'];
      for (final ext in docExts) {
        if (PreferencesService.getDefaultOpenAction(ext) == 'external') {
          PreferencesService.saveDefaultOpenAction(ext, 'native');
        }
      }
      PreferencesService.savePdfResetDone();
    }

    // Synchronously load cached storage sizes and pre-populate internal storage volume
    // to prevent any visual delay, shimmer, or refreshing animation on app startup!
    _totalStorageBytes = PreferencesService.getCachedTotalStorage();
    _usedStorageBytes = PreferencesService.getCachedUsedStorage();

    if (_totalStorageBytes > 0) {
      _storageVolumes = [
        StorageVolume(
          name: 'Internal Storage',
          path: '/storage/emulated/0',
          isInternal: true,
          totalBytes: _totalStorageBytes,
          usedBytes: _usedStorageBytes,
        )
      ];
    } else {
      _storageVolumes = [];
    }
  }

  final ValueNotifier<FileOperationProgress?> progressNotifier = ValueNotifier<FileOperationProgress?>(null);
  bool _isOperationCancelled = false;

  void cancelOperation() {
    _isOperationCancelled = true;
    // Network transfers can be stuck waiting on the server: the pending call
    // fails right away and its session is dropped (the next action reconnects).
    // Only this operation's: ones hidden earlier, and edits being uploaded,
    // keep going
    _visibleTransfer?.cancel();
    final open = _openAbort;
    if (open != null && !open.isCompleted) open.complete();
  }

  /// Cancel of the download in [localPathFor] (it has no [_TransferRun]).
  Completer<void>? _openAbort;

  /// The copy / move whose progress dialog is showing.
  _TransferRun? _visibleTransfer;

  /// Whether the progress dialog can be hidden: the copy / move keeps going
  /// in the background, its progress in an Android notification (uploads also
  /// in the folder view's upload queue).
  bool get canHideOperation => _visibleTransfer?.hideable ?? false;

  /// Whether the operation in the progress dialog is a move (not the clipboard's
  /// state: that may have been cleared, or filled again while another one runs).
  bool get isMoveOperation => _visibleTransfer?.isCut ?? _isCut;

  /// Progress dialog > Hide.
  Future<void> hideOperation() async {
    final run = _visibleTransfer;
    if (run == null || !run.hideable) return;
    run.hidden = true;
    run.wasHidden = true;
    _visibleTransfer = null;
    run.last = progressNotifier.value;
    progressNotifier.value = null; // the dialog closes itself
    run.holdWork();
    run.onHide?.call();
    try {
      if (!await Permission.notification.isGranted) await Permission.notification.request();
    } catch (_) {}
    // Where it is by now (what was reported during the prompt wasn't shown)
    run.lastPct = -1;
    _reportRun(run, run.last);
  }

  /// No progress dialog is up (copy / move or compress / extract): a hidden
  /// operation's can be brought back.
  bool get noProgressDialog {
    final archive = BackgroundArchiveService.instance.activeOperation.value;
    return _visibleTransfer == null &&
        progressNotifier.value == null &&
        (archive == null || archive.isRunningInBackground);
  }

  /// Whether tapping [run]'s entry in the operations list can bring back its
  /// progress dialog (hidden, still running, no other dialog up).
  bool _canShowRun(_TransferRun run) => run.hidden && run.hideable && !run.finished && noProgressDialog;

  /// Operations list > tap: the hidden copy / move goes back to its full-screen
  /// progress dialog (and its notification away).
  void _showRun(BuildContext context, _TransferRun run, String name) {
    if (!_canShowRun(run)) return;
    run.hidden = false;
    run.lastPct = -1;
    _visibleTransfer = run;
    ProgressNotifications.cancel(run.notificationId);
    progressNotifier.value = run.last ??
        FileOperationProgress(
          totalFiles: 1,
          currentFileIndex: 1,
          currentFileName: name,
          percentage: 0,
          speedMBs: 0,
          eta: Duration.zero,
          totalBytes: 1,
          bytesProcessed: 0,
        );
    FileOperationProgressDialog.show(context, this);
  }

  /// Which storage [path] is on, for the operations list of each folder view:
  /// a network connection, or the local volume / picked folder holding it.
  String storageKeyFor(String path) {
    if (RemotePaths.isRemote(path)) return 'remote:${RemotePaths.connId(path)}';
    String? best;
    for (final v in [..._storageVolumes, ..._folderVolumes]) {
      if (RemotePaths.isRemote(v.path)) continue;
      if ((path == v.path || path.startsWith('${v.path}/')) && (best == null || v.path.length > best.length)) {
        best = v.path;
      }
    }
    return best ?? '/';
  }

  /// [path] as shown in the operations list ("Internal Storage/Download").
  String displayLocation(String path) {
    if (RemotePaths.isRemote(path)) return RemotePaths.display(path);
    StorageVolume? best;
    for (final v in [..._storageVolumes, ..._folderVolumes]) {
      if (RemotePaths.isRemote(v.path)) continue;
      if ((path == v.path || path.startsWith('${v.path}/')) && (best == null || v.path.length > best.path.length)) {
        best = v;
      }
    }
    if (best == null) return path;
    return path == best.path ? best.name : '${best.name}${path.substring(best.path.length)}';
  }

  /// Adds a copy / move entry for top-level item [src] going into [destDir].
  OngoingOperation _trackItem(_TransferRun run, String src, String destDir, {bool canOpen = true}) {
    final name = p.basename(src);
    return OperationsTracker.instance.add(
      kind: run.isCut ? OperationKind.move : OperationKind.copy,
      name: name,
      destination: displayLocation(destDir),
      // (A cache copy on its way to a server, after Compress / Extract there:
      // listed under the server only)
      storages: () => {if (!src.contains('/remote_cache/')) storageKeyFor(src), storageKeyFor(destDir)},
      canOpen: canOpen ? () => _canShowRun(run) : null,
      open: canOpen ? (context) => _showRun(context, run, name) : null,
    );
  }

  /// Progress of [run]: the dialog, or its notification once hidden.
  void _reportRun(_TransferRun run, FileOperationProgress? v) {
    if (!run.hidden) {
      // (Not one without a dialog, e.g. a drag and drop to a server, while a
      // paste started since has the dialog)
      if (identical(_visibleTransfer, run)) progressNotifier.value = v;
      return;
    }
    if (v == null || run.finished) return;
    run.last = v;
    final pct = (v.percentage.clamp(0.0, 1.0) * 100).floor();
    if (pct == run.lastPct) return; // a notification update per percent
    run.lastPct = pct;
    final n = v.totalFiles;
    ProgressNotifications.show(
      run.notificationId,
      title: '${run.isCut ? 'Moving' : 'Copying'} $n item${n == 1 ? '' : 's'}',
      message: '${v.currentFileName} · $pct%',
      progress: v.percentage,
      onCancel: run.cancel, // (also frees a transfer stuck on the server)
    );
  }

  /// [run] is over: the dialog closes, or its notification shows [message].
  void _finishRun(_TransferRun run, {required String message, bool failed = false}) {
    run.finished = true;
    run.releaseWork();
    final visible = identical(_visibleTransfer, run);
    if (visible) _visibleTransfer = null;
    if (!run.hidden) {
      // (Only its own dialog: not the one of an operation started since)
      if (visible) progressNotifier.value = null;
      return;
    }
    if (run.cancelled) {
      ProgressNotifications.cancel(run.notificationId);
    } else {
      ProgressNotifications.finish(
        run.notificationId,
        title: failed ? '${run.isCut ? 'Move' : 'Copy'} failed' : (run.isCut ? 'Moved' : 'Copied'),
        message: message,
        failed: failed,
      );
    }
  }

  void reloadPreferences() {
    _sortType = PreferencesService.getSortType();
    _isGridView = PreferencesService.getIsGridView();
    _iconScale = PreferencesService.getIconScale();
    _itemPaddingSetting = PreferencesService.getItemPaddingSetting();
    _showHiddenFiles = PreferencesService.getShowHiddenFiles();
    _showFloatingAddButton = PreferencesService.getShowFloatingAddButton();
    _defaultToBrowseScreen = PreferencesService.getDefaultToBrowseScreen();
    _showFolderFileCount = PreferencesService.getShowFolderFileCount();
    _showBottomActionBar = PreferencesService.getShowBottomActionBar();
    _showMediaPreviews = PreferencesService.getShowMediaPreviews();
    _enableMultipleTabs = PreferencesService.getEnableMultipleTabs();
    _enableSplitScreen = PreferencesService.getEnableSplitScreen();
    // Multiple tabs and split screen are one or the other (both were on
    // before they excluded each other: split screen stays)
    if (_enableMultipleTabs && _enableSplitScreen) {
      _enableMultipleTabs = false;
      PreferencesService.saveEnableMultipleTabs(false);
    }
    _accentColorOption = PreferencesService.getAccentColor();
    _fontFamilyOption = PreferencesService.getFontFamily();
    _customFontPath = PreferencesService.getCustomFontPath();
    _folderIconOption = PreferencesService.getFolderIconStyle();
    _hideNavigationBar = PreferencesService.getHideNavigationBar();
    _skipOpenWithDialog = PreferencesService.getSkipOpenWithDialog();
    _showAddressBar = PreferencesService.getShowAddressBar();
    _amoledMode = PreferencesService.getAmoledMode();
    _showRecentFiles = PreferencesService.getShowRecentFiles();
    _enableFolderHighlight = PreferencesService.getEnableFolderHighlight();
    _folderSortTypes = PreferencesService.getFolderSortTypes();
    _enableDragDrop = PreferencesService.getEnableDragDrop();
    _showDragDropDialog = PreferencesService.getShowDragDropDialog();
    _use24HourFormat = PreferencesService.getUse24HourFormat();
    _hideTimeAndDate = PreferencesService.getHideTimeAndDate();
    _showFolderContentsCount = PreferencesService.getShowFolderContentsCount();
    _showFolderSizes = PreferencesService.getShowFolderSizes();
    _adaptiveMultiLineNames = PreferencesService.getAdaptiveMultiLineNames();
    _hideActionMenuButtons = PreferencesService.getHideActionMenuButtons();
    _trailingInfoType = PreferencesService.getTrailingInfoType();
    _hideActionText = PreferencesService.getHideActionText();
    _disableLeftBackGesture = PreferencesService.getDisableLeftBackGesture();
    _rememberLastFolder = PreferencesService.getRememberLastFolder();
    _exitOption = PreferencesService.getExitOption();
    _showRestrictedDirectories = PreferencesService.getShowRestrictedDirectories();
    _showScrollbar = PreferencesService.getShowScrollbar();
    _expandDrawerStorage = PreferencesService.getExpandDrawerStorage();
    _showPermissions = PreferencesService.getShowPermissions();
    _hiddenDrawerItems = PreferencesService.getHiddenDrawerItems().toSet();
    for (final k in cardKinds) {
      _cardColors[k] = PreferencesService.getCardColor(k);
    }
    _homeSectionOrder = _normalizeSections(PreferencesService.getHomeSectionOrder());
    _hiddenHomeSections = (PreferencesService.getHiddenHomeSections() ?? defaultHiddenHomeSections).toSet();
    _collapsedHomeSections = PreferencesService.getCollapsedHomeSections().toSet();
    // Settings Restore: apply what only takes effect when toggled or at launch
    _applyNavigationBar();
    if (_customFontPath != null) _loadCustomFont(_customFontPath!);
    notifyListeners();
  }

  String _accentColorOption = 'blue';
  String get accentColorOption => _accentColorOption;

  void setAccentColorOption(String val) {
    if (_accentColorOption == val) return;
    _accentColorOption = val;
    PreferencesService.saveAccentColor(val);
    notifyListeners();
  }

  String _fontFamilyOption = 'default';
  String get fontFamilyOption => _fontFamilyOption;

  void setFontFamilyOption(String val) {
    if (_fontFamilyOption == val) return;
    _fontFamilyOption = val;
    PreferencesService.saveFontFamily(val);
    notifyListeners();
  }

  String? _customFontPath;
  String? get customFontPath => _customFontPath;

  Future<bool> setCustomFontPath(String? path) async {
    if (path != null) {
      final file = File(path);
      if (!file.existsSync()) return false;
      _customFontPath = path;
      await PreferencesService.saveCustomFontPath(path);
      if (!await _loadCustomFont(path)) return false;
    } else {
      _customFontPath = null;
      await PreferencesService.saveCustomFontPath(null);
    }
    notifyListeners();
    return true;
  }

  /// Loads the font file into the running app as 'CustomFont'.
  Future<bool> _loadCustomFont(String path) async {
    try {
      final file = File(path);
      if (!file.existsSync()) return false;
      final loader = FontLoader('CustomFont');
      final bytes = await file.readAsBytes();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      return true;
    } catch (e) {
      debugPrint('Error loading custom font: $e');
      return false;
    }
  }

  bool _disableLeftBackGesture = false;
  bool get disableLeftBackGesture => _disableLeftBackGesture;

  void toggleDisableLeftBackGesture() {
    _disableLeftBackGesture = !_disableLeftBackGesture;
    PreferencesService.saveDisableLeftBackGesture(_disableLeftBackGesture);
    notifyListeners();
  }

  String _folderIconOption = 'solid';
  String get folderIconOption => _folderIconOption;

  void setFolderIconOption(String val) {
    if (_folderIconOption == val) return;
    _folderIconOption = val;
    PreferencesService.saveFolderIconStyle(val);
    notifyListeners();
  }

  FileSortType _sortType = FileSortType.nameAsc;
  FileSortType get sortType => _sortType;

  Map<String, FileSortType> _folderSortTypes = {};
  Map<String, FileSortType> get folderSortTypes => _folderSortTypes;

  bool isFolderOverrideEnabled(String path) {
    return _folderSortTypes.containsKey(path);
  }

  void setFolderOverrideEnabled(String path, bool enabled) {
    if (enabled) {
      _folderSortTypes[path] = getSortTypeForPath(path);
    } else {
      _folderSortTypes.remove(path);
    }
    PreferencesService.saveFolderSortTypes(_folderSortTypes);
    
    if (_tabs.isNotEmpty && currentPath == path) {
      final folders = currentFiles.where((e) => e.isDirectory).toList();
      final files = currentFiles.where((e) => !e.isDirectory).toList();
      _sortList(folders, path);
      _sortList(files, path);
      activeTab.currentFiles = [...folders, ...files];
    }
    notifyListeners();
  }

  FileSortType getSortTypeForPath(String path) {
    return _folderSortTypes[path] ?? _sortType;
  }

  void setSortType(FileSortType type) {
    final path = currentPath;
    final hasOverride = isFolderOverrideEnabled(path);
    
    if (hasOverride) {
      if (_folderSortTypes[path] == type) return;
      _folderSortTypes[path] = type;
      PreferencesService.saveFolderSortTypes(_folderSortTypes);
    } else {
      if (_sortType == type) return;
      _sortType = type;
      PreferencesService.saveSortType(_sortType);
    }
    
    if (_tabs.isNotEmpty) {
      final folders = currentFiles.where((e) => e.isDirectory).toList();
      final files = currentFiles.where((e) => !e.isDirectory).toList();
      _sortList(folders, path);
      _sortList(files, path);
      activeTab.currentFiles = [...folders, ...files];
    }
    notifyListeners();
  }

  FileFilterType _filterType = FileFilterType.all;
  FileFilterType get filterType => _filterType;

  void setFilterType(FileFilterType type) {
    if (_filterType == type) return;
    _filterType = type;
    loadDirectory(currentPath, showLoading: false);
    notifyListeners();
  }

  bool _hideFoldersInFilter = false;
  bool get hideFoldersInFilter => _hideFoldersInFilter;

  void toggleHideFoldersInFilter() {
    _hideFoldersInFilter = !_hideFoldersInFilter;
    if (_tabs.isNotEmpty) {
      loadDirectory(currentPath, showLoading: false);
    }
    notifyListeners();
  }

  static bool matchesFilterForType(String path, FileFilterType filter) {
    switch (filter) {
      case FileFilterType.all:
        return true;
      case FileFilterType.documents:
        final lower = path.toLowerCase();
        const docExts = ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.txt', '.csv', '.odt', '.ods', '.odp', '.rtf', '.epub'];
        return docExts.any((ext) => lower.endsWith(ext)) || FileUtils.isTextOrCode(path);
      case FileFilterType.images:
        return FileUtils.isImage(path);
      case FileFilterType.audio:
        return FileUtils.isAudio(path);
      case FileFilterType.videos:
        return FileUtils.isVideo(path);
      case FileFilterType.archives:
        return FileUtils.isArchive(path);
    }
  }

  bool _matchesFilter(String path) {
    return matchesFilterForType(path, _filterType);
  }

  final Map<String, int> _folderMatchingFileCounts = {};

  Future<int> getMatchingFileCount(String folderPath, FileFilterType filter) async {
    final cacheKey = '$folderPath:${filter.name}';
    if (_folderMatchingFileCounts.containsKey(cacheKey)) {
      return _folderMatchingFileCounts[cacheKey]!;
    }

    int count = 0;
    try {
      final dir = Directory(folderPath);
      if (await dir.exists()) {
        final List<FileSystemEntity> entities = await dir.list().toList();
        for (var entity in entities) {
          if (entity is File) {
            if (matchesFilterForType(entity.path, filter)) {
              count++;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error counting matching files in $folderPath: $e');
    }

    _folderMatchingFileCounts[cacheKey] = count;
    return count;
  }

  String getFilterTypeName(FileFilterType filter, int count) {
    switch (filter) {
      case FileFilterType.all:
        return '';
      case FileFilterType.documents:
        return count == 1 ? 'document' : 'documents';
      case FileFilterType.images:
        return count == 1 ? 'image' : 'images';
      case FileFilterType.audio:
        return count == 1 ? 'audio' : 'audios';
      case FileFilterType.videos:
        return count == 1 ? 'video' : 'videos';
      case FileFilterType.archives:
        return count == 1 ? 'archive' : 'archives';
    }
  }

  bool _isGridView = false;
  bool get isGridView => _isGridView;

  void setGridView(bool value) {
    if (_isGridView == value) return;
    _isGridView = value;
    PreferencesService.saveIsGridView(_isGridView);
    notifyListeners();
  }

  void toggleViewMode() {
    _isGridView = !_isGridView;
    PreferencesService.saveIsGridView(_isGridView);
    notifyListeners();
  }

  double _iconScale = 1.0;
  double get iconScale => _iconScale;

  void setIconScale(double scale) {
    final clamped = scale.clamp(0.7, 1.5);
    if (_iconScale == clamped) return;
    _iconScale = clamped;
    PreferencesService.saveIconScale(_iconScale);
    notifyListeners();
  }

  /// Slider value shown to the user (1.0 = 100% = default).
  double _itemPaddingSetting = 1.0;
  double get itemPaddingSetting => _itemPaddingSetting;

  /// Multiplier applied to item padding/spacing. 100% on the slider equals the
  /// old 50% (more compact default).
  double get itemPaddingMultiplier => _itemPaddingSetting * 0.5;

  void setItemPaddingSetting(double value) {
    final clamped = value.clamp(0.4, 2.0).toDouble();
    if (_itemPaddingSetting == clamped) return;
    _itemPaddingSetting = clamped;
    PreferencesService.saveItemPaddingSetting(_itemPaddingSetting);
    notifyListeners();
  }

  void _sortList(List<FileItemModel> items, String path) {
    final activeSort = getSortTypeForPath(path);
    switch (activeSort) {
      case FileSortType.nameAsc:
        items.sort((a, b) => FileUtils.compareNatural(a.name, b.name));
        break;
      case FileSortType.nameDesc:
        items.sort((a, b) => FileUtils.compareNatural(b.name, a.name));
        break;
      case FileSortType.dateNewest:
        items.sort((a, b) => b.modified.compareTo(a.modified));
        break;
      case FileSortType.dateOldest:
        items.sort((a, b) => a.modified.compareTo(b.modified));
        break;
      case FileSortType.sizeLargest:
        items.sort((a, b) => b.size.compareTo(a.size));
        break;
      case FileSortType.sizeSmallest:
        items.sort((a, b) => a.size.compareTo(b.size));
        break;
      case FileSortType.type:
        items.sort((a, b) {
          final extA = p.extension(a.name).toLowerCase();
          final extB = p.extension(b.name).toLowerCase();
          return extA.compareTo(extB);
        });
        break;
    }

    // Stable-sort pinned files/folders to the top of the list!
    if (items.isNotEmpty) {
      final pinned = <FileItemModel>[];
      final unpinned = <FileItemModel>[];
      for (final item in items) {
        if (PinService.isPinned(item.path)) {
          pinned.add(item);
        } else {
          unpinned.add(item);
        }
      }
      items.clear();
      items.addAll(pinned);
      items.addAll(unpinned);
    }
  }

  bool _showHiddenFiles = false;
  bool get showHiddenFiles => _showHiddenFiles;

  /// Back from a volume's top folder goes up into /storage (restricted) instead of Home.
  bool _showRestrictedDirectories = PreferencesService.getShowRestrictedDirectories();
  bool get showRestrictedDirectories => _showRestrictedDirectories;

  /// Home storage card colors (Settings > Appearance > Storage Card Colors).
  /// Home sections, in their default order.
  static const homeSections = ['recents', 'categories', 'local', 'remote'];

  /// Sections hidden until turned on in Customize Home Sections.
  static const defaultHiddenHomeSections = ['categories'];
  static const homeSectionLabels = {
    'local': 'Local Storage',
    'remote': 'Remote Storage',
    'recents': 'Recents',
    'categories': 'Categories',
  };

  List<String> _homeSectionOrder = _normalizeSections(PreferencesService.getHomeSectionOrder());

  /// Order of the sections on Home (Settings > Customize Home Sections).
  List<String> get homeSectionOrder => List.unmodifiable(_homeSectionOrder);

  /// Known sections only, each once; ones missing from a saved order (added in
  /// a later version) go after the section before them in the default order.
  static List<String> _normalizeSections(List<String>? saved) {
    final out = <String>[];
    for (final s in saved ?? const <String>[]) {
      if (homeSections.contains(s) && !out.contains(s)) out.add(s);
    }
    for (var i = 0; i < homeSections.length; i++) {
      final s = homeSections[i];
      if (out.contains(s)) continue;
      final after = i > 0 ? out.indexOf(homeSections[i - 1]) : -1;
      out.insert(after >= 0 ? after + 1 : out.length, s);
    }
    return out;
  }

  void setHomeSectionOrder(List<String> order) {
    _homeSectionOrder = _normalizeSections(order);
    PreferencesService.saveHomeSectionOrder(_homeSectionOrder);
    notifyListeners();
  }

  Set<String> _hiddenHomeSections = (PreferencesService.getHiddenHomeSections() ?? defaultHiddenHomeSections).toSet();

  /// Sections unchecked in Customize Home Sections.
  /// Recents follows Settings > Show Recent Files (one switch, not two).
  bool isHomeSectionVisible(String section) =>
      section == 'recents' ? _showRecentFiles : !_hiddenHomeSections.contains(section);

  void setHomeSectionVisible(String section, bool visible) {
    if (section == 'recents') {
      if (_showRecentFiles != visible) toggleShowRecentFiles();
      return;
    }
    visible ? _hiddenHomeSections.remove(section) : _hiddenHomeSections.add(section);
    PreferencesService.saveHiddenHomeSections(_hiddenHomeSections.toList());
    notifyListeners();
  }

  /// Drawer entries (Settings > Customize Drawer), in drawer order. Local
  /// Storage can't be hidden.
  static const drawerItems = ['local', 'remote', 'vault', 'recycle'];
  static const drawerItemLabels = {
    'local': 'Local Storage',
    'remote': 'Remote Storage',
    'vault': 'Secure Vault',
    'recycle': 'Recycle Bin',
  };

  Set<String> _hiddenDrawerItems = PreferencesService.getHiddenDrawerItems().toSet();

  bool isDrawerItemVisible(String item) => item == 'local' || !_hiddenDrawerItems.contains(item);

  void setDrawerItemVisible(String item, bool visible) {
    if (item == 'local') return;
    visible ? _hiddenDrawerItems.remove(item) : _hiddenDrawerItems.add(item);
    PreferencesService.saveHiddenDrawerItems(_hiddenDrawerItems.toList());
    notifyListeners();
  }

  /// Default order and visibility.
  void resetHomeSections() {
    _hiddenHomeSections = defaultHiddenHomeSections.toSet();
    if (!_showRecentFiles) toggleShowRecentFiles();
    PreferencesService.saveHiddenHomeSections(defaultHiddenHomeSections);
    setHomeSectionOrder(homeSections);
  }

  static const cardKinds = ['internal', 'sd', 'usb', 'remote'];
  final Map<String, int?> _cardColors = {
    for (final k in cardKinds) k: PreferencesService.getCardColor(k),
  };

  /// Custom color for a storage card kind, or null for the default look.
  Color? cardColor(String kind) {
    final v = _cardColors[kind];
    return v == null ? null : Color(v);
  }

  void setCardColor(String kind, Color? color) {
    _cardColors[kind] = color?.toARGB32();
    PreferencesService.saveCardColor(kind, color?.toARGB32());
    notifyListeners();
  }

  bool _showScrollbar = PreferencesService.getShowScrollbar();
  /// Folder view scrollbar (FastScrollbar).
  bool get showScrollbar => _showScrollbar;

  void toggleShowScrollbar() {
    _showScrollbar = !_showScrollbar;
    PreferencesService.saveShowScrollbar(_showScrollbar);
    notifyListeners();
  }

  bool _expandDrawerStorage = PreferencesService.getExpandDrawerStorage();
  /// Drawer: open Local Storage, Local Storage (SAF) and Remote Storage every time.
  bool get expandDrawerStorage => _expandDrawerStorage;

  void toggleExpandDrawerStorage() {
    _expandDrawerStorage = !_expandDrawerStorage;
    PreferencesService.saveExpandDrawerStorage(_expandDrawerStorage);
    notifyListeners();
  }

  bool _showPermissions = PreferencesService.getShowPermissions();
  /// Folder view: show drwxrwxrwx permissions under each item.
  bool get showPermissions => _showPermissions;

  void toggleShowPermissions() {
    _showPermissions = !_showPermissions;
    PreferencesService.saveShowPermissions(_showPermissions);
    notifyListeners();
  }

  void toggleRestrictedDirectories() {
    _showRestrictedDirectories = !_showRestrictedDirectories;
    PreferencesService.saveShowRestrictedDirectories(_showRestrictedDirectories);
    notifyListeners();
  }

  void toggleHiddenFiles() {
    _showHiddenFiles = !_showHiddenFiles;
    PreferencesService.saveShowHiddenFiles(_showHiddenFiles);
    notifyListeners();
    if (_tabs.isNotEmpty && currentPath.isNotEmpty) {
      loadDirectory(currentPath, showLoading: false);
    }
  }

  bool _showFloatingAddButton = false;
  bool get showFloatingAddButton => _showFloatingAddButton;

  void toggleFloatingAddButton() {
    _showFloatingAddButton = !_showFloatingAddButton;
    PreferencesService.saveShowFloatingAddButton(_showFloatingAddButton);
    notifyListeners();
  }

  bool _defaultToBrowseScreen = false;
  bool get defaultToBrowseScreen => _defaultToBrowseScreen;

  void toggleDefaultToBrowseScreen() {
    _defaultToBrowseScreen = !_defaultToBrowseScreen;
    PreferencesService.saveDefaultToBrowseScreen(_defaultToBrowseScreen);
    notifyListeners();
  }

  bool _rememberLastFolder = false;
  bool get rememberLastFolder => _rememberLastFolder;

  void toggleRememberLastFolder() {
    _rememberLastFolder = !_rememberLastFolder;
    PreferencesService.saveRememberLastFolder(_rememberLastFolder);
    notifyListeners();
  }

  String _exitOption = 'exit';
  String get exitOption => _exitOption;

  void setExitOption(String val) {
    if (_exitOption == val) return;
    _exitOption = val;
    PreferencesService.saveExitOption(val);
    notifyListeners();
  }

  bool _showFolderFileCount = false;
  bool get showFolderFileCount => _showFolderFileCount;

  void toggleFolderFileCount() {
    _showFolderFileCount = !_showFolderFileCount;
    PreferencesService.saveShowFolderFileCount(_showFolderFileCount);
    notifyListeners();
  }

  bool _use24HourFormat = false;
  bool get use24HourFormat => _use24HourFormat;

  void toggleUse24HourFormat() {
    _use24HourFormat = !_use24HourFormat;
    PreferencesService.saveUse24HourFormat(_use24HourFormat);
    notifyListeners();
  }

  bool _hideTimeAndDate = false;
  bool get hideTimeAndDate => _hideTimeAndDate;

  void toggleHideTimeAndDate() {
    _hideTimeAndDate = !_hideTimeAndDate;
    PreferencesService.saveHideTimeAndDate(_hideTimeAndDate);
    notifyListeners();
  }

  bool _showFolderContentsCount = false;
  bool get showFolderContentsCount => _showFolderContentsCount;

  void toggleFolderContentsCount() {
    _showFolderContentsCount = !_showFolderContentsCount;
    PreferencesService.saveShowFolderContentsCount(_showFolderContentsCount);
    notifyListeners();
  }

  bool _showFolderSizes = false;
  bool get showFolderSizes => _showFolderSizes;

  void toggleShowFolderSizes() {
    _showFolderSizes = !_showFolderSizes;
    PreferencesService.saveShowFolderSizes(_showFolderSizes);
    notifyListeners();
  }

  final Map<String, int> _folderItemCounts = {};

  Future<int> getFolderItemCount(String folderPath) async {
    // Not counted for network folders (one request per folder would be slow)
    if (RemotePaths.isRemote(folderPath)) return -1;
    if (_folderItemCounts.containsKey(folderPath)) {
      return _folderItemCounts[folderPath]!;
    }

    int count = 0;
    try {
      final dir = Directory(folderPath);
      if (await dir.exists()) {
        final entities = await dir.list().toList();
        final showHidden = _showHiddenFiles;
        for (var entity in entities) {
          final name = p.basename(entity.path);
          if (!showHidden && name.startsWith('.')) {
            continue;
          }
          count++;
        }
      }
    } catch (_) {}

    _folderItemCounts[folderPath] = count;
    return count;
  }

  final Map<String, int> _folderSizes = {};

  Future<int> getFolderSize(String folderPath) async {
    if (RemotePaths.isRemote(folderPath)) return -1;
    if (_folderSizes.containsKey(folderPath)) {
      return _folderSizes[folderPath]!;
    }

    // Offload directory size calculation to a background isolate (compute)
    // to prevent blocking the main UI thread during recursive disk reads.
    int totalSize = await compute(_calculateDirectorySizeSync, folderPath);
    _folderSizes[folderPath] = totalSize;
    return totalSize;
  }

  void clearFolderItemCountsCache() {
    _folderItemCounts.clear();
    _folderSizes.clear();
  }

  bool _showBottomActionBar = false;
  bool get showBottomActionBar => _showBottomActionBar;

  void toggleBottomActionBar() {
    _showBottomActionBar = !_showBottomActionBar;
    PreferencesService.saveShowBottomActionBar(_showBottomActionBar);
    notifyListeners();
  }

  bool _hideNavigationBar = false;
  bool get hideNavigationBar => _hideNavigationBar;

  void toggleHideNavigationBar() {
    _hideNavigationBar = !_hideNavigationBar;
    PreferencesService.saveHideNavigationBar(_hideNavigationBar);
    _applyNavigationBar();
    notifyListeners();
  }

  void _applyNavigationBar() {
    if (_hideNavigationBar) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: [SystemUiOverlay.top]);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
    }
  }

  bool _isImmersiveFullscreen = false;
  bool get isImmersiveFullscreen => _isImmersiveFullscreen;

  void setImmersiveFullscreen(bool value) {
    if (_isImmersiveFullscreen == value) return;
    _isImmersiveFullscreen = value;
    notifyListeners();
  }

  bool _showMediaPreviews = true;
  bool get showMediaPreviews => _showMediaPreviews;

  void toggleMediaPreviews() {
    _showMediaPreviews = !_showMediaPreviews;
    PreferencesService.saveShowMediaPreviews(_showMediaPreviews);
    notifyListeners();
  }

  bool _skipOpenWithDialog = false;
  bool get skipOpenWithDialog => _skipOpenWithDialog;

  void toggleSkipOpenWithDialog() {
    _skipOpenWithDialog = !_skipOpenWithDialog;
    PreferencesService.saveSkipOpenWithDialog(_skipOpenWithDialog);
    notifyListeners();
  }

  bool _showAddressBar = false;
  bool get showAddressBar => _showAddressBar;

  void toggleShowAddressBar() {
    _showAddressBar = !_showAddressBar;
    PreferencesService.saveShowAddressBar(_showAddressBar);
    notifyListeners();
  }

  bool _amoledMode = false;
  bool get amoledMode => _amoledMode;

  void toggleAmoledMode() {
    _amoledMode = !_amoledMode;
    PreferencesService.saveAmoledMode(_amoledMode);
    notifyListeners();
  }

  void setAmoledMode(bool val) {
    if (_amoledMode == val) return;
    _amoledMode = val;
    PreferencesService.saveAmoledMode(val);
    notifyListeners();
  }

  bool _showRecentFiles = false;
  bool get showRecentFiles => _showRecentFiles;

  void toggleShowRecentFiles() {
    _showRecentFiles = !_showRecentFiles;
    PreferencesService.saveShowRecentFiles(_showRecentFiles);
    notifyListeners();
  }

  Set<String> _collapsedHomeSections = PreferencesService.getCollapsedHomeSections().toSet();
  bool isHomeSectionCollapsed(String id) => _collapsedHomeSections.contains(id);

  void toggleHomeSectionCollapsed(String id) {
    if (!_collapsedHomeSections.remove(id)) _collapsedHomeSections.add(id);
    PreferencesService.saveCollapsedHomeSections(_collapsedHomeSections.toList());
    notifyListeners();
  }

  bool _enableFolderHighlight = false;
  bool get enableFolderHighlight => _enableFolderHighlight;

  void toggleEnableFolderHighlight() {
    _enableFolderHighlight = !_enableFolderHighlight;
    PreferencesService.saveEnableFolderHighlight(_enableFolderHighlight);
    notifyListeners();
  }

  bool _adaptiveMultiLineNames = false;
  bool get adaptiveMultiLineNames => _adaptiveMultiLineNames;

  void toggleAdaptiveMultiLineNames() {
    _adaptiveMultiLineNames = !_adaptiveMultiLineNames;
    PreferencesService.saveAdaptiveMultiLineNames(_adaptiveMultiLineNames);
    notifyListeners();
  }

  bool _hideActionMenuButtons = false;
  bool get hideActionMenuButtons => _hideActionMenuButtons;

  void toggleHideActionMenuButtons() {
    _hideActionMenuButtons = !_hideActionMenuButtons;
    PreferencesService.saveHideActionMenuButtons(_hideActionMenuButtons);
    notifyListeners();
  }

  String _trailingInfoType = 'none';
  String get trailingInfoType => _trailingInfoType;

  void setTrailingInfoType(String val) {
    if (_trailingInfoType == val) return;
    _trailingInfoType = val;
    PreferencesService.saveTrailingInfoType(val);
    notifyListeners();
  }

  bool _hideActionText = false;
  bool get hideActionText => _hideActionText;

  void toggleHideActionText() {
    _hideActionText = !_hideActionText;
    PreferencesService.saveHideActionText(_hideActionText);
    notifyListeners();
  }

  bool _enableDragDrop = false;
  bool get enableDragDrop => _enableDragDrop;

  void toggleEnableDragDrop() {
    _enableDragDrop = !_enableDragDrop;
    PreferencesService.saveEnableDragDrop(_enableDragDrop);
    notifyListeners();
  }

  bool _showDragDropDialog = true;
  bool get showDragDropDialog => _showDragDropDialog;

  void toggleShowDragDropDialog() {
    _showDragDropDialog = !_showDragDropDialog;
    PreferencesService.saveShowDragDropDialog(_showDragDropDialog);
    notifyListeners();
  }

  bool _enableMultipleTabs = false;
  bool get enableMultipleTabs => _enableMultipleTabs;

  void toggleMultipleTabs() {
    if (!_enableMultipleTabs && _enableSplitScreen) return; // (one or the other)
    _enableMultipleTabs = !_enableMultipleTabs;
    PreferencesService.saveEnableMultipleTabs(_enableMultipleTabs);
    if (!_enableMultipleTabs) {
      closeOtherTabs();
    }
    notifyListeners();
  }

  bool _enableSplitScreen = false;
  bool get enableSplitScreen => _enableSplitScreen;

  void toggleSplitScreen() {
    if (!_enableSplitScreen && _enableMultipleTabs) return; // (one or the other)
    _enableSplitScreen = !_enableSplitScreen;
    PreferencesService.saveEnableSplitScreen(_enableSplitScreen);
    
    if (_enableSplitScreen) {
      if (_tabs.length < 2) {
        final initialPath = _rootPath.isNotEmpty ? _rootPath : '/';
        final newTab = FolderTab(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          currentPath: initialPath,
        );
        _tabs.add(newTab);
      }
      loadDirectoryForTab(0, _tabs[0].currentPath, showLoading: false);
      loadDirectoryForTab(1, _tabs[1].currentPath, showLoading: false);
    } else {
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = 0;
      }
    }
    notifyListeners();
  }

  Future<void> loadDirectoryForTab(int tabIndex, String path, {bool showLoading = true, bool clearCache = false}) async {
    if (tabIndex >= 0 && tabIndex < _tabs.length) {
      final oldIndex = _activeTabIndex;
      // The tab itself: tabs can be closed or added during the load
      final oldTab = _tabs[oldIndex.clamp(0, _tabs.length - 1)];
      final loadingTab = _tabs[tabIndex];
      final oldRoot = _rootPathValue;
      _activeTabIndex = tabIndex;
      // That tab's own root while loading it; the active tab's after
      _rootPathValue = _tabs[tabIndex].rootPath ?? oldRoot;
      await loadDirectory(path, showLoading: showLoading, clearCache: clearCache);
      if (_tabs.isEmpty) return;
      final back = _tabs.indexOf(oldTab);
      _activeTabIndex = back >= 0 ? back : _activeTabIndex.clamp(0, _tabs.length - 1);
      // Root from the tab: it may have changed meanwhile (a removed folder)
      if (!identical(_tabs[_activeTabIndex], loadingTab)) {
        _rootPathValue = _tabs[_activeTabIndex].rootPath ?? oldRoot;
      }
    }
  }

  // --- Tab Management ---
  List<FolderTab> _tabs = [];
  int _activeTabIndex = 0;
  final Map<String, StreamSubscription<FileSystemEntity>?> _searchSubscriptions = {};

  List<FolderTab> get tabs => _tabs;
  int get activeTabIndex => _activeTabIndex;

  FolderTab get activeTab {
    if (_tabs.isEmpty) {
      _tabs = [FolderTab(id: 'default', currentPath: _rootPath.isNotEmpty ? _rootPath : '/')];
    }
    return _tabs[_activeTabIndex];
  }

  void addTab(String path) {
    final newTab = FolderTab(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      currentPath: path,
    );
    // Same root as the tab it was opened from, when the folder is inside it
    if (_rootPathValue.isNotEmpty && (path == _rootPathValue || path.startsWith('$_rootPathValue/'))) newTab.rootPath = _rootPathValue;
    _stampActiveRoot();
    _tabs.add(newTab);
    _activeTabIndex = _tabs.length - 1;
    _syncRootToActiveTab();
    _persistTabs();
    notifyListeners();
    loadDirectory(path);
  }

  void closeTab(int index) {
    if (_tabs.length <= 1) return;
    final closedTab = _tabs[index];
    cancelSearchForTab(closedTab.id);
    _tabs.removeAt(index);
    if (_activeTabIndex >= _tabs.length) {
      _activeTabIndex = _tabs.length - 1;
    } else if (_activeTabIndex == index) {
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = _tabs.length - 1;
      }
    } else if (_activeTabIndex > index) {
      _activeTabIndex--;
    }
    _syncRootToActiveTab();
    _persistTabs();
    notifyListeners();
  }

  void closeOtherTabs() {
    if (_tabs.length <= 1) return;
    final active = activeTab;
    for (final tab in _tabs) {
      if (tab.id != active.id) {
        cancelSearchForTab(tab.id);
      }
    }
    _tabs = [active];
    _activeTabIndex = 0;
    _persistTabs();
    notifyListeners();
  }

  void duplicateActiveTab() {
    if (_tabs.isEmpty) return;
    final active = activeTab;
    final dup = FolderTab(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      currentPath: active.currentPath,
      currentFiles: List.from(active.currentFiles),
      isRestrictedMode: active.isRestrictedMode,
      needsPermission: active.needsPermission,
      useRootMode: active.useRootMode,
      useShizukuMode: active.useShizukuMode,
      isRootAvailable: active.isRootAvailable,
      scrollPositions: Map.from(active.scrollPositions),
      isPinned: active.isPinned,
    )..rootPath = active.rootPath ?? _rootPathValue;
    _stampActiveRoot();
    _tabs.add(dup);
    _activeTabIndex = _tabs.length - 1;
    _syncRootToActiveTab();
    _persistTabs();
    notifyListeners();
  }

  void togglePinTab(int index) {
    if (index >= 0 && index < _tabs.length) {
      _tabs[index].isPinned = !_tabs[index].isPinned;
      _persistTabs();
      notifyListeners();
    }
  }

  void duplicateTab(int index) {
    if (index >= 0 && index < _tabs.length) {
      final tab = _tabs[index];
      final dup = FolderTab(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        currentPath: tab.currentPath,
        currentFiles: List.from(tab.currentFiles),
        isRestrictedMode: tab.isRestrictedMode,
        needsPermission: tab.needsPermission,
        useRootMode: tab.useRootMode,
        useShizukuMode: tab.useShizukuMode,
        isRootAvailable: tab.isRootAvailable,
        scrollPositions: Map.from(tab.scrollPositions),
        isPinned: tab.isPinned,
      )..rootPath = tab.rootPath;
      _stampActiveRoot();
      _tabs.insert(index + 1, dup);
      _activeTabIndex = index + 1;
      _syncRootToActiveTab();
      _persistTabs();
      notifyListeners();
    }
  }

  /// The browsing root (where Back stops) of the active tab: the one it had
  /// ([FolderTab.rootPath]) while its folder is inside it, else re-derived from
  /// its folder.
  void _syncRootToActiveTab() {
    if (_tabs.isEmpty) return;
    _deriveRootForActiveTab();
    // The tab and the provider agree on it from here on
    activeTab.rootPath = _rootPathValue;
  }

  /// Records the active tab's root on it before another tab becomes active.
  void _stampActiveRoot() {
    if (_rootPathValue.isNotEmpty && _activeTabIndex >= 0 && _activeTabIndex < _tabs.length) {
      _tabs[_activeTabIndex].rootPath ??= _rootPathValue;
    }
  }

  void _deriveRootForActiveTab() {
    final path = activeTab.currentPath;
    bool within(String root) => path == root || path.startsWith('$root/');
    // The root this tab had (e.g. a picked folder opened from the drawer)
    final saved = activeTab.rootPath;
    if (saved != null && saved.isNotEmpty && within(saved)) {
      _rootPathValue = saved;
      return;
    }
    if (_rootPath.isNotEmpty && within(_rootPath)) {
      activeTab.rootPath = _rootPath;
      return;
    }
    final conn = RemotePaths.connectionFor(path);
    if (conn != null) {
      final root = RemotePaths.rootFor(conn);
      _rootPath = within(root) ? root : RemotePaths.make(conn.id, '/');
      return;
    }
    StorageVolume? owner;
    for (final v in _storageVolumes) {
      if (within(v.path) && (owner == null || v.path.length > owner.path.length)) owner = v;
    }
    if (owner != null) {
      _rootPath = owner.path;
    } else if (saved != null && saved.isNotEmpty) {
      // Outside every volume (e.g. /system): keep this tab's own root, not
      // the previous tab's
      _rootPathValue = saved;
    }
  }

  void setActiveTab(int index) {
    if (index >= 0 && index < _tabs.length) {
      _stampActiveRoot();
      _activeTabIndex = index;
      _syncRootToActiveTab();
      _persistTabs();
      notifyListeners();
    }
  }

  void _persistTabs() {
    final list = _tabs.map((t) => {
      'id': t.id,
      'currentPath': t.currentPath,
      'isPinned': t.isPinned,
    }).toList();
    PreferencesService.saveSavedTabs(list);
  }

  void executeSearchForTab(
    int tabIndex,
    String query,
    String filter,
    MediaProvider mediaProvider,
  ) {
    if (tabIndex < 0 || tabIndex >= _tabs.length) return;
    final tab = _tabs[tabIndex];

    // Cancel existing search for this tab
    _searchSubscriptions[tab.id]?.cancel();
    _searchSubscriptions[tab.id] = null;

    tab.searchQuery = query.trim();
    tab.searchFilter = filter;
    tab.searchResults = [];

    if (tab.searchQuery.isEmpty) {
      tab.isSearching = false;
      notifyListeners();
      return;
    }

    // Network folder: search the names in the current folder only
    if (tab.searchScope == null && RemotePaths.isRemote(tab.currentPath)) {
      final q = tab.searchQuery.toLowerCase();
      tab.searchResults = tab.currentFiles.where((f) => f.name.toLowerCase().contains(q)).toList();
      tab.isSearching = false;
      notifyListeners();
      return;
    }

    tab.isSearching = true;
    notifyListeners();

    final Set<String> seenPaths = {};
    final List<FileItemModel> currentBatch = [];
    final qLower = tab.searchQuery.toLowerCase();

    // Resolve search roots: Global Search's storage scope, else the current folder
    // (the whole internal storage when started at its top).
    final List<String> roots;
    final scope = tab.searchScope;
    if (scope != null) {
      roots = scope == FolderTab.searchAllVolumes
          ? _storageVolumes.map((v) => v.path).toList()
          : [scope];
    } else {
      final atTop = tab.currentPath == '/storage/emulated/0' || tab.currentPath == '/' || tab.currentPath.isEmpty;
      roots = [atTop ? (Platform.isAndroid ? '/storage/emulated/0' : tab.currentPath) : tab.currentPath];
    }
    bool inScope(String path) => roots.any((r) => path == r || path.startsWith('$r/'));

    // 1. Instant check from MediaProvider indexes if matching filter
    if (filter == 'All' || filter == 'Docs') {
      final matchingDocs = <FileSystemEntity>[];
      for (final doc in mediaProvider.documents) {
        if (!inScope(doc.path)) continue;
        final name = p.basename(doc.path);
        if (name.toLowerCase().contains(qLower) && !seenPaths.contains(doc.path)) {
          seenPaths.add(doc.path);
          matchingDocs.add(doc);
        }
      }
      if (matchingDocs.isNotEmpty) {
        Future.wait(matchingDocs.map((doc) => FileItemModel.fromEntityAsync(doc))).then((resolvedDocs) {
          if (tabIndex < _tabs.length && _tabs[tabIndex].id == tab.id) {
            _tabs[tabIndex].searchResults = [..._tabs[tabIndex].searchResults, ...resolvedDocs];
            notifyListeners();
          }
        });
      }
    }

    if (filter == 'All' || filter == 'Audio') {
      for (final song in mediaProvider.audios) {
        final path = song.data;
        if (!inScope(path)) continue;
        final name = p.basename(path);
        if (name.toLowerCase().contains(qLower) && !seenPaths.contains(path)) {
          seenPaths.add(path);
          currentBatch.add(FileItemModel(
            entity: File(path),
            name: song.title,
            path: path,
            isDirectory: false,
            size: song.size,
            modified: DateTime.fromMillisecondsSinceEpoch((song.dateModified ?? 0) * 1000),
          ));
        }
      }
    }

    if (currentBatch.isNotEmpty) {
      tab.searchResults = List.from(currentBatch);
      notifyListeners();
    }

    // 2. Stream across filesystem for full coverage (Folders and other files)
    final existingRoots = roots.where((r) => Directory(r).existsSync()).toList();
    if (existingRoots.isEmpty) {
      tab.isSearching = false;
      notifyListeners();
      return;
    }
    // One volume after another ("All"); unreadable folders are skipped
    Stream<FileSystemEntity> walkRoots() async* {
      for (final r in existingRoots) {
        yield* Directory(r).list(recursive: true, followLinks: false).handleError((_) {});
      }
    }

    final isImage = (String name) {
      final ext = p.extension(name).toLowerCase();
      return ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic', '.avif'].contains(ext);
    };

    final isVideo = (String name) {
      final ext = p.extension(name).toLowerCase();
      return ['.mp4', '.mkv', '.avi', '.mov', '.wmv', '.flv', '.webm', '.ts'].contains(ext);
    };

    final isAudio = (String name) {
      final ext = p.extension(name).toLowerCase();
      return ['.mp3', '.m4a', '.wav', '.flac', '.aac', '.ogg', '.opus', '.amr'].contains(ext);
    };

    final isDoc = (String name) {
      final ext = p.extension(name).toLowerCase();
      return ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.txt', '.csv'].contains(ext);
    };

    final subscription = walkRoots().listen(
      (entity) {
        final name = p.basename(entity.path);
        if (name.toLowerCase().contains(qLower)) {
          final isDir = entity is Directory;
          
          bool matchFilter = false;
          if (filter == 'All') {
            matchFilter = true;
          } else if (filter == 'Folders' && isDir) {
            matchFilter = true;
          } else if (filter == 'Images' && !isDir && isImage(name)) {
            matchFilter = true;
          } else if (filter == 'Videos' && !isDir && isVideo(name)) {
            matchFilter = true;
          } else if (filter == 'Audio' && !isDir && isAudio(name)) {
            matchFilter = true;
          } else if (filter == 'Docs' && !isDir && isDoc(name)) {
            matchFilter = true;
          }

          if (matchFilter && !seenPaths.contains(entity.path)) {
            seenPaths.add(entity.path);
            FileItemModel.fromEntityAsync(entity).then((item) {
              if (tabIndex < _tabs.length && _tabs[tabIndex].id == tab.id) {
                _tabs[tabIndex].searchResults = [..._tabs[tabIndex].searchResults, item];
                notifyListeners();
              }
            });
          }
        }
      },
      onError: (_) {},
      onDone: () {
        if (tabIndex < _tabs.length && _tabs[tabIndex].id == tab.id) {
          _tabs[tabIndex].isSearching = false;
          notifyListeners();
        }
      },
    );

    _searchSubscriptions[tab.id] = subscription;
  }

  void toggleSearchForTab(int index) {
    if (index >= 0 && index < _tabs.length) {
      final tab = _tabs[index];
      tab.isSearchActive = !tab.isSearchActive;
      if (!tab.isSearchActive) {
        deactivateSearchForTab(tab);
      }
      notifyListeners();
    }
  }

  void toggleSearchForActiveTab() {
    toggleSearchForTab(_activeTabIndex);
  }

  void deactivateSearchForTab(FolderTab tab) {
    cancelSearchForTab(tab.id);
    tab.isSearchActive = false;
    tab.searchScope = null;
    tab.searchQuery = '';
    tab.searchResults = [];
    tab.isSearching = false;
  }

  /// Global Search: search [scope] (a volume path or FolderTab.searchAllVolumes)
  /// with the current query and filter. The folder being browsed doesn't change.
  void setSearchScope(String scope, MediaProvider mediaProvider) {
    final tab = activeTab;
    tab.searchScope = scope;
    executeSearchForTab(_activeTabIndex, tab.searchQuery, tab.searchFilter, mediaProvider);
  }

  void cancelSearchForTab(String tabId) {
    _searchSubscriptions[tabId]?.cancel();
    _searchSubscriptions[tabId] = null;
  }

  // --- Active Tab Delegations ---
  List<FileItemModel> get currentFiles => activeTab.isSearchActive ? activeTab.searchResults : activeTab.currentFiles;
  String get currentPath => activeTab.currentPath;
  bool get isLoading => activeTab.isSearchActive ? activeTab.isSearching : activeTab.isLoading;
  bool get isRestrictedMode => activeTab.isRestrictedMode;
  bool get needsPermission => activeTab.needsPermission;
  bool get useRootMode => activeTab.useRootMode;
  bool get useShizukuMode => activeTab.useShizukuMode;
  bool get isRootAvailable => activeTab.isRootAvailable;
  Set<String> get selectedPaths => activeTab.selectedPaths;
  bool get isSelectionMode => selectedPaths.isNotEmpty;

  // --- Global Clipboard ---
  final List<String> _clipboardPaths = [];
  bool _isCut = false;
  String? _sourceArchiveForCut;
  List<String>? _internalSourcePathsForCut;

  bool get hasClipboard => _clipboardPaths.isNotEmpty;
  List<String> get clipboardPaths => _clipboardPaths;
  bool get isCut => _isCut;

  void setClipboard(List<String> paths, {required bool isCut, String? sourceArchive, List<String>? internalSourcePaths}) {
    _clipboardPaths.clear();
    _clipboardPaths.addAll(paths);
    _isCut = isCut;
    _sourceArchiveForCut = sourceArchive;
    _internalSourcePathsForCut = internalSourcePaths;
    notifyListeners();
  }

  void clearClipboard() {
    _clipboardPaths.clear();
    _isCut = false;
    _sourceArchiveForCut = null;
    _internalSourcePathsForCut = null;
    notifyListeners();
  }

  final Set<String> _highlightedPaths = {};
  Set<String> get highlightedPaths => _highlightedPaths;

  final Set<String> _forceHighlightedPaths = {};
  Set<String> get forceHighlightedPaths => _forceHighlightedPaths;

  bool _shouldScrollToHighlight = false;
  bool get shouldScrollToHighlight => _shouldScrollToHighlight;

  void resetScrollToHighlight() {
    _shouldScrollToHighlight = false;
  }

  Future<void> showFileInLocation(String filePath) async {
    final parentPath = p.dirname(filePath);
    await loadDirectory(parentPath);
    _highlightedPaths.clear();
    _highlightedPaths.add(filePath);
    _forceHighlightedPaths.clear();
    _forceHighlightedPaths.add(filePath);
    _shouldScrollToHighlight = true;
    notifyListeners();
    Timer(const Duration(milliseconds: 2000), () {
      _forceHighlightedPaths.remove(filePath);
      if (_highlightedPaths.remove(filePath)) {
        notifyListeners();
      }
    });
  }

  String _rootPathValue = '';
  String get rootPath => _rootPathValue;

  /// The active tab's browsing root; also kept on the tab ([FolderTab.rootPath]).
  String get _rootPath => _rootPathValue;
  set _rootPath(String value) {
    _rootPathValue = value;
    if (_activeTabIndex >= 0 && _activeTabIndex < _tabs.length) _tabs[_activeTabIndex].rootPath = value;
  }

  bool get canGoBack {
    final path = currentPath;
    if (path.isEmpty || _rootPath.isEmpty) return false;
    if (path == '/' || p.dirname(path) == path) return false;
    // Network folder: always stop at the connection's top
    if (RemotePaths.isRemote(path)) return path != _rootPath && path.startsWith('$_rootPath/');
    // At a volume's top folder: stop (Back goes Home) unless Restricted Directories is on
    if (path == _rootPath && !_showRestrictedDirectories) return false;
    return true;
  }

  void saveScrollOffset(String path, double offset) {
    if (path.isNotEmpty) {
      activeTab.scrollPositions[path] = offset;
    }
  }

  double getSavedScrollOffset(String path) {
    return activeTab.scrollPositions[path] ?? 0.0;
  }

  List<StorageVolume> _storageVolumes = [];
  List<StorageVolume> get storageVolumes => _storageVolumes;

  int _totalStorageBytes = 0;
  int _usedStorageBytes = 0;
  int _rawTotalStorageBytes = 0;
  int _rawUsedStorageBytes = 0;

  int get totalStorageBytes => _totalStorageBytes;
  int get usedStorageBytes => _usedStorageBytes;
  int get rawTotalStorageBytes => _rawTotalStorageBytes;
  int get rawUsedStorageBytes => _rawUsedStorageBytes;
  double get storageUsedPercentage => _totalStorageBytes == 0 ? 0.0 : (_usedStorageBytes / _totalStorageBytes);
  double get rawStorageUsedPercentage => _rawTotalStorageBytes == 0 ? 0.0 : (_rawUsedStorageBytes / _rawTotalStorageBytes);

  Future<void> updateStorageSpace() async {
    final space = await RootShizukuService.getStorageSpace();
    if (space != null) {
      final rawTotal = space['totalBytes'] ?? 0;
      final rawUsed = space['usedBytes'] ?? 0;

      _rawTotalStorageBytes = rawTotal;
      _rawUsedStorageBytes = rawUsed;

      // Internal storage's total is Android's own figure for the device (e.g.
      // exactly 256 GB, OS included), so no rounding up is needed
      _totalStorageBytes = rawTotal > 0 ? rawTotal : 0;
      _usedStorageBytes = rawTotal > 0 ? rawUsed : 0;
      if (rawTotal > 0) {
        PreferencesService.saveCachedTotalStorage(rawTotal);
        PreferencesService.saveCachedUsedStorage(rawUsed);
      }

      // Query/calculate space for all volumes
      for (var vol in _storageVolumes) {
        if (vol.isInternal) {
          vol.totalBytes = _rawTotalStorageBytes;
          vol.usedBytes = _rawUsedStorageBytes;
        } else {
          final volSpace = await RootShizukuService.getStorageSpace(path: vol.path);
          if (volSpace != null) {
            vol.totalBytes = volSpace['totalBytes'] ?? 0;
            vol.usedBytes = volSpace['usedBytes'] ?? 0;
          }
        }
      }

      await _refreshFolderSpace();
      notifyListeners();
    }
  }

  void setRootPath(String path) {
    _rootPath = path;
    if (_tabs.isNotEmpty) {
      activeTab.currentPath = path;
    }
    notifyListeners();
  }

  /// Re-detect volumes (e.g. when the app comes back to the foreground).
  Future<void> refreshStorageVolumes() => _onStorageVolumesChanged();

  Future<void> _onStorageVolumesChanged() async {
    final before = _storageVolumes.map((v) => v.path).toList();
    await _detectStorageVolumes();
    // The volume being browsed was removed: fall back to internal storage
    final current = currentPath;
    bool inside(String root) => current == root || current.startsWith('$root/');
    final removed = before.where((path) => !_storageVolumes.any((v) => v.path == path));
    if (removed.any(inside) && _storageVolumes.isNotEmpty) {
      setRootPath(_storageVolumes.first.path);
      await loadDirectory(_storageVolumes.first.path);
    }
    notifyListeners();
  }

  /// Mounted volumes from Android's StorageManager (labels SD cards vs USB drives).
  /// Returns null if unavailable, so the path-based detection below is used.
  Future<List<StorageVolume>?> _queryNativeVolumes() async {
    try {
      final res = await _storageChannel.invokeMethod<List<dynamic>>('getStorageVolumes');
      if (res == null || res.isEmpty) return null;
      final volumes = <StorageVolume>[];
      for (final e in res) {
        final m = Map<String, dynamic>.from(e as Map);
        final path = m['path'] as String;
        if (m['isPrimary'] == true) {
          volumes.insert(0, StorageVolume(name: 'Internal Storage', path: '/storage/emulated/0', isInternal: true));
          continue;
        }
        // Volumes the system mounts only under /mnt/media_rw (not /storage) are
        // external drives such as USB sticks or card readers
        final isUsb = m['isUsb'] == true || path.startsWith('/mnt/');
        final id = (m['uuid'] as String?) ?? p.basename(path);
        // Same label as the system Files app, e.g. "Samsung SD card" / "SanDisk USB drive"
        final description = (m['description'] as String?)?.trim() ?? '';
        volumes.add(StorageVolume(
          name: description.isNotEmpty ? description : (isUsb ? 'USB Drive ($id)' : 'SD Card ($id)'),
          path: path,
          isInternal: false,
          isUsb: isUsb,
        ));
      }
      if (!volumes.any((v) => v.isInternal)) {
        volumes.insert(0, StorageVolume(name: 'Internal Storage', path: '/storage/emulated/0', isInternal: true));
      }
      // Order: Internal Storage, SD cards, then external (USB) drives
      int rank(StorageVolume v) => v.isInternal ? 0 : (v.isUsb ? 2 : 1);
      final indexed = volumes.asMap().entries.toList()
        ..sort((a, b) {
          final r = rank(a.value).compareTo(rank(b.value));
          return r != 0 ? r : a.key.compareTo(b.key);
        });
      return [for (final e in indexed) e.value];
    } catch (_) {
      return null;
    }
  }

  Future<void> _detectStorageVolumes() async {
    if (Platform.isAndroid) {
      final native = await _queryNativeVolumes();
      if (native != null) {
        _storageVolumes = native;
        await updateStorageSpace();
        // SAF folders on a volume that came or went (awaited: the folders
        // are known before the first folder loads)
        await _refreshFolderVolumes();
        return;
      }
    }
    final volumes = <StorageVolume>[];
    if (Platform.isAndroid) {
      volumes.add(StorageVolume(name: 'Internal Storage', path: '/storage/emulated/0', isInternal: true));

      try {
        final extDirs = await getExternalStorageDirectories();
        if (extDirs != null) {
          for (final dir in extDirs) {
            final path = dir.path;
            if (path.contains('/Android/')) {
              final root = path.substring(0, path.indexOf('/Android/'));
              if (root != '/storage/emulated/0' && root != '/storage/emulated') {
                final name = root.contains('-') ? 'SD Card (${p.basename(root)})' : 'SD Card / USB';
                if (!volumes.any((v) => v.path == root)) {
                  volumes.add(StorageVolume(name: name, path: root, isInternal: false));
                }
              }
            }
          }
        }
      } catch (_) {}

      try {
        final storageDir = Directory('/storage');
        if (storageDir.existsSync()) {
          final list = storageDir.listSync();
          for (final entity in list) {
            if (entity is Directory) {
              final base = p.basename(entity.path);
              if (base != 'emulated' && base != 'self' && base != 'enterprise') {
                if (!volumes.any((v) => v.path == entity.path)) {
                  final name = base.contains('-') ? 'SD Card ($base)' : 'SD Card / USB ($base)';
                  volumes.add(StorageVolume(name: name, path: entity.path, isInternal: false));
                }
              }
            }
          }
        }
      } catch (_) {}
    } else {
      final dir = await getApplicationDocumentsDirectory();
      volumes.add(StorageVolume(name: 'Documents', path: dir.path, isInternal: true));
    }
    _storageVolumes = volumes;
    await updateStorageSpace();
    await _refreshFolderVolumes();
  }

  Future<void> init() async {
    NetworkConnectionsService.revision.removeListener(_onConnectionsChanged);
    NetworkConnectionsService.revision.addListener(_onConnectionsChanged);
    String initialPath = '/';
    if (Platform.isAndroid) {
      initialPath = '/storage/emulated/0';
      if (!Directory(initialPath).existsSync()) {
        final dir = await getExternalStorageDirectory();
        initialPath = dir?.path ?? '/';
      }
      _rootPath = initialPath;
    } else {
      final dir = await getApplicationDocumentsDirectory();
      initialPath = dir.path;
      _rootPath = initialPath;
    }
    
    // Initialize primary default tab
    final savedTabsData = PreferencesService.getSavedTabs();
    if (savedTabsData.isNotEmpty) {
      final allTabs = savedTabsData.map((data) {
        return FolderTab(
          id: data['id']?.toString() ?? DateTime.now().millisecondsSinceEpoch.toString(),
          // Network folders are not reopened at launch (no surprise connections)
          currentPath: (() {
            final saved = data['currentPath']?.toString() ?? initialPath;
            return RemotePaths.isRemote(saved) ? initialPath : saved;
          })(),
          isPinned: data['isPinned'] ?? false,
        );
      }).toList();

      if (_rememberLastFolder) {
        _tabs = allTabs;
      } else {
        // Keep only pinned tabs
        _tabs = allTabs.where((t) => t.isPinned).toList();
      }

      if (_tabs.isEmpty) {
        _tabs = [
          FolderTab(
            id: DateTime.now().millisecondsSinceEpoch.toString(),
            currentPath: initialPath,
          )
        ];
      }

      if (_enableSplitScreen && _tabs.length < 2) {
        while (_tabs.length < 2) {
          _tabs.add(FolderTab(
            id: (DateTime.now().millisecondsSinceEpoch + _tabs.length).toString(),
            currentPath: initialPath,
          ));
        }
      }
      _activeTabIndex = 0;
    } else {
      _tabs = [
        FolderTab(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          currentPath: initialPath,
        )
      ];
      if (_enableSplitScreen) {
        _tabs.add(FolderTab(
          id: (DateTime.now().millisecondsSinceEpoch + 1).toString(),
          currentPath: initialPath,
        ));
      }
      _activeTabIndex = 0;
    }

    await _detectStorageVolumes();
    // Expired cached files go even when nothing new is downloaded
    unawaited(trimRemoteCacheNow());
    // Edits made in other apps while File Manager wasn't running
    unawaited(syncEditedRemoteCopies());
    final path0 = _tabs.isNotEmpty ? _tabs[0].currentPath : initialPath;
    await loadDirectory(path0, showLoading: false);
    if (_enableSplitScreen) {
      final path1 = _tabs.length > 1 ? _tabs[1].currentPath : initialPath;
      await loadDirectoryForTab(1, path1, showLoading: false);
    }
  }

  /// The app's own private folders (e.g. the cache holding downloaded network
  /// files) are readable without root, unlike the rest of /data.
  static final RegExp _ownDataDir =
      RegExp(r'^/data/(data|user/\d+)/dev\.aesophor\.filemanager(/|$)');

  bool isRestrictedPath(String path) {
    if (RemotePaths.isRemote(path)) return false;
    if (_ownDataDir.hasMatch(path.replaceAll(RegExp(r'/+'), '/'))) return false;
    // Collapse double slashes to prevent bypasses, e.g. //data -> /data
    String normalized = path.replaceAll(RegExp(r'/+'), '/');
    if (path.startsWith('/') && !normalized.startsWith('/')) {
      normalized = '/$normalized';
    }

    // Normalize /sdcard and /mnt/sdcard to /storage/emulated/0
    if (normalized.startsWith('/sdcard')) {
      normalized = normalized.replaceFirst('/sdcard', '/storage/emulated/0');
    } else if (normalized.startsWith('/mnt/sdcard')) {
      normalized = normalized.replaceFirst('/mnt/sdcard', '/storage/emulated/0');
    }

    final lower = normalized.toLowerCase();
    if (lower.contains('/android/data') || lower.contains('/android/obb')) {
      return true;
    }
    // Only /data (excluding /data/media) is strictly restricted by default
    if (normalized == '/data' || (normalized.startsWith('/data/') && !normalized.startsWith('/data/media'))) {
      return true;
    }
    return false;
  }

  Future<void> enableRootMode() async {
    activeTab.useRootMode = true;
    activeTab.useShizukuMode = false;
    activeTab.needsPermission = false;
    notifyListeners();
    await loadDirectory(currentPath, showLoading: true);
  }

  Future<void> enableShizukuMode() async {
    final granted = await RootShizukuService.requestShizukuPermission();
    if (granted) {
      activeTab.useShizukuMode = true;
      activeTab.useRootMode = false;
      activeTab.needsPermission = false;
      notifyListeners();
      await loadDirectory(currentPath, showLoading: true);
    }
  }

  Future<void> loadDirectory(String path, {bool showLoading = true, bool clearCache = false}) async {
    deactivateSearchForTab(activeTab);
    // Normalize legacy sdcard paths to canonical /storage/emulated/0
    String resolvedPath = path.replaceAll(RegExp(r'/+'), '/');
    if (resolvedPath.startsWith('/sdcard')) {
      resolvedPath = resolvedPath.replaceFirst('/sdcard', '/storage/emulated/0');
    } else if (resolvedPath.startsWith('/mnt/sdcard')) {
      resolvedPath = resolvedPath.replaceFirst('/mnt/sdcard', '/storage/emulated/0');
    }
    path = resolvedPath;

    // A SAF folder that is a real folder on this phone (a tab restored from
    // before, a typed address): browse it as a local folder
    final safId = RemotePaths.connId(path);
    final safVol = safId == null ? null : _folderVolumes.where((v) => v.safConn?.id == safId && !RemotePaths.isRemote(v.path)).firstOrNull;
    if (safVol != null) {
      final rel = RemotePaths.remotePath(path);
      path = p.normalize(p.join(safVol.path, rel.startsWith('/') ? rel.substring(1) : rel));
      if (RemotePaths.connId(_rootPath) == safId) _rootPath = safVol.path;
    }

    final loadToken = ++activeTab.loadToken;
    if (RemotePaths.isRemote(path)) {
      if (currentPath != path) _highlightedPaths.clear();
      await _loadRemoteDirectory(path, showLoading: showLoading, token: loadToken);
      return;
    }
    activeTab.loadError = null;

    if (clearCache) {
      clearFolderItemCountsCache();
    }
    if (currentPath != path) {
      _highlightedPaths.clear();
    }
    if (_storageVolumes.isEmpty) {
      _detectStorageVolumes();
    }

    // Jumped into another volume (Recents, search, Show in location, ...): make that
    // volume the browsing root so Back stops at its top instead of going up into the
    // restricted /storage folder. Paths outside every volume keep the current root.
    bool within(String root) => path == root || path.startsWith('$root/');
    if (_rootPath.isEmpty || !within(_rootPath)) {
      StorageVolume? owner;
      for (final v in _storageVolumes) {
        if (within(v.path) && (owner == null || v.path.length > owner.path.length)) owner = v;
      }
      if (owner != null) _rootPath = owner.path;
    }
    // Every loaded tab records its root (tabs made before any root was set too)
    if (_rootPathValue.isNotEmpty) activeTab.rootPath = _rootPathValue;

    if (showLoading) {
      activeTab.isLoading = true;
      notifyListeners();
    }

    activeTab.isRestrictedMode = isRestrictedPath(path);

    if (activeTab.isRestrictedMode) {
      final status = await RootShizukuService.checkStatus();
      activeTab.isRootAvailable = status.isRootAvailable;
      if (status.isRootAvailable && (activeTab.useRootMode || !status.isShizukuAvailable)) {
        activeTab.useRootMode = true;
        activeTab.useShizukuMode = false;
        activeTab.needsPermission = false;
      } else if (status.isShizukuAvailable && status.shizukuPermissionGranted) {
        activeTab.useShizukuMode = true;
        activeTab.useRootMode = false;
        activeTab.needsPermission = false;
      } else {
        activeTab.needsPermission = true;
        activeTab.currentPath = path;
        activeTab.currentFiles = [];
        activeTab.isLoading = false;
        notifyListeners();
        return;
      }

      try {
        activeTab.currentPath = path;
        final items = await RootShizukuService.listFiles(path, useRoot: activeTab.useRootMode, showHiddenFiles: _showHiddenFiles);
        final folders = items.where((e) => e.isDirectory).toList();
        final files = items.where((e) => !e.isDirectory).toList();

        final filteredFiles = _filterType == FileFilterType.all
            ? files
            : files.where((e) => _matchesFilter(e.path)).toList();
        final filteredFolders = (_filterType != FileFilterType.all && _hideFoldersInFilter) ? <FileItemModel>[] : folders;

        _sortList(filteredFolders, path);
        _sortList(filteredFiles, path);
        activeTab.currentFiles = [...filteredFolders, ...filteredFiles];
      } catch (e) {
        debugPrint('Error loading restricted directory: $e');
        activeTab.currentFiles = [];
      }
      activeTab.isLoading = false;
      notifyListeners();
      return;
    }

    activeTab.needsPermission = false;
    activeTab.useRootMode = false;
    activeTab.useShizukuMode = false;

    try {
      final dir = Directory(path);
      if (await dir.exists()) {
        activeTab.currentPath = path;
        final entities = await dir.list().toList();
        _sweepStaleParts(entities);
        
        final folders = <FileItemModel>[];
        final files = <FileItemModel>[];

        final items = await Future.wait(entities.map((e) => FileItemModel.fromEntityAsync(e)));

        for (var item in items) {
          if (!_showHiddenFiles && item.isHidden) {
            continue;
          }
          if (item.isDirectory) {
            folders.add(item);
          } else {
            files.add(item);
          }
        }

        final filteredFiles = _filterType == FileFilterType.all
            ? files
            : files.where((e) => _matchesFilter(e.path)).toList();
        final filteredFolders = (_filterType != FileFilterType.all && _hideFoldersInFilter) ? <FileItemModel>[] : folders;

        _sortList(filteredFolders, path);
        _sortList(filteredFiles, path);

        activeTab.currentFiles = [...filteredFolders, ...filteredFiles];
      }
    } catch (e) {
      debugPrint('Error loading directory: $e. Fallback to restricted mode.');
      // Auto fallback to restricted mode
      activeTab.isRestrictedMode = true;
      final status = await RootShizukuService.checkStatus();
      activeTab.isRootAvailable = status.isRootAvailable;
      if (status.isRootAvailable && (activeTab.useRootMode || !status.isShizukuAvailable)) {
        activeTab.useRootMode = true;
        activeTab.useShizukuMode = false;
        activeTab.needsPermission = false;
      } else if (status.isShizukuAvailable && status.shizukuPermissionGranted) {
        activeTab.useShizukuMode = true;
        activeTab.useRootMode = false;
        activeTab.needsPermission = false;
      } else {
        activeTab.needsPermission = true;
        activeTab.currentPath = path;
        activeTab.currentFiles = [];
        activeTab.isLoading = false;
        notifyListeners();
        return;
      }

      try {
        activeTab.currentPath = path;
        final items = await RootShizukuService.listFiles(path, useRoot: activeTab.useRootMode, showHiddenFiles: _showHiddenFiles);
        final folders = items.where((e) => e.isDirectory).toList();
        final files = items.where((e) => !e.isDirectory).toList();

        final filteredFiles = _filterType == FileFilterType.all
            ? files
            : files.where((e) => _matchesFilter(e.path)).toList();
        final filteredFolders = (_filterType != FileFilterType.all && _hideFoldersInFilter) ? <FileItemModel>[] : folders;

        _sortList(filteredFolders, path);
        _sortList(filteredFiles, path);
        activeTab.currentFiles = [...filteredFolders, ...filteredFiles];
      } catch (err) {
        debugPrint('Error loading restricted directory fallback: $err');
        activeTab.currentFiles = [];
      }
    }

    activeTab.isLoading = false;
    _persistTabs();
    notifyListeners();
  }

  Future<bool> goBack() async {
    if (!canGoBack) return false;
    final exitedPath = currentPath;
    final parent = p.dirname(currentPath);
    await loadDirectory(parent, showLoading: false);
    _highlightedPaths.clear();
    _highlightedPaths.add(exitedPath);
    notifyListeners();
    Timer(const Duration(milliseconds: 2000), () {
      if (_highlightedPaths.remove(exitedPath)) {
        notifyListeners();
      }
    });
    return true;
  }

  void toggleSelection(String path) {
    if (selectedPaths.contains(path)) {
      selectedPaths.remove(path);
    } else {
      selectedPaths.add(path);
    }
    notifyListeners();
  }

  void selectAll() {
    selectedPaths.clear();
    selectedPaths.addAll(currentFiles.map((f) => f.path));
    notifyListeners();
  }

  void clearSelection() {
    selectedPaths.clear();
    notifyListeners();
  }

  Future<void> togglePinPath(String path) async {
    await PinService.togglePin(path);
    final folders = currentFiles.where((e) => e.isDirectory).toList();
    final files = currentFiles.where((e) => !e.isDirectory).toList();
    _sortList(folders, currentPath);
    _sortList(files, currentPath);
    activeTab.currentFiles = [...folders, ...files];
    notifyListeners();
  }

  void refreshDirectoryView() {
    final folders = currentFiles.where((e) => e.isDirectory).toList();
    final files = currentFiles.where((e) => !e.isDirectory).toList();
    _sortList(folders, currentPath);
    _sortList(files, currentPath);
    activeTab.currentFiles = [...folders, ...files];
    notifyListeners();
  }

  void copyFile(String path) {
    setClipboard([path], isCut: false);
  }

  void cutFile(String path) {
    setClipboard([path], isCut: true);
  }

  void copySelected() {
    if (selectedPaths.isEmpty) return;
    setClipboard(selectedPaths.toList(), isCut: false);
    selectedPaths.clear();
    notifyListeners();
  }

  void cutSelected() {
    if (selectedPaths.isEmpty) return;
    setClipboard(selectedPaths.toList(), isCut: true);
    selectedPaths.clear();
    notifyListeners();
  }

  Future<void> deleteSelected() async {
    if (selectedPaths.isEmpty) return;

    if (selectedPaths.any(RemotePaths.isRemote)) {
      activeTab.isLoading = true;
      notifyListeners();
      await _deleteRemotePaths(selectedPaths);
      selectedPaths.clear();
      activeTab.isLoading = false;
      await loadDirectory(currentPath, showLoading: false);
      return;
    }

    activeTab.isLoading = true;
    notifyListeners();

    try {
      if (RecycleBinService.isEnabled()) {
        for (final path in selectedPaths) {
          await RecycleBinService.moveToTrash(path, useRoot: useRootMode);
        }
      } else {
        for (final path in selectedPaths) {
          if (isRestrictedPath(path)) {
            await RootShizukuService.deleteItem(path, useRoot: useRootMode);
          } else {
            final type = FileSystemEntity.typeSync(path);
            if (type == FileSystemEntityType.directory) {
              await Directory(path).delete(recursive: true);
            } else {
              await File(path).delete();
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error deleting selected files: $e');
    }

    selectedPaths.clear();
    activeTab.isLoading = false;
    await loadDirectory(currentPath, showLoading: false, clearCache: true);
  }

  /// False if the paste was hidden: it ended in the background (its result is
  /// in the notification), long after the caller's screen moved on.
  Future<bool> pasteFile(BuildContext context, {bool clearAfterPaste = true, List<String>? items, bool? asCut, String? into}) async {
    // Drag & Drop: these items into that folder (same checks and conflict
    // dialog as a paste); the clipboard is left as it is
    final dropped = items != null;
    final srcs = items ?? _clipboardPaths;
    final isCut = asCut ?? _isCut;
    final target = into ?? currentPath;
    if (dropped) clearAfterPaste = false;
    if (srcs.isEmpty) return true;

    // Cut from an archive: the items' entries go once they were moved out
    // (their extracted copies, there now, gone after the paste)
    final archiveForCut = isCut && !dropped ? _sourceArchiveForCut : null;
    final archiveItemsForCut = dropped || _internalSourcePathsForCut == null
        ? null
        : [
            for (var i = 0; i < _internalSourcePathsForCut!.length; i++)
              // ('' for one whose copy is already gone, e.g. the cache was
              // cleared: never taken out of the archive)
              i < _clipboardPaths.length &&
                      FileSystemEntity.typeSync(_clipboardPaths[i], followLinks: false) != FileSystemEntityType.notFound
                  ? _internalSourcePathsForCut![i]
                  : '',
          ];

    if (RemotePaths.isRemote(target) || srcs.any(RemotePaths.isRemote)) {
      final sources = List<String>.from(srcs);
      final cut = isCut;
      final cleared = !dropped && (clearAfterPaste || cut);
      final heldArchive = _sourceArchiveForCut;
      final heldInternal = _internalSourcePathsForCut;
      if (cleared) clearClipboard();
      final run = _TransferRun(hideable: true, isCut: cut);
      final ok = await _transferRemote(sources, target, isCut: cut, use: run, ask: context);
      // Cancelled in the "already exists" dialog: what wasn't pasted yet is
      // still there to paste (not the items a move already took there)
      if (cleared && run.cancelledAtAsk && !hasClipboard) {
        final left = [for (var i = 0; i < sources.length; i++) if (!run.doneInline.contains(sources[i])) i];
        if (left.isNotEmpty) {
          setClipboard(
            [for (final i in left) sources[i]],
            isCut: cut,
            sourceArchive: heldArchive,
            internalSourcePaths: heldInternal == null ? null : [for (final i in left) if (i < heldInternal.length) heldInternal[i]],
          );
        }
      }
      await _finishArchiveCut(sources, archiveForCut, archiveItemsForCut);
      await loadDirectory(currentPath, showLoading: false);
      // (Also if brought back from the upload queue since: the caller's
      // follow-ups belong to a screen from long ago. Failed: the errors were
      // shown, no "Pasted")
      return ok && !run.wasHidden;
    }

    var failed = false;
    _isOperationCancelled = false;
    activeTab.isLoading = true;
    notifyListeners();

    final useRootMode = activeTab.useRootMode;
    if (isRestrictedPath(target) || srcs.any((p) => isRestrictedPath(p))) {
      final sources = List<String>.from(srcs);
      try {
        for (final srcPath in sources) {
          final name = p.basename(srcPath);
          // (Asked through root / Shizuku: the app itself may not see it)
          final srcIsDir = await RootShizukuService.isDirectory(srcPath, useRoot: useRootMode);
          if (srcIsDir && _isIntoItself(srcPath, target)) {
            throw Exception('Cannot ${isCut ? 'move' : 'copy'} "$name" into itself');
          }
          // Moving into the folder it is in: nothing to do
          if (isCut && _canonical(p.dirname(srcPath)) == _canonical(target)) {
            if (dropped) continue; // (a drop skips the ones already there)
            throw Exception('"$name" is already in this folder');
          }
          // Name taken: keep both (mv / cp replaced or nested into it)
          final destPath = await RootShizukuService.uniquePath(p.join(target, name), srcIsDir, useRoot: useRootMode);
          if (isCut) {
            await RootShizukuService.moveItem(srcPath, destPath, useRoot: useRootMode);
          } else {
            await RootShizukuService.copyItem(srcPath, destPath, useRoot: useRootMode);
          }
        }
        await _finishArchiveCut(sources, archiveForCut, archiveItemsForCut);
      } catch (e) {
        failed = true;
        debugPrint('Error pasting inside restricted directory: $e');
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to transfer: $e', style: const TextStyle(color: Colors.white)),
              backgroundColor: Colors.redAccent,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
      if (clearAfterPaste) {
        clearClipboard();
      }
      activeTab.isLoading = false;
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
      notifyListeners();
      return !failed; // (the caller says "Pasted")
    }

    // What this paste works on, fixed now: after Hide the user may copy other
    // things or open another folder while it runs
    final clip = List<String>.from(srcs);
    final cut = isCut;
    final dest = target;
    final tab = activeTab;
    final run = _TransferRun(hideable: true, isCut: cut)
      ..onHide = () {
        tab.isLoading = false; // the folder stays usable meanwhile
        // A move under way: its items mustn't be pasted a second time meanwhile
        // (as for network folders, which clear a cut clipboard at the start)
        if (cut && listEquals(_clipboardPaths, clip)) {
          clearClipboard(); // (notifies)
        } else {
          notifyListeners();
        }
      };
    _visibleTransfer = run;
    final entries = <String, OngoingOperation>{}; // pasted item → its entry
    // Small files moved to another volume: their originals are deleted in
    // batches, after one sync for all of them (one fsync per file is slow)
    final pendingDeletes = <({File copy, int size, File original})>[];
    Future<void> deletePending() async {
      if (pendingDeletes.isEmpty) return;
      final batch = List.of(pendingDeletes);
      pendingDeletes.clear();
      var synced = false;
      try {
        synced = (await Process.run('sync', const [])).exitCode == 0;
      } catch (_) {}
      for (final d in batch) {
        if (!synced) await _fsync(d.copy);
        _checkCopied(d.copy, d.size, d.original);
        await d.original.delete();
      }
    }
    try {
      // 1. Calculate total size and gather all files
      int totalBytes = 0;
      final linksIn = <String, int>{}; // links inside folders: not copied, said so at the end
      final List<Map<String, dynamic>> itemsToProcess = [];

      // A drop moving items of several folders (search results): the ones
      // already there are skipped, the rest moved (a paste stops instead)
      if (dropped && cut) {
        clip.removeWhere((src) => _canonical(p.dirname(src)) == _canonical(dest));
        if (clip.isEmpty) {
          tab.isLoading = false;
          notifyListeners();
          return false;
        }
      }

      for (final srcPath in clip) {
        final type = FileSystemEntity.typeSync(srcPath);
        final isSameFolder = p.dirname(srcPath) == dest;

        if (type == FileSystemEntityType.directory && _isIntoItself(srcPath, dest)) {
          if (context.mounted) {
            await FileActionDialogs.showWarningDialog(
              context,
              title: 'Operation Cancelled',
              content: 'Cannot ${cut ? 'move' : 'copy'} "${p.basename(srcPath)}" into itself.',
            );
          }
          tab.isLoading = false;
          notifyListeners();
          return false;
        }

        if (isSameFolder && cut) {
          if (context.mounted) {
            await FileActionDialogs.showWarningDialog(
              context,
              title: 'Operation Cancelled',
              content: 'Cannot cut and paste a file into the same folder.',
            );
          }
          if (!dropped) clearClipboard();
          tab.isLoading = false;
          notifyListeners();
          return false; // (no "Pasted")
        }

        if (type == FileSystemEntityType.file) {
          final file = File(srcPath);
          final size = file.lengthSync();
          totalBytes += size;
          
          String destPath = p.join(dest, p.basename(srcPath));
          if (isSameFolder && !cut) {
            destPath = _getCopyUniquePath(destPath, false);
          }

          itemsToProcess.add({
            'top': srcPath,
            'source': file,
            'destPath': destPath,
            'size': size,
            'isDir': false,
          });
        } else if (type == FileSystemEntityType.directory) {
          final dir = Directory(srcPath);
          
          String topDestPath = p.join(dest, p.basename(srcPath));
          if (isSameFolder && !cut) {
            topDestPath = _getCopyUniquePath(topDestPath, true);
          }

          itemsToProcess.add({
            'top': srcPath,
            'source': dir,
            'destPath': topDestPath,
            'size': 0,
            'isDir': true,
          });

          try {
            final entities = dir.listSync(recursive: true, followLinks: false);
            for (final entity in entities) {
              final relPath = p.relative(entity.path, from: srcPath);
              final destPath = p.join(topDestPath, relPath);
              
              if (entity is Directory) {
                itemsToProcess.add({
            'top': srcPath,
                  'source': entity,
                  'destPath': destPath,
                  'size': 0,
                  'isDir': true,
                });
              } else if (entity is File) {
                final size = entity.lengthSync();
                totalBytes += size;
                itemsToProcess.add({
            'top': srcPath,
                  'source': entity,
                  'destPath': destPath,
                  'size': size,
                  'isDir': false,
                });
              } else if (entity is Link) {
                linksIn[srcPath] = (linksIn[srcPath] ?? 0) + 1;
              }
            }
          } catch (e) {
            // A folder inside can't be read: nothing is pasted (an empty or
            // partial copy would look complete)
            throw Exception('can\'t read inside "${p.basename(srcPath)}": ${_errorText(e)}');
          }
        }
      }

      // Operations list: one entry per pasted item, "Waiting" until its turn
      final topBytes = <String, int>{};
      final topLast = <String, int>{}; // its last index in itemsToProcess
      for (var k = 0; k < itemsToProcess.length; k++) {
        final it = itemsToProcess[k];
        final top = it['top'] as String;
        topBytes[top] = (topBytes[top] ?? 0) + (it['size'] as int);
        topLast[top] = k;
      }
      for (final top in topLast.keys) {
        entries[top] = _trackItem(run, top, dest);
      }
      final topDone = <String, int>{};
      void bump(String top, int n) {
        final e = entries[top];
        if (e == null) return;
        topDone[top] = (topDone[top] ?? 0) + n;
        final total = topBytes[top] ?? 0;
        e.progress.value = total > 0 ? (topDone[top]! / total).clamp(0.0, 1.0) : null;
      }

      // 2. Initialize progress tracking variables
      int bytesProcessed = 0;
      final stopwatch = Stopwatch()..start();
      final totalFiles = itemsToProcess.length;

      _reportRun(run, FileOperationProgress(
        totalFiles: totalFiles,
        currentFileIndex: 1,
        currentFileName: 'Starting...',
        percentage: 0.0,
        speedMBs: 0.0,
        eta: Duration.zero,
        totalBytes: totalBytes > 0 ? totalBytes : 1,
        bytesProcessed: 0,
      ));

      ConflictResult? cachedResolution;
      final Set<String> skippedPaths = {};
      final movedTrees = <String>[];
      final List<String> finalTopLevelDestPaths = [];

      // 3. Process items sequentially
      for (int i = 0; i < itemsToProcess.length; i++) {
        if (run.cancelled) {
          throw Exception('Cancelled');
        }

        final item = itemsToProcess[i];
        final top = item['top'] as String;
        // Inside a folder already moved whole
        if (movedTrees.any((t) => p.isWithin(t, (item['source'] as FileSystemEntity).path))) continue;
        entries[top]?.started.value = true;
        // Items before this one are done: off the list
        for (final t in topLast.keys.where((t) => topLast[t]! < i && entries.containsKey(t)).toList()) {
          OperationsTracker.instance.remove(entries.remove(t));
        }
        final source = item['source'];
        String destPath = item['destPath'];
        final int size = item['size'];
        final bool isDir = item['isDir'];

        final fileName = p.basename(source.path);

        // Check if this item is within a skipped directory tree
        bool isSkipped = false;
        for (final skipped in skippedPaths) {
          if (p.isWithin(skipped, destPath) || destPath == skipped) {
            isSkipped = true;
            break;
          }
        }

        if (isSkipped) {
          if (!isDir) {
            totalBytes -= size;
            topBytes[top] = (topBytes[top] ?? 0) - size; // its entry still reaches 100%
          }
          continue;
        }

        String finalDestPath = destPath;
        bool shouldProcess = true;

        // Check if there is a conflict
        final destExists = FileSystemEntity.typeSync(destPath) != FileSystemEntityType.notFound;
        if (destExists) {
          ConflictDialogResponse? response;
          ConflictResult? resolution = cachedResolution;

          if (resolution == null) {
            if (context.mounted) {
              response = await ConflictDialog.show(
                context,
                fileName: fileName,
                sourceFile: File(source.path),
                destFile: File(destPath),
              );

              if (response != null) {
                resolution = response.result;
                if (response.applyToAll &&
                    (resolution == ConflictResult.overwrite ||
                     resolution == ConflictResult.keepBoth ||
                     resolution == ConflictResult.skip)) {
                  cachedResolution = resolution;
                }
              } else {
                resolution = ConflictResult.cancel;
              }
            } else {
              // Nobody to ask (hidden, and the screen it started from is gone)
              throw Exception('"$fileName" already exists there');
            }
          }

          if (resolution == ConflictResult.cancel) {
            run.cancelled = true; // the user's choice: no "failed" notification when hidden
            throw Exception('Cancelled');
          } else if (resolution == ConflictResult.skip) {
            shouldProcess = false;
            skippedPaths.add(destPath);
          } else if (resolution == ConflictResult.keepBoth) {
            finalDestPath = _getUniquePath(destPath, isDir);
            if (isDir) {
              _updateSubsequentDestPaths(itemsToProcess, i + 1, destPath, finalDestPath);
            }
          } else if (resolution == ConflictResult.rename) {
            final customName = response?.customName ?? fileName;
            finalDestPath = p.join(p.dirname(destPath), customName);
            finalDestPath = _getUniquePath(finalDestPath, isDir);
            if (isDir) {
              _updateSubsequentDestPaths(itemsToProcess, i + 1, destPath, finalDestPath);
            }
          } else if (resolution == ConflictResult.overwrite) {
            // Overwrite: we do nothing to the path. If it's a file, it will overwrite it.
            // If it's a folder, it will merge it.
          }
        }

        if (!shouldProcess) {
          if (!isDir) {
            totalBytes -= size;
            topBytes[top] = (topBytes[top] ?? 0) - size;
          }
          continue;
        }

        final isTopLevel = clip.contains(source.path);
        if (isTopLevel) {
          finalTopLevelDestPaths.add(finalDestPath);
        }

        // A folder moved on the same volume, nothing in the way: one rename
        // (keeps the folders' times; fast)
        if (isDir &&
            cut &&
            isTopLevel &&
            FileSystemEntity.typeSync(finalDestPath, followLinks: false) == FileSystemEntityType.notFound) {
          try {
            await Directory(source.path).rename(finalDestPath);
            movedTrees.add(source.path);
            final b = topBytes[top] ?? 0;
            bytesProcessed += b;
            bump(top, b);
            continue;
          } catch (_) {
            // Another volume: file by file below
          }
        }

        double basePercent = totalBytes > 0 ? (bytesProcessed / totalBytes) : (i / totalFiles);
        _reportRun(run, FileOperationProgress(
          totalFiles: totalFiles,
          currentFileIndex: i + 1,
          currentFileName: fileName,
          percentage: basePercent,
          speedMBs: stopwatch.elapsedMilliseconds > 0 
              ? (bytesProcessed / (1000 * 1000)) / (stopwatch.elapsed.inMilliseconds / 1000.0)
              : 0.0,
          eta: Duration.zero,
          totalBytes: totalBytes > 0 ? totalBytes : 1,
          bytesProcessed: bytesProcessed,
        ));

        if (isDir) {
          final destDir = Directory(finalDestPath);
          if (!destDir.existsSync()) {
            await destDir.create(recursive: true);
          }
        } else {
          final parentDir = Directory(p.dirname(finalDestPath));
          if (!parentDir.existsSync()) {
            await parentDir.create(recursive: true);
          }

          final srcFile = source as File;
          final destFile = File(finalDestPath);

          if (cut) {
            try {
              // (rename replaces an existing file; a failed copy below keeps it)
              await srcFile.rename(finalDestPath);
              bytesProcessed += size;
              bump(top, size);
            } catch (_) {
              await _copyFileWithProgress(
                srcFile,
                destFile,
                isCancelled: () => run.cancelled,
                onChunkCopied: (chunkSize) {
                  bytesProcessed += chunkSize;
                  bump(top, chunkSize);
                  final elapsedSeconds = stopwatch.elapsed.inMilliseconds / 1000.0;
                  final speed = elapsedSeconds > 0 ? (bytesProcessed / (1000 * 1000)) / elapsedSeconds : 0.0;
                  final remainingBytes = totalBytes - bytesProcessed;
                  final etaSeconds = speed > 0 ? (remainingBytes / (1000 * 1000)) / speed : 0.0;

                  _reportRun(run, FileOperationProgress(
                    totalFiles: totalFiles,
                    currentFileIndex: i + 1,
                    currentFileName: fileName,
                    percentage: totalBytes > 0 ? (bytesProcessed / totalBytes) : (i / totalFiles),
                    speedMBs: speed,
                    eta: Duration(seconds: etaSeconds.round()),
                    totalBytes: totalBytes > 0 ? totalBytes : 1,
                    bytesProcessed: bytesProcessed,
                  ));
                },
                sync: size >= _syncEachAbove,
              );
              // Another volume: the original goes only once the copy is
              // complete and on the disk
              if (size >= _syncEachAbove) {
                _checkCopied(destFile, size, srcFile);
                await srcFile.delete();
              } else {
                pendingDeletes.add((copy: destFile, size: size, original: srcFile));
                if (pendingDeletes.length >= 256) await deletePending();
              }
            }
          } else {
            await _copyFileWithProgress(
              srcFile,
              destFile,
              isCancelled: () => run.cancelled,
              onChunkCopied: (chunkSize) {
                bytesProcessed += chunkSize;
                bump(top, chunkSize);
                final elapsedSeconds = stopwatch.elapsed.inMilliseconds / 1000.0;
                final speed = elapsedSeconds > 0 ? (bytesProcessed / (1000 * 1000)) / elapsedSeconds : 0.0;
                final remainingBytes = totalBytes - bytesProcessed;
                final etaSeconds = speed > 0 ? (remainingBytes / (1000 * 1000)) / speed : 0.0;

                _reportRun(run, FileOperationProgress(
                  totalFiles: totalFiles,
                  currentFileIndex: i + 1,
                  currentFileName: fileName,
                  percentage: totalBytes > 0 ? (bytesProcessed / totalBytes) : (i / totalFiles),
                  speedMBs: speed,
                  eta: Duration(seconds: etaSeconds.round()),
                  totalBytes: totalBytes > 0 ? totalBytes : 1,
                  bytesProcessed: bytesProcessed,
                ));
              },
            );
          }
        }
      }

      await deletePending();
      if (cut) {
        // The files were moved one by one: remove the folders they leave empty.
        // Anything still inside (skipped on a conflict, links) stays where it was
        for (final srcPath in clip) {
          if (FileSystemEntity.typeSync(srcPath, followLinks: false) == FileSystemEntityType.directory) {
            _removeEmptyFolders(Directory(srcPath));
          }
        }
      }

      await _finishArchiveCut(clip, archiveForCut, archiveItemsForCut);

      // (Not a clipboard filled again while this ran hidden)
      if (clearAfterPaste && listEquals(_clipboardPaths, clip)) {
        clearClipboard();
      }
      
      _highlightedPaths.clear();
      _highlightedPaths.addAll(finalTopLevelDestPaths);
      _shouldScrollToHighlight = true;

      Timer(const Duration(milliseconds: 2000), () {
        bool changed = false;
        for (final path in finalTopLevelDestPaths) {
          if (_highlightedPaths.remove(path)) {
            changed = true;
          }
        }
        if (changed) {
          notifyListeners();
        }
      });

      _finishRun(run, message: '${cut ? 'Moved' : 'Copied'} ${clip.length} item${clip.length == 1 ? '' : 's'} to $dest');
      // (A folder moved whole by one rename took its links along)
      final linksLeft = linksIn.entries.where((e) => !movedTrees.contains(e.key)).fold<int>(0, (a, e) => a + e.value);
      if (linksLeft > 0) {
        _notifyRemote('$linksLeft link${linksLeft == 1 ? '' : 's'} inside ${linksLeft == 1 ? 'was' : 'were'} not '
            '${cut ? 'moved (still in the original folder)' : 'copied'}');
      }
    } catch (e) {
      debugPrint('Error pasting file: $e');
      failed = true;
      // Copies already complete: their originals go too (no duplicates)
      try {
        await deletePending();
      } catch (_) {}
      _finishRun(run, message: '${p.basename(dest)}: ${_errorText(e)}', failed: true);
      // (Hidden: the notification says it; Cancel needs no message)
      if (!run.hidden && !run.cancelled) _notifyRemote('${cut ? 'Move' : 'Copy'} failed: ${_errorText(e)}');
    } finally {
      OperationsTracker.instance.removeAll(entries.values);
      if (!run.finished) _finishRun(run, message: '');
      // (Hidden: Hide already did; the tab may be busy with a later operation)
      if (!run.hidden) tab.isLoading = false;
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
      notifyListeners();
    }
    return !failed && !run.wasHidden;
  }

  String _getUniquePath(String destPath, bool isDir) {
    // Anything of that name counts (a file blocks a folder's name and back)
    bool taken(String x) => FileSystemEntity.typeSync(x, followLinks: false) != FileSystemEntityType.notFound;
    if (!taken(destPath)) return destPath;
    final parent = p.dirname(destPath);
    final ext = isDir ? '' : p.extension(destPath);
    final base = isDir ? p.basename(destPath) : p.basenameWithoutExtension(destPath);
    for (var counter = 1;; counter++) {
      final candidate = p.join(parent, '$base ($counter)$ext');
      if (!taken(candidate)) return candidate;
    }
  }

  /// [path] resolved (links, /sdcard) and lowercased: shared storage ignores
  /// case, so "Download" and "download" are one folder.
  static String _canonical(String path) {
    // Resolve the deepest part that exists (a folder about to be created
    // isn't there yet), keep the rest as written
    var head = p.normalize(path);
    var tail = '';
    String resolved;
    while (true) {
      try {
        resolved = Directory(head).resolveSymbolicLinksSync();
        break;
      } catch (_) {
        final parent = p.dirname(head);
        if (parent == head) {
          resolved = head;
          break;
        }
        tail = tail.isEmpty ? p.basename(head) : p.join(p.basename(head), tail);
        head = parent;
      }
    }
    final full = tail.isEmpty ? resolved : p.join(resolved, tail);
    // Shared storage and SD cards ignore case; /data and others don't
    return full.startsWith('/storage/') || full.startsWith('/mnt/') ? full.toLowerCase() : full;
  }

  /// Whether [destFolder] is [src] itself or inside it (any path spelling).
  static bool _isIntoItself(String src, String destFolder) {
    final s = _canonical(src);
    final d = _canonical(destFolder);
    return s == d || p.isWithin(s, d);
  }

  String _getCopyUniquePath(String destPath, bool isDir) {
    String parent = p.dirname(destPath);
    if (isDir) {
      String base = p.basename(destPath);
      String copyBase = '$base (copy)';
      if (!Directory(p.join(parent, copyBase)).existsSync()) {
        return p.join(parent, copyBase);
      }
      int counter = 1;
      while (true) {
        final candidate = p.join(parent, '$copyBase ($counter)');
        if (!Directory(candidate).existsSync()) {
          return candidate;
        }
        counter++;
      }
    } else {
      String ext = p.extension(destPath);
      String base = p.basenameWithoutExtension(destPath);
      String copyBase = '$base (copy)';
      if (!File(p.join(parent, '$copyBase$ext')).existsSync()) {
        return p.join(parent, '$copyBase$ext');
      }
      int counter = 1;
      while (true) {
        final candidate = p.join(parent, '$copyBase ($counter)$ext');
        if (!File(candidate).existsSync()) {
          return candidate;
        }
        counter++;
      }
    }
  }

  void _updateSubsequentDestPaths(List<Map<String, dynamic>> items, int startIndex, String oldParentPath, String newParentPath) {
    for (int j = startIndex; j < items.length; j++) {
      final subDest = items[j]['destPath'] as String;
      if (p.isWithin(oldParentPath, subDest) || subDest == oldParentPath) {
        final relativePart = p.relative(subDest, from: oldParentPath);
        items[j]['destPath'] = p.join(newParentPath, relativePart);
      }
    }
  }

  /// Deletes [dir] and the folders under it that are empty, deepest first;
  /// folders that still hold something are kept.
  void _removeEmptyFolders(Directory dir) {
    List<Directory> subs;
    try {
      subs = dir.listSync(recursive: true, followLinks: false).whereType<Directory>().toList()
        ..sort((a, b) => b.path.length.compareTo(a.path.length));
    } catch (_) {
      return;
    }
    for (final d in [...subs, dir]) {
      try {
        d.deleteSync(); // not recursive: fails when not empty
      } catch (_) {}
    }
  }

  Future<void> _copyFileWithProgress(
    File source,
    File destination, {
    required Function(int chunkSize) onChunkCopied,
    bool Function()? isCancelled,
    bool sync = false, // on the disk before returning (a move deletes the original next)
  }) async {
    final reader = source.openRead();
    // Into a part file, renamed when complete: a failed or cancelled copy
    // leaves no truncated file under the real name (nor replaces an old one)
    final part = _partFile(destination.path);
    final writer = part.openWrite();
    var unflushed = 0;
    var done = false;

    try {
      await for (final chunk in reader) {
        if (isCancelled?.call() ?? _isOperationCancelled) {
          throw Exception('Cancelled');
        }
        writer.add(chunk);
        // Wait for the disk every 4 MB: internal storage reads far faster than
        // an SD card / USB drive writes, so the whole file queued in memory
        if ((unflushed += chunk.length) >= 4 << 20) {
          await writer.flush();
          unflushed = 0;
        }
        onChunkCopied(chunk.length);
      }
      await writer.close();
      try {
        await part.setLastModified(await source.lastModified());
      } catch (_) {}
      if (sync) await _fsync(part);
      done = true;
    } finally {
      if (!done) {
        try {
          await writer.close();
        } catch (_) {}
        try {
          await part.delete();
        } catch (_) {}
      }
    }
    try {
      await part.rename(destination.path);
    } catch (_) {
      // (e.g. a folder of that name: the whole copy is in the part)
      try {
        await part.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Throws unless [copy] has [size] bytes and [original] still does: a move
  /// keeps the original otherwise (it changed meanwhile, or the copy is short).
  /// The copy that doesn't match is deleted, so no stale duplicate is left.
  void _checkCopied(File copy, int size, File original) {
    final got = copy.lengthSync();
    final now = original.lengthSync();
    if (got != size || now != size) {
      try {
        copy.deleteSync();
      } catch (_) {}
      throw Exception(now != size
          ? '"${p.basename(original.path)}" changed while it was being moved; the original was kept'
          : 'the copy of "${p.basename(original.path)}" has $got of $size bytes; the original was kept');
    }
  }

  /// Cut from an archive and pasted: removes from [archive] the entries of the
  /// items that were moved out (their extracted copy, in [sources] at the same
  /// index, is gone). Skipped or failed ones stay in the archive.
  Future<void> _finishArchiveCut(List<String> sources, String? archive, List<String>? items) async {
    if (archive == null || items == null || items.length != sources.length) return;
    final moved = [
      for (var i = 0; i < items.length; i++)
        if (items[i].isNotEmpty &&
            FileSystemEntity.typeSync(sources[i], followLinks: false) == FileSystemEntityType.notFound)
          items[i],
    ];
    if (moved.isEmpty) return;
    final ok = await ArchiveService.deleteItemsFromArchive(archivePath: archive, internalPathsToDelete: moved);
    if (!ok) _notifyRemote('Moved, but ${p.basename(archive)} could not be updated: the items are still in it too');
  }

  /// Hidden temporary file next to [path] that a copy writes before it's renamed.
  /// (Its own per copy: two copies to the same name don't share one.)
  File _partFile(String path) {
    final name = p.basename(path);
    // Very long names: ".<name>.<id>.nfpart" would pass the 255-byte limit
    final base = utf8.encode(name).length > 200 ? 'nf${name.hashCode.toUnsigned(32)}' : name;
    return File(p.join(p.dirname(path), '.$base.${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}.nfpart'));
  }

  /// Files this size and up are synced one by one on a move to another volume;
  /// smaller ones in batches.
  static const _syncEachAbove = 4 << 20;

  static Future<void> _fsync(File f) async {
    final raf = await f.open(mode: FileMode.append);
    try {
      await raf.flush(); // fsync
    } finally {
      await raf.close();
    }
  }

  static final _partName = RegExp(r'^\..+\.[0-9a-f]+\.nfpart$');

  /// Part files left by a copy / download / compression the app was killed in
  /// (not written to for an hour): deleted when their folder is opened.
  void _sweepStaleParts(List<FileSystemEntity> entities) {
    final cutoff = DateTime.now().subtract(const Duration(hours: 1));
    for (final e in entities) {
      if (e is! File || !_partName.hasMatch(p.basename(e.path))) continue;
      () async {
        try {
          if ((await e.stat()).modified.isBefore(cutoff)) await e.delete();
        } catch (_) {}
      }();
    }
  }

  /// Part files an upload left on a server when the app was killed: deleted
  /// when their folder is opened. (A day old: the server's clock may differ.)
  void _sweepStaleRemoteParts(List<FileItemModel> items) {
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    for (final f in items) {
      if (f.isDirectory || !_partName.hasMatch(p.basename(f.path))) continue;
      if (f.modified.millisecondsSinceEpoch <= 0 || !f.modified.isBefore(cutoff)) continue;
      unawaited(_remote(f.path, (c, rp) => c.delete(rp, false)).then((_) {}, onError: (_) {}));
    }
  }

  Future<void> deleteFile(String path) async {
    if (RemotePaths.isRemote(path)) {
      await _deleteRemotePaths([path]);
      await loadDirectory(currentPath, showLoading: false);
      return;
    }
    try {
      if (RecycleBinService.isEnabled()) {
        await RecycleBinService.moveToTrash(path, useRoot: useRootMode);
      } else {
        if (isRestrictedPath(path)) {
          await RootShizukuService.deleteItem(path, useRoot: useRootMode);
        } else {
          final type = FileSystemEntity.typeSync(path);
          if (type == FileSystemEntityType.directory) {
            await Directory(path).delete(recursive: true);
          } else {
            await File(path).delete();
          }
        }
      }
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
    } catch (e) {
      debugPrint('Error deleting file: $e');
    }
  }

  Future<void> renameFile(String oldPath, String newName) async {
    if (RemotePaths.isRemote(oldPath)) return _renameRemote(oldPath, newName);
    try {
      if (isRestrictedPath(oldPath)) {
        await RootShizukuService.renameItem(oldPath, newName, useRoot: useRootMode);
      } else {
        if (newName.contains('/') || newName == '.' || newName == '..') {
          throw Exception('"$newName" is not a valid name');
        }
        final newPath = p.join(p.dirname(oldPath), newName);
        // rename() replaces an existing file: refuse, unless it is the same
        // file under another case (case-insensitive shared storage)
        if (FileSystemEntity.typeSync(newPath, followLinks: false) != FileSystemEntityType.notFound &&
            !FileSystemEntity.identicalSync(oldPath, newPath)) {
          throw Exception('"$newName" already exists');
        }
        final type = FileSystemEntity.typeSync(oldPath);
        FileSystemEntity entity = type == FileSystemEntityType.directory ? Directory(oldPath) : File(oldPath);
        // Only the case changes: case-insensitive storage ignores that rename,
        // so through a temporary name
        if (newName != p.basename(oldPath) && newName.toLowerCase() == p.basename(oldPath).toLowerCase()) {
          final temp = await entity.rename(_partFile(oldPath).path);
          try {
            await temp.rename(newPath);
          } catch (_) {
            await temp.rename(oldPath); // (a part name: swept later otherwise)
            rethrow;
          }
        } else {
          await entity.rename(newPath);
        }
      }
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
    } catch (e) {
      debugPrint('Error renaming file: $e');
      _notifyRemote('Couldn\'t rename "${p.basename(oldPath)}": ${_errorText(e)}');
    }
  }

  Future<String?> createFolder(String name) async {
    if (RemotePaths.isRemote(currentPath)) return _createRemoteEntry(name, isDir: true);
    try {
      String finalName = name;
      final targetPath = p.join(currentPath, name);
      if (FileSystemEntity.typeSync(targetPath) != FileSystemEntityType.notFound) {
        final uniquePath = _getUniquePath(targetPath, true);
        finalName = p.basename(uniquePath);
      }
      if (isRestrictedPath(currentPath)) {
        await RootShizukuService.createFolder(currentPath, finalName, useRoot: useRootMode);
      } else {
        final newPath = p.join(currentPath, finalName);
        await Directory(newPath).create();
      }
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
      return finalName;
    } catch (e) {
      debugPrint('Error creating folder: $e');
      return null;
    }
  }

  Future<String?> createFile(String name) async {
    if (RemotePaths.isRemote(currentPath)) return _createRemoteEntry(name, isDir: false);
    try {
      String finalName = name;
      final targetPath = p.join(currentPath, name);
      if (FileSystemEntity.typeSync(targetPath) != FileSystemEntityType.notFound) {
        final uniquePath = _getUniquePath(targetPath, false);
        finalName = p.basename(uniquePath);
      }
      if (isRestrictedPath(currentPath)) {
        await RootShizukuService.createFile(currentPath, finalName, useRoot: useRootMode);
      } else {
        final newPath = p.join(currentPath, finalName);
        await File(newPath).create();
      }
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
      return finalName;
    } catch (e) {
      debugPrint('Error creating file: $e');
      return null;
    }
  }

  Future<void> updateFileInList(String filePath) async {
    try {
      // Folders too (permissions edited from Info)
      final stat = await FileStat.stat(filePath);
      if (stat.type != FileSystemEntityType.notFound) {
        bool updated = false;
        for (var tab in _tabs) {
          final index = tab.currentFiles.indexWhere((item) => item.path == filePath);
          if (index != -1) {
            final oldItem = tab.currentFiles[index];
            tab.currentFiles[index] = FileItemModel(
              entity: oldItem.entity,
              name: oldItem.name,
              path: oldItem.path,
              isDirectory: oldItem.isDirectory,
              size: stat.size,
              modified: stat.modified,
              mode: stat.mode,
            );
            updated = true;
          }
        }
        if (updated) {
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('Error updating file in list: $e');
    }
  }

  Future<void> createArchive({
    required String archiveName,
    required String format,
    required int compressionLevel,
    String? password,
    int? splitSizeMB,
    required bool deleteSource,
    required bool separateArchives,
    List<String>? targetPaths,
    BuildContext? context,
  }) async {
    final paths = targetPaths ?? (selectedPaths.isNotEmpty ? selectedPaths.toList() : [currentPath]);

    // "Delete source" with the archive saved inside a folder being archived would
    // delete the new archive too (e.g. compressing the folder you're in)
    if (deleteSource && paths.any((s) => s == currentPath || p.isWithin(s, currentPath))) {
      if (context != null && context.mounted) {
        await FileActionDialogs.showWarningDialog(
          context,
          title: "Can't delete the source",
          content: 'The archive would be saved inside a folder that is being deleted. '
              'Compress it again without "Delete source", or from the parent folder.',
        );
      }
      return;
    }

    if (RemotePaths.isRemote(currentPath) || paths.any(RemotePaths.isRemote)) {
      if (context == null || !context.mounted) return;
      await _createRemoteArchive(
        context,
        paths,
        archiveName: archiveName,
        format: format,
        compressionLevel: compressionLevel,
        deleteSource: deleteSource,
        password: password,
        splitSizeMB: splitSizeMB,
        separateArchives: separateArchives,
      );
      return;
    }

    // TAR.LZ4 is written from disk at any size, but this app unpacks it in
    // memory (TAR.ZSTD is read natively, like 7z)
    if (format == 'tar.lz4') {
      final totalSize = await _calculateTotalSize(paths);
      if (totalSize > 600 * 1024 * 1024) {
        if (context != null && context.mounted) {
          await FileActionDialogs.showWarningDialog(
            context,
            title: 'Compression Limit Exceeded',
            content: 'This app can only open TAR.LZ4 archives of up to about 600 MB. Please use ZIP, 7Z or TAR.ZSTD for larger files.',
          );
        }
        selectedPaths.clear();
        notifyListeners();
        return;
      }
    }

    if (context != null) {
      // (Not "loading": the job's dialog covers the folder, and once hidden, or
      // waiting for another archive job, the folder is used as usual)
      selectedPaths.clear();
      notifyListeners();
      final destinationPath = p.join(currentPath, '$archiveName.$format');
      await BackgroundArchiveService.instance.startCompression(
        context: context,
        sourcePaths: paths,
        destinationPath: destinationPath,
        format: format,
        level: compressionLevel,
        deleteSource: deleteSource,
        splitSizeMB: splitSizeMB,
        password: password,
        separateArchives: separateArchives,
      );
    } else {
      activeTab.isLoading = true;
      notifyListeners();
      try {
        await ArchiveService.createArchive(
          sourcePaths: paths,
          destinationDir: currentPath,
          archiveName: archiveName,
          format: format,
          compressionLevel: compressionLevel,
          password: password,
          splitSizeMB: splitSizeMB,
          deleteSource: deleteSource,
          separateArchives: separateArchives,
        );
      } catch (e) {
        debugPrint('Error creating archive: $e');
      }

      selectedPaths.clear();
      await loadDirectory(currentPath, showLoading: false, clearCache: true);
    }
  }

  Future<int> _calculateTotalSize(List<String> paths) async {
    int total = 0;
    for (final path in paths) {
      try {
        final type = FileSystemEntity.typeSync(path);
        if (type == FileSystemEntityType.file) {
          total += File(path).lengthSync();
        } else if (type == FileSystemEntityType.directory) {
          final dir = Directory(path);
          await for (final entity in dir.list(recursive: true, followLinks: false)) {
            if (entity is File) {
              total += entity.lengthSync();
            }
          }
        }
      } catch (e) {
        debugPrint('Error calculating size for $path: $e');
      }
    }
    return total;
  }

  /// Folder to extract into: "photos.zip" → "photos", "photos.part1.rar" → "photos".
  static String _extractFolderName(String path) => NativeArchiveService.handles(path)
      ? NativeArchiveService.baseName(p.basename(path))
      : p.basenameWithoutExtension(path);

  Future<void> extractArchiveDirectly(BuildContext context, String path) async {
    if (RemotePaths.isRemote(path)) return _extractRemoteArchive(context, path);
    final destDir = p.join(p.dirname(path), _extractFolderName(path));
    final res = await ExtractArchiveDialog.show(context, archiveName: p.basename(path), defaultDestDir: destDir);
    if (res != null && context.mounted) {
      await BackgroundArchiveService.instance.startExtraction(
        context: context,
        archivePath: path,
        destinationDir: res.destinationDir,
        password: res.password,
      );
    }
  }

  /// Text/code files that open in the text editor on tap. Files without an
  /// extension are excluded: they go to "Open with" (⋮ > Edit still works).
  bool _isOpenableAsText(String path) {
    // No extension (e.g. "hosts", "README"): text if the content looks like text
    if (p.extension(path).isEmpty) return looksLikeTextFile(path);
    return FileUtils.isTextOrCode(path);
  }

  /// Sniffs the first 4 KB: empty, or no NUL bytes and valid UTF-8 → text.
  static bool looksLikeTextFile(String path) {
    // (A folder on this phone: sniffed before opening, see OnPhoneFiles.sniff)
    if (OnPhoneFiles.handles(path)) return OnPhoneFiles.looksLikeText(path) ?? false;
    RandomAccessFile? raf;
    try {
      raf = File(path).openSync();
      final bytes = raf.readSync(4096);
      if (bytes.isEmpty) return true;
      if (bytes.contains(0)) return false;
      // Allow a multi-byte character cut off at the 4 KB boundary
      const Utf8Decoder(allowMalformed: false).convert(bytes.length == 4096 ? OnPhoneFiles.wholeChars(bytes) : bytes);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        raf?.closeSync();
      } catch (_) {}
    }
  }

  bool hasNativeViewer(String path) {
    final mimeType = lookupMimeType(path) ?? '';
    final ext = p.extension(path).toLowerCase();
    const docExts = ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.epub', '.odt'];
    
    if (FileUtils.isArchive(path)) return true;
    if (mimeType.startsWith('image/')) return true;
    if (_isOpenableAsText(path)) return true;
    if (const ['.db', '.sqlite', '.sqlite3', '.db3'].contains(ext)) return true;
    if (docExts.contains(ext)) return true;
    if (ApkInstallerService.isApk(path)) return true;
    // Unrecognized types (e.g. .jar, .iso) have no built-in viewer; they go to "Open with"
    return false;
  }

  // ── Built-in viewer toggles (Settings > File Actions & Viewers) ──

  /// Which built-in viewer handles [path]: 'archive', 'text', 'pdf', 'image', 'audio',
  /// 'video', 'database', 'document', or null. Same precedence as [openFileNatively].
  String? viewerKindFor(String path) {
    final mimeType = lookupMimeType(path) ?? '';
    final ext = p.extension(path).toLowerCase();
    if (FileUtils.isArchive(path)) return 'archive';
    if (mimeType.startsWith('image/')) return 'image';
    if (mimeType.startsWith('video/') || FileUtils.isVideo(path)) return 'video';
    if (mimeType.startsWith('audio/')) return 'audio';
    if (ext == '.pdf') return 'pdf';
    if (_isOpenableAsText(path)) return 'text';
    if (const ['.db', '.sqlite', '.sqlite3', '.db3'].contains(ext)) return 'database';
    if (const ['.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.epub', '.odt'].contains(ext)) return 'document';
    return null;
  }

  /// Audio and video have no built-in player (removed); they always go to "Open with".
  bool isBuiltInViewerEnabled(String kind) =>
      kind != 'audio' && kind != 'video' && PreferencesService.getBuiltInViewerEnabled(kind);

  void setBuiltInViewerEnabled(String kind, bool enabled) {
    PreferencesService.saveBuiltInViewerEnabled(kind, enabled);
    notifyListeners();
  }

  /// True if [path] should skip the built-in viewer (its toggle is off).
  bool shouldOpenExternally(String path) {
    final kind = viewerKindFor(path);
    return kind != null && !isBuiltInViewerEnabled(kind);
  }

  /// Opens [path] in the built-in text editor regardless of its type ("Edit" menu item).
  Future<void> openInTextEditor(BuildContext context, String path) async {
    // A folder on this phone (Termux): edited in place, no copy
    if (OnPhoneFiles.handles(path)) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => TextEditorScreen(filePath: path)));
      return;
    }
    // Network file: edit a downloaded copy; Save uploads it back
    final local = await localPathFor(context, path);
    if (local == null || !context.mounted) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => TextEditorScreen(filePath: local)));
  }

  /// Swipe order for the next image opened from a list that isn't one folder
  /// (Home's Recents: newest first). Used once by the built-in viewer; kept
  /// here so it survives the "Open with" chooser in between.
  List<String>? _nextImageSiblings;
  void setNextImageSiblings(List<String>? paths) => _nextImageSiblings = paths;

  Future<void> openFileNatively(BuildContext context, String path) async {
    // A folder on this phone (Termux): the image viewer and text editor read
    // it in place, other apps get it directly. The archive, document,
    // database viewers and the APK installer need a file of their own: a
    // temporary copy, as for a network file
    if (OnPhoneFiles.handles(path) && !shouldOpenExternally(path)) {
      final ext = p.extension(path).toLowerCase();
      const ownFile = ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.epub', '.odt', '.db', '.sqlite', '.sqlite3', '.db3'];
      if (FileUtils.isArchive(path) || ownFile.contains(ext) || ApkInstallerService.isApk(path)) {
        final local = await localPathFor(context, path);
        if (local == null || !context.mounted) return;
        await openFileNatively(context, local);
        return;
      }
    }
    if (shouldOpenExternally(path)) {
      await OpenWithService.open(context, path);
      return;
    }
    final mimeType = lookupMimeType(path) ?? '';
    final ext = p.extension(path).toLowerCase();
    const docExts = ['.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.epub', '.odt'];

    if (FileUtils.isArchive(path)) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ArchiveViewerScreen(archivePath: path),
        ),
      );
      return;
    }

    if (mimeType.startsWith('image/')) {
      // Swipe through the list it was opened from (if any), else its folder
      final siblings = _nextImageSiblings;
      _nextImageSiblings = null;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ImageViewerScreen(
            imagePath: path,
            siblingPaths: siblings != null && siblings.contains(path) ? siblings : null,
          ),
        ),
      );
    } else if (mimeType.startsWith('video/') || mimeType.startsWith('audio/')) {
      // No built-in audio / video player: pick an app
      await OpenWithService.open(context, path);
    } else if (_isOpenableAsText(path)) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => TextEditorScreen(filePath: path)));
    } else if (const ['.db', '.sqlite', '.sqlite3', '.db3'].contains(ext)) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => DatabaseReaderScreen(filePath: path)));
    } else if (docExts.contains(ext)) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => DocumentViewerScreen(filePath: path)));
    } else if (ApkInstallerService.isApk(path)) {
      await ApkInstallerService.installApk(context, path);
    } else {
      // Unrecognized file type (e.g. .jar): let the user pick an app instead of
      // showing binary data in the text editor
      await OpenWithService.open(context, path);
    }
  }

  /// Open with for network file [path]: a Google Docs file gets its own
  /// chooser (apps for its page, or Export), nothing downloaded first. False:
  /// not one, use the usual Open with.
  /// Not [ask] (a tap): the app remembered for its type, else its page's own app.
  Future<bool> openGoogleDocWith(BuildContext context, String path, {bool ask = true}) async {
    final exportName = _exportNameOf(path);
    if (exportName == null) return false;
    final String? url;
    try {
      url = await _remote(path, (c, rp) => (c as GoogleDriveClient).webUrl(rp));
    } catch (e) {
      _notifyRemote(_errorText(e));
      return true;
    }
    if (url == null || !context.mounted) return url != null;
    await OpenWithService.openGoogleDoc(context, path, url, exportName, ask: ask);
    return true;
  }

  Future<void> openFile(BuildContext context, String path, {bool showOpenWithPopup = true, bool forceOpenWith = false}) async {
    if (OnPhoneFiles.handles(path)) {
      // A folder on this phone (Termux): opened in place below, no copy (the
      // type of a file without an extension is read first)
      await OnPhoneFiles.sniff(path);
      if (!context.mounted) return;
    } else if (RemotePaths.isRemote(path)) {
      // A Google Docs file: its page, in the Google Docs / Sheets / Slides app
      // (or the browser). Open with downloads it as .docx / .xlsx / .pptx
      if (!forceOpenWith && await openGoogleDocWith(context, path, ask: false)) return;
      if (!context.mounted) return;
      // The chooser would come up: first, the file is downloaded once an app
      // is picked (as for a local file below)
      if (!forceOpenWith) {
        final action = hasNativeViewer(path) ? PreferencesService.getDefaultOpenAction(p.extension(path).toLowerCase()) : null;
        // (A type with no built-in viewer always ends in the chooser; one
        // without an extension is told by its content, after the download)
        final chooser = shouldOpenExternally(path) ||
            (p.extension(path).isNotEmpty && !hasNativeViewer(path)) ||
            (action != 'native' &&
                action != 'external' &&
                showOpenWithPopup &&
                !_skipOpenWithDialog &&
                hasNativeViewer(path));
        if (chooser) {
          await OpenWithService.open(context, path);
          return;
        }
      }
      // Network file: download a copy to the cache, then open that like a local file
      final local = await localPathFor(context, path);
      if (local == null || !context.mounted) return;
      await openFile(context, local, showOpenWithPopup: showOpenWithPopup, forceOpenWith: forceOpenWith);
      return;
    }
    _highlightedPaths.clear();
    _highlightedPaths.add(path);
    notifyListeners();
    Timer(const Duration(milliseconds: 2000), () {
      if (_highlightedPaths.remove(path)) {
        notifyListeners();
      }
    });

    final ext = p.extension(path).toLowerCase();
    
    String targetPath = path;
    if (isRestrictedPath(path) && !FileUtils.isTextOrCode(path)) {
      try {
        final tempDir = Directory('/storage/emulated/0/.nfile_temp');
        if (!tempDir.existsSync()) {
          tempDir.createSync(recursive: true);
        }
        final tempPath = p.join(tempDir.path, 'temp_restricted_${DateTime.now().millisecondsSinceEpoch}_${p.basename(path)}');
        await RootShizukuService.copyItem(path, tempPath, useRoot: activeTab.useRootMode);
        if (File(tempPath).existsSync()) {
          targetPath = tempPath;
        }
      } catch (e) {
        debugPrint('Error creating temporary copy for restricted file: $e');
      }
    }

    if (forceOpenWith) {
      await _openExternally(targetPath);
      return;
    }

    // Built-in viewer for this file type turned off: go straight to "Open with"
    if (shouldOpenExternally(targetPath)) {
      if (context.mounted) await OpenWithService.open(context, targetPath);
      return;
    }

    // Universal default action check
    if (hasNativeViewer(targetPath)) {
      final defaultAction = PreferencesService.getDefaultOpenAction(ext);
      if (defaultAction == 'native') {
        await openFileNatively(context, targetPath);
        return;
      } else if (defaultAction == 'external') {
        await _openExternally(targetPath);
        return;
      }
    }

    // "Always Show Open With Dialog": File Manager's chooser (built-in viewer + apps,
    // Just once / Always); a remembered Always choice opens directly
    if (showOpenWithPopup && !_skipOpenWithDialog && hasNativeViewer(targetPath)) {
      if (context.mounted) await OpenWithService.open(context, targetPath);
      return;
    }

    await openFileNatively(context, targetPath);
  }

  // ─── Network storage (SMB / FTP / SFTP / WebDAV) in the folder view ───────
  //
  // Remote folders use virtual paths (see RemotePaths). Every operation below is
  // the remote counterpart of a local one and is called from it when a path is remote.

  final Map<String, ({DateTime at, Future<RemoteSpace?> space})> _remoteSpaceCache = {};

  /// Used / total space of a connection's start folder, for Home's Remote Storage
  /// cards. Cached for 5 minutes; null when unknown (FTP, the SMB share list,
  /// server unreachable). Never waits longer than 20 s. A failure (offline) is
  /// not kept, so the next build / pull-to-refresh asks again.
  Future<RemoteSpace?> remoteSpace(NetworkConnectionModel conn) {
    final cached = _remoteSpaceCache[conn.id];
    if (cached != null && DateTime.now().difference(cached.at) < const Duration(minutes: 5)) {
      return cached.space;
    }
    late final Future<RemoteSpace?> future;
    // conn.rootPath as saved (WebDAV may need its trailing '/'); a SAF folder's is a URI
    future = RemoteSessions.run(conn, (c) => c.getSpace(conn.type == 'saf' ? '/' : conn.rootPath))
        .timeout(const Duration(seconds: 20))
        .then<RemoteSpace?>((v) => v, onError: (_) {
      if (identical(_remoteSpaceCache[conn.id]?.space, future)) _remoteSpaceCache.remove(conn.id);
      return null;
    });
    _remoteSpaceCache[conn.id] = (at: DateTime.now(), space: future);
    return future;
  }

  /// Home pull-to-refresh: asks every Remote Storage card's server again.
  Future<void> refreshRemoteSpaces() async {
    _remoteSpaceCache.clear();
    notifyListeners();
    await Future.wait(NetworkConnectionsService.getConnections().where((c) => c.isRemoteStorage).map(remoteSpace));
  }

  // ─── SAF folders, listed with the local storage ───────────────────────────

  List<StorageVolume> _folderVolumes = [];

  /// Folders picked with Android's folder picker, after [storageVolumes].
  List<StorageVolume> get folderVolumes => _folderVolumes;

  /// A picked folder that is a whole drive (e.g. the SD card's top level):
  /// the drive's own entry stands for it (not highlighted, no Home card).
  bool isDriveFolder(StorageVolume v) => _storageVolumes.any((s) => s.path == v.path);

  /// The real folder of a SAF folder on the phone's own storage (internal,
  /// SD card, USB drive): browsed as a normal local folder (all-files access
  /// covers it). null for other apps' storage, which only SAF can reach.
  Future<String?> safLocalPath(String treeUri) async {
    try {
      final uri = Uri.parse(treeUri);
      if (uri.authority != 'com.android.externalstorage.documents') return null;
      // Without all-files access a listing hides other apps' files: keep SAF
      if (!await Permission.manageExternalStorage.isGranted) return null;
      final seg = uri.pathSegments;
      if (seg.length < 2 || seg[0] != 'tree') return null;
      final docId = seg[1];
      final colon = docId.indexOf(':');
      if (colon < 0) return null;
      final volume = docId.substring(0, colon);
      final rel = docId.substring(colon + 1);
      final String base;
      if (volume == 'primary') {
        base = p.join('/storage/emulated/0', rel);
      } else if (volume == 'home') {
        base = p.join('/storage/emulated/0/Documents', rel);
      } else {
        // SD card / USB drive by its id: where it's mounted (a USB drive may be
        // only under /mnt/media_rw)
        final mount = _storageVolumes.where((v) => !v.isInternal && p.basename(v.path) == volume).firstOrNull?.path;
        base = p.join(mount ?? p.join('/storage', volume), rel);
      }
      final path = p.normalize(base);
      // Android/data, Android/obb: only SAF (or root) can open them
      if (isRestrictedPath(path)) return null;
      final dir = Directory(path);
      if (!await dir.exists()) return null;
      // Readable as files (not e.g. Android/data, which only SAF can open)
      await dir.list().take(1).drain<void>();
      return path;
    } catch (_) {
      return null;
    }
  }

  /// Runs one after another, so each sees the list the previous one left and
  /// a caller awaiting one gets a list that includes its change.
  Future<void> _folderVolumesChain = Future.value();

  /// Re-reads the SAF folders now (after one was added or removed), so a list
  /// opened right after shows the change.
  Future<void> refreshFolderVolumes() => _refreshFolderVolumes();

  /// Folders picked through File Manager's own "NFile Storage" (an earlier
  /// version's; gone): they can't be opened any more, so they're removed.
  Future<void> _dropOwnProviderBookmarks() async {
    try {
      await NetworkConnectionsService.init();
      final dead = NetworkConnectionsService.getConnections()
          .where((c) => c.type == 'saf' && c.rootPath.startsWith('content://dev.aesophor.filemanager.documents/'))
          .toList();
      if (dead.isEmpty) return;
      for (final c in dead) {
        await NetworkConnectionsService.deleteConnection(c.id);
        await dropRemoteCacheFor(c.id);
      }
      await _refreshFolderVolumes();
    } catch (_) {}
  }

  Future<void> _refreshFolderVolumes() {
    final run = _folderVolumesChain.then((_) => _refreshFolderVolumesNow()).catchError((_) {});
    _folderVolumesChain = run;
    return run;
  }

  Future<void> _refreshFolderVolumesNow() async {
    // (A cloud app's SAF folder is listed with the servers, not here)
    // App names for every picked folder's title (a cloud app's too), first
    for (final c in NetworkConnectionsService.getConnections().where((c) => c.type == 'saf')) {
      await _providerLabel(c.rootPath);
    }
    final conns = NetworkConnectionsService.getConnections().where((c) => c.onPhone).toList();
    final list = <StorageVolume>[];
    for (final c in conns) {
      final local = await safLocalPath(c.rootPath);
      list.add(StorageVolume(name: c.shortName, path: local ?? RemotePaths.rootFor(c), isInternal: false, safConn: c));
    }
    final before = _folderVolumes;
    _folderVolumes = list;
    await _refreshFolderSpace();
    // A removed folder that was a tab's root (as a local folder): that tab's
    // drive becomes its root, as loadDirectory would pick
    String? driveRootOf(String path) {
      StorageVolume? owner;
      for (final s in _storageVolumes) {
        if ((path == s.path || path.startsWith('${s.path}/')) && (owner == null || s.path.length > owner.path.length)) owner = s;
      }
      return owner?.path;
    }
    for (final v in before) {
      if (RemotePaths.isRemote(v.path) || list.any((n) => n.path == v.path)) continue;
      // Still a root for another reason (a drive)
      if (_storageVolumes.any((s) => s.path == v.path)) continue;
      for (final t in _tabs) {
        if (t.rootPath == v.path) t.rootPath = driveRootOf(t.currentPath) ?? t.rootPath;
      }
      if (_rootPathValue == v.path) {
        final active = _activeTabIndex >= 0 && _activeTabIndex < _tabs.length ? _tabs[_activeTabIndex] : null;
        final root = active?.rootPath ?? driveRootOf(currentPath);
        if (root != null) _rootPath = root;
      }
    }
    notifyListeners();
  }

  /// Looks up the app name of a picked folder's provider for its title
  /// (NetworkConnectionModel.appLabels).
  Future<String?> _providerLabel(String treeUri) async {
    final authority = NetworkConnectionModel.safAuthority(treeUri);
    if (authority.isEmpty) return null;
    final labels = NetworkConnectionModel.appLabels;
    // (Only names found are kept: an app not found yet, e.g. being updated,
    // is asked again at the next refresh)
    if (labels[authority] != null) return labels[authority];
    String? label;
    try {
      label = await const MethodChannel('dev.aesophor.filemanager/saf').invokeMethod<String>('providerLabel', {'authority': authority});
    } catch (_) {}
    return labels[authority] = (label == null || label.trim().isEmpty) ? null : label;
  }

  /// The drive a picked folder's files are on: its own path's drive; for one
  /// reached through Android, the drive its address names (a phone-storage
  /// folder: "primary:…" internal, "F929-FA97:…" that card), else (another
  /// app's storage, e.g. Termux) the internal storage. Null if unknown.
  StorageVolume? driveOf(StorageVolume v) {
    if (!RemotePaths.isRemote(v.path)) {
      StorageVolume? best;
      for (final s in _storageVolumes) {
        if ((v.path == s.path || v.path.startsWith('${s.path}/')) && (best == null || s.path.length > best.path.length)) best = s;
      }
      return best;
    }
    final real = v.safConn?.hostLabel ?? '';
    // A real path on a drive listed by its mount: that drive (longest wins)
    StorageVolume? byPath;
    for (final s in _storageVolumes) {
      if ((real == s.path || real.startsWith('${s.path}/')) && (byPath == null || s.path.length > byPath.path.length)) byPath = s;
    }
    if (byPath != null) return byPath;
    if (real.startsWith('/storage/') && !real.startsWith('/storage/emulated/') && !real.startsWith('/storage/self/')) {
      final id = real.split('/')[2];
      return _storageVolumes.where((s) => !s.isInternal && p.basename(s.path) == id).firstOrNull;
    }
    return _storageVolumes.where((s) => s.isInternal).firstOrNull;
  }

  /// Usage of the storage each local SAF folder is on (one reached through
  /// Android: its drive's, see [driveOf]).
  Future<void> _refreshFolderSpace() async {
    for (final v in _folderVolumes) {
      if (RemotePaths.isRemote(v.path)) {
        final drive = driveOf(v);
        v.totalBytes = drive?.totalBytes ?? 0;
        v.usedBytes = drive?.usedBytes ?? 0;
        continue;
      }
      try {
        final space = await RootShizukuService.getStorageSpace(path: v.path);
        if (space != null) {
          v.totalBytes = space['totalBytes'] ?? 0;
          v.usedBytes = space['usedBytes'] ?? 0;
        }
      } catch (_) {}
    }
  }

  /// Opens a saved connection in the active folder tab (a SAF folder with a
  /// real folder: that folder, browsed locally).
  Future<void> openConnection(NetworkConnectionModel conn) async {
    if (conn.type == 'saf') {
      // Resolved again: its SD card / USB drive may be gone since
      final local = await safLocalPath(conn.rootPath);
      if (local != null) {
        setRootPath(local);
        await loadDirectory(local);
        return;
      }
      // No longer a local folder (SD card / USB drive removed): update the
      // list first, so the load below doesn't redirect to the dead folder
      if (_folderVolumes.any((v) => v.safConn?.id == conn.id && !RemotePaths.isRemote(v.path))) {
        await _refreshFolderVolumes();
      }
    }
    final root = RemotePaths.rootFor(conn);
    _rootPath = root;
    await loadDirectory(root);
  }

  /// A connection was removed: close its session and move tabs showing it home.
  Future<void> _onConnectionsChanged() async {
    // Before the tab loads below: they swap the active tab while loading
    await _refreshFolderVolumes();
    final ids = NetworkConnectionsService.getConnections().map((c) => c.id).toSet();
    final fallback = _storageVolumes.isNotEmpty ? _storageVolumes.first.path : '/storage/emulated/0';
    final affected = <FolderTab>[];
    for (final tab in _tabs) {
      final id = RemotePaths.connId(tab.currentPath);
      if (id != null && !ids.contains(id)) {
        RemoteSessions.close(id);
        affected.add(tab);
      }
    }
    // One at a time: loadDirectoryForTab temporarily switches the active tab.
    for (final tab in affected) {
      final i = _tabs.indexOf(tab);
      if (i < 0) continue;
      if (i == _activeTabIndex) {
        _rootPath = fallback;
        await loadDirectory(fallback, showLoading: false);
      } else {
        await loadDirectoryForTab(i, fallback, showLoading: false);
      }
    }
  }

  /// One-line messages about network operations (failures, results) for the UI.
  final ValueNotifier<String?> remoteMessage = ValueNotifier<String?>(null);

  void _notifyRemote(String msg) {
    remoteMessage.value = null;
    remoteMessage.value = msg;
  }

  static String _errorText(Object e) {
    // Native errors (SAF): their message, not "PlatformException(CODE, ...)"
    if (e is PlatformException) return e.message ?? e.code;
    final s = e.toString();
    return s.startsWith('Exception: ') ? s.substring(11) : s;
  }

  NetworkConnectionModel _remoteConn(String path) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null) throw Exception('This network connection no longer exists');
    return conn;
  }

  Future<T> _remote<T>(
    String path,
    Future<T> Function(RemoteClient client, String remotePath) op, {
    bool retry = false,
    RemoteLane lane = RemoteLane.main,
    Future<void>? abort, // Cancel of the transfer this call is part of
  }) {
    final conn = _remoteConn(path);
    return RemoteSessions.run(conn, (c) => op(c, RemotePaths.remotePath(path)), retry: retry, lane: lane, abort: abort);
  }

  /// Uploads [local] to network file [dest]. [track]: listed on its own in the
  /// operations list (an edited copy sent back; a copy / move lists its items).
  /// Uploads [local] as the new file [dest] through a hidden part name, renamed
  /// once complete: a cancelled or failed upload leaves no truncated file
  /// under the real name.
  Future<void> _uploadNew(String local, String dest, {void Function(double)? onProgress, Future<void>? abort}) async {
    // Google Drive keeps a file only once all of it arrived; SAF storage may
    // not rename (and types a file by its first name): straight to [dest],
    // removed again if it fails (a new name: nothing older is lost)
    final type = RemotePaths.connectionFor(dest)?.type;
    final direct = type == 'GDrive' || type == 'saf';
    final target = direct ? dest : p.join(p.dirname(dest), p.basename(_partFile(dest).path));
    var aborted = false;
    abort?.then((_) => aborted = true, onError: (_) => aborted = true);
    var sent = 0.0;
    var uploaded = false;
    try {
      await _upload(local, target, onProgress: (f) {
        sent = f;
        onProgress?.call(f);
      }, abort: abort);
      uploaded = true;
      if (!direct) await _remote(dest, (c, rp) => c.rename(RemotePaths.remotePath(target), rp), abort: abort);
    } catch (_) {
      // Hidden files or renames not allowed there (drop boxes, some servers):
      // straight to [dest] (a new name), once
      if (!direct && !aborted && (uploaded || sent == 0)) {
        unawaited(_remote(target, (c, rp) => c.delete(rp, false)).then((_) {}, onError: (_) {}));
        try {
          await _upload(local, dest, onProgress: onProgress, abort: abort);
          return;
        } catch (_) {
          unawaited(_remote(dest, (c, rp) => c.delete(rp, false)).then((_) {}, onError: (_) {}));
          rethrow;
        }
      }
      // Not waited for (after Cancel the session may be on its way out); once
      // more later, in case the cancelled upload was still writing it
      Future<void> remove() => _remote(target, (c, rp) => c.delete(rp, false)).then((_) {}, onError: (_) {});
      unawaited(remove());
      // (Not [dest] itself: a retry may have taken that name by then)
      if (!direct) unawaited(Future.delayed(const Duration(seconds: 30), remove));
      rethrow;
    }
  }

  Future<void> _upload(String local, String dest,
      {void Function(double)? onProgress, bool track = false, Future<void>? abort}) async {
    final entry = track
        ? OperationsTracker.instance.add(
            kind: OperationKind.upload,
            name: p.basename(dest),
            destination: displayLocation(p.dirname(dest)),
            storages: () => {storageKeyFor(dest)},
          )
        : null;
    try {
      await _remote(dest, (c, rp) {
        entry?.started.value = true; // the connection is free: it starts now
        return c.uploadFile(local, rp, (f) {
          entry?.progress.value = f.clamp(0.0, 1.0).toDouble();
          onProgress?.call(f);
        });
      }, lane: RemoteLane.upload, abort: abort); // browsing the server isn't held up meanwhile
    } finally {
      OperationsTracker.instance.remove(entry);
    }
  }

  /// Folder flag and size of every remote item listed so far (the clipboard can
  /// hold items from a folder that is no longer shown).
  final Map<String, ({bool isDir, int size, DateTime? modified})> _remoteInfo = {};

  /// Items of a network folder (virtual path), for the address bar's suggestions.
  Future<List<FileItemModel>> listRemoteFolder(String path) => _listRemote(path);

  Future<List<FileItemModel>> _listRemote(String path, {Future<void>? abort}) async {
    final items = await _remote(path, (c, rp) => c.listDirectory(rp), retry: true, abort: abort);
    final list = items
        // Server-supplied names end up in local paths (downloads): drop '..',
        // names with '/' etc. so a hostile server can't write outside the target
        .where((e) => isSafeRemoteName(e.name))
        .map((e) => FileItemModel.fromCustom(
              path: p.join(path, e.name),
              isDirectory: e.isDirectory,
              size: e.size,
              modified: e.modified,
              mode: e.mode,
            ))
        .toList();
    for (final f in list) {
      _remoteInfo[f.path] = (isDir: f.isDirectory, size: f.size, modified: f.modified);
    }
    return list;
  }

  bool _isKnownRemoteDir(String path) => _remoteInfo[path]?.isDir ?? false;

  int _knownRemoteSize(String path) => _remoteInfo[path]?.size ?? 0;

  Future<void> _loadRemoteDirectory(String path, {required bool showLoading, required int token}) async {
    final tab = activeTab;
    final conn = RemotePaths.connectionFor(path);
    if (conn == null) {
      // The connection was removed: go back to internal storage.
      final fallback = _storageVolumes.isNotEmpty ? _storageVolumes.first.path : '/storage/emulated/0';
      _rootPath = fallback;
      await loadDirectory(fallback, showLoading: showLoading);
      return;
    }

    // Back stops at the connection's start folder (or the server root when the
    // user went above it, e.g. by typing an address).
    bool within(String root) => path == root || path.startsWith('$root/');
    if (!RemotePaths.isRemote(_rootPath) || !within(_rootPath)) {
      final root = RemotePaths.rootFor(conn);
      _rootPath = within(root) ? root : RemotePaths.make(conn.id, '/');
    }

    tab.isRestrictedMode = false;
    tab.needsPermission = false;
    tab.useRootMode = false;
    tab.useShizukuMode = false;
    tab.loadError = null;
    // Entering another folder: drop the old list right away so the spinner shows
    // instead of the previous (e.g. local) files while the server answers.
    // (Home's storage cards set currentPath before loading, so also check
    // whether the shown files belong to this folder.)
    final showsOtherFolder = tab.currentPath != path ||
        (tab.currentFiles.isNotEmpty && p.dirname(tab.currentFiles.first.path) != path);
    if (showsOtherFolder) {
      tab.currentPath = path;
      tab.currentFiles = [];
      tab.isLoading = true;
      notifyListeners();
    } else if (showLoading) {
      tab.isLoading = true;
      notifyListeners();
    }

    try {
      final items = await _listRemote(path);
      _sweepStaleRemoteParts(items);
      // The user opened something else meanwhile: drop this result
      if (tab.loadToken != token) return;
      final folders = <FileItemModel>[];
      final files = <FileItemModel>[];
      for (final item in items) {
        if (!_showHiddenFiles && item.isHidden) continue;
        (item.isDirectory ? folders : files).add(item);
      }
      final filteredFiles =
          _filterType == FileFilterType.all ? files : files.where((e) => _matchesFilter(e.path)).toList();
      final filteredFolders =
          (_filterType != FileFilterType.all && _hideFoldersInFilter) ? <FileItemModel>[] : folders;
      _sortList(filteredFolders, path);
      _sortList(filteredFiles, path);
      tab.currentPath = path;
      tab.currentFiles = [...filteredFolders, ...filteredFiles];
      _remoteInfo[path] = (isDir: true, size: 0, modified: null);
      unawaited(_scanRemoteCache(path, items));
    } catch (e) {
      if (tab.loadToken != token) return;
      debugPrint('Error loading remote directory: $e');
      tab.currentPath = path;
      tab.currentFiles = [];
      tab.loadError = _errorText(e);
    }
    tab.isLoading = false;
    _persistTabs();
    notifyListeners();
  }

  Future<void> _deleteRemotePaths(Iterable<String> paths) async {
    final failed = <String>[];
    for (final path in paths.toList()) {
      final isDir = _isKnownRemoteDir(path);
      try {
        await _remote(path, (c, rp) => c.delete(rp, isDir));
      } catch (e) {
        failed.add('${p.basename(path)}: ${_errorText(e)}');
      }
    }
    if (failed.isNotEmpty) _notifyRemote('Delete failed — ${failed.join('; ')}');
  }

  /// Unique name in a folder: "name (1).ext", or "name (copy).ext" for a copy into
  /// the same folder (same scheme as local paste). [existing] holds lower-cased
  /// names: SMB shares and Android shared storage ignore letter case.
  /// [exact]: [existing] holds the names as spelled (a folder that tells
  /// "README" from "readme"); else lower-cased.
  String _uniqueName(Set<String> existing, String name, bool isDir, {bool asCopy = false, bool exact = false}) {
    bool taken(String n) => existing.contains(exact ? n : n.toLowerCase());
    final ext = isDir ? '' : p.extension(name);
    final base = isDir ? name : p.basenameWithoutExtension(name);
    if (asCopy) {
      final copy = '$base (copy)$ext';
      if (!taken(copy)) return copy;
      for (var i = 1;; i++) {
        final c = '$base (copy) ($i)$ext';
        if (!taken(c)) return c;
      }
    }
    if (!taken(name)) return name;
    for (var i = 1;; i++) {
      final c = '$base ($i)$ext';
      if (!taken(c)) return c;
    }
  }

  /// Puts network file [copy] in place of [target] (same folder): [target]
  /// is deleted, [copy] renamed to its name.
  Future<void> _replaceOnServer(String copy, String target, {Future<void>? abort}) async {
    if (RemotePaths.connectionFor(target)?.type == 'saf') {
      // A picked folder: written over in place (its app may not rename, and
      // delete first would then lose the old file with the new one stuck
      // under the copy's name)
      try {
        await _remote(target, (c, rp) => (c as SafRemoteClient).overwrite(RemotePaths.remotePath(copy), rp), abort: abort);
      } catch (e) {
        if (e is RemoteCancelledException) rethrow;
        // Says where the full new version is (the old file may be cut short)
        throw Exception('"${p.basename(target)}" couldn\'t be replaced (${_errorText(e)}); '
            'the new version is "${p.basename(copy)}" beside it');
      }
      final bases = await _bases();
      _replacedOnServer([for (final e in bases.entries) if (e.value.remotePath == target) e.key], bases);
      return;
    }
    await _remote(target, (c, rp) => c.delete(rp, false), abort: abort);
    // (Also marks a local cache file of the old [target] as replaced)
    await _renameOnServer(copy, target, abort: abort);
  }

  /// Paths for a folder's items on phone storage: refused characters replaced,
  /// and names that then clash ("a:b" and "a_b") numbered like a paste.
  Future<Map<String, String>> _destRels(String src, List<_TransferItem> items,
      {required bool toPhone, bool exact = false, Future<void>? abort}) async {
    // Google Docs files' export names, looked up first (naming below is sync)
    final exported = <String, String>{};
    for (final i in items) {
      if (i.isDir) continue;
      final n = await _exportNameChecked(p.join(src, i.rel), abort: abort);
      if (n != null) exported[i.rel] = n;
    }
    final out = <String, String>{};
    final taken = <String, Set<String>>{}; // destination folder → lower-cased names
    final isDir = {for (final i in items) i.rel: i.isDir};
    String safe(String rel) {
      final known = out[rel];
      if (known != null) return known;
      final parent = p.dirname(rel);
      final safeParent = parent == '.' ? '' : safe(parent);
      final names = taken.putIfAbsent(safeParent, () => {});
      var wanted = p.basename(rel);
      // (A Google Docs file: its export, "Notes.gdoc" → "Notes.docx")
      if (!(isDir[rel] ?? true)) wanted = exported[rel] ?? wanted;
      if (toPhone) wanted = FileUtils.storageSafeName(wanted);
      final name = _uniqueName(names, wanted, isDir[rel] ?? true, exact: exact);
      names.add(exact ? name : name.toLowerCase());
      return out[rel] = safeParent.isEmpty ? name : p.join(safeParent, name);
    }

    for (final i in items) {
      if (i.rel.isNotEmpty) safe(i.rel);
    }
    return out;
  }

  /// Lower-cased names in [dir]. Throws when the folder can't be read, so nothing
  /// is overwritten because a listing silently came back empty.
  Future<Set<String>> _namesIn(String dir, {Future<void>? abort}) async {
    if (RemotePaths.isRemote(dir)) {
      return (await _listRemote(dir, abort: abort)).map((e) => e.name.toLowerCase()).toSet();
    }
    return Directory(dir).listSync().map((e) => p.basename(e.path).toLowerCase()).toSet();
  }

  Future<String?> _createRemoteEntry(String name, {required bool isDir}) async {
    final dir = currentPath;
    try {
      final finalName = _uniqueName(await _namesIn(dir), name, isDir);
      final target = p.join(dir, finalName);
      if (isDir) {
        await _remote(target, (c, rp) => c.createDirectory(rp));
      } else {
        final tmp = File(p.join((await getTemporaryDirectory()).path, 'empty_${DateTime.now().microsecondsSinceEpoch}'));
        await tmp.writeAsBytes(const []);
        try {
          await _remote(target, (c, rp) => c.uploadFile(tmp.path, rp, (_) {}));
        } finally {
          try {
            await tmp.delete();
          } catch (_) {}
        }
      }
      await loadDirectory(dir, showLoading: false);
      return finalName;
    } catch (e) {
      _notifyRemote('Could not create "$name": ${_errorText(e)}');
      return null;
    }
  }

  Future<void> _renameRemote(String oldPath, String newName) async {
    final newPath = p.join(p.dirname(oldPath), newName);
    try {
      await _renameOnServer(oldPath, newPath);
    } catch (e) {
      _notifyRemote('Rename failed: ${_errorText(e)}');
    }
    await loadDirectory(currentPath, showLoading: false);
  }

  /// Downloads a remotePath file to the app cache and returns the local copy
  /// (local paths are returned as-is). Shows the progress dialog while downloading.
  Future<String?> localPathFor(BuildContext context, String path) async {
    if (!RemotePaths.isRemote(path)) return path;
    final since = _restoreGen; // (a settings restore may move its connection meanwhile)
    final NetworkConnectionModel conn;
    try {
      conn = _remoteConn(path);
    } catch (e) {
      _notifyRemote(_errorText(e));
      return null;
    }
    final cacheRoot = await _remoteCacheRoot();
    var local = await _copyFor(cacheRoot.path, conn.id, path);
    await Directory(p.dirname(local)).create(recursive: true);

    // Edited copy not uploaded yet: upload it first, never download over it
    if (await _isEditedCopy(local)) {
      final uploaded = await _uploadEdit(local);
      if (!uploaded) {
        // Offline: open the edited copy; retried later (its record says it's
        // a network file's copy: Save uploads, apps get the writable URI)
        return local;
      }
      final now = (await _bases())[local]?.remotePath;
      if (now == path && File(local).existsSync()) {
        return local; // now the server's version
      }
      // Moved elsewhere on Google Drive (the edit followed it there)
      if (now != null && !p.basename(now).contains('(edited on phone')) {
        _notifyRemote('"${p.basename(path)}" was moved to ${RemotePaths.display(now)}; your changes were uploaded there');
        await loadDirectory(currentPath, showLoading: false);
        return null;
      }
      // (Changed on the server too: the edit went up as a copy, and [local]
      // is now that copy's: download beside it)
      local = await _copyFor(cacheRoot.path, conn.id, path);
      await Directory(p.dirname(local)).create(recursive: true);
    }
    final size = _knownRemoteSize(path);
    final modified = _remoteInfo[path]?.modified;
    final known = modified != null && modified.millisecondsSinceEpoch > 0;
    // (A Google Docs export's size never matches the listing: [exportFresh])
    final exportFresh = cacheOnFor(path) && _driveExportCurrent(path, (await _bases())[local], local, size, modified);
    var fresh = exportFresh || (cacheOnFor(path) && _isFreshCopy(File(local), size, modified));
    // Google Drive: renamed (new time, same content): still current
    final listedMd5 = _driveMd5Of(path);
    final rec = (await _bases())[local];
    if (!fresh &&
        known &&
        listedMd5 != null &&
        rec != null &&
        rec.remotePath == path &&
        !rec.superseded &&
        rec.localSize == size &&
        _unedited(local, rec) &&
        cacheOnFor(path) &&
        await _sameContent(local, rec, listedMd5) &&
        identical(_cacheBaseMap?[local], rec) && // (changed meanwhile: edited)
        _unedited(local, rec)) {
      try {
        File(local).setLastModifiedSync(modified);
        (await _bases())[local] =
            rec.rebased(modifiedMs: modified.millisecondsSinceEpoch, localMs: _statOf(local)!.ms, md5: listedMd5);
        _saveBases();
        fresh = true;
      } catch (_) {}
    }

    // Renamed or moved in the app since it was downloaded: the copy is still
    // under the old path's name and folder. Viewers and other apps go by its
    // name, so a copy under the new one is made if the name changed (or
    // downloaded there if out of date); the old copy stays (an editor may
    // still have it open)
    final slot = _freeSlot(await _bases(), cacheRoot.path, conn.id, path);
    if (local != slot && (!fresh || p.basename(local) != p.basename(slot)) && !await _isEditedCopy(slot)) {
      final bases = await _bases();
      final rec = bases[local];
      final big = (_statOf(local)?.size ?? 0) > 64 * 1024 * 1024;
      if (big &&
          rec != null &&
          rec.remotePath == path &&
          !rec.superseded &&
          _unedited(local, rec) &&
          !_uploadingEdits.containsKey(local)) {
        // A large file (a disc image, a video): moved under the new name, not
        // copied (instant, no second copy of gigabytes); out of date, it's
        // then downloaded over there. (Another app saving to the old name
        // meanwhile: unlikely for such files)
        try {
          await Directory(p.dirname(slot)).create(recursive: true);
          await File(local).rename(slot);
          bases.remove(local);
          bases[slot] = rec;
          _saveBases();
          local = slot;
        } catch (_) {}
      } else if (fresh) {
        try {
          await Directory(p.dirname(slot)).create(recursive: true);
          final copy = await File(local).copy(slot); // (async: off the UI thread)
          await copy.setLastModified(await File(local).lastModified());
          local = slot;
        } catch (_) {}
      } else {
        local = slot;
        await Directory(p.dirname(slot)).create(recursive: true);
      }
    }

    // After such a conflict the copy holds the "(edited on phone)" file, not this one
    final base = (await _bases())[local];
    final ours = base == null || base.remotePath == path;

    // Cached copy of the same version (size and server time match): no download
    // (Cache off in Settings: always download)
    final cached = File(local);
    if (ours && fresh && (exportFresh ? cached.existsSync() : _isFreshCopy(cached, size, modified))) {
      try {
        cached.setLastAccessedSync(DateTime.now());
      } catch (_) {}
      _markCached(local, path);
      await _recordBase(local, path, size, modified, since: since);
      _trimRemoteCache(cacheRoot, keep: local);
      return local;
    }
    // No record while the download writes the copy: a half-written copy must
    // not look like an edit of the old one (and be uploaded)
    _downloads[local] = path;
    await _forgetBase(local);

    _isOperationCancelled = false;
    final sw = Stopwatch()..start();
    var over = false;
    void report(double frac) {
      // (A cancelled download still reports until its session is closed: the
      // dialog is gone by then, and its progress must stay cleared)
      if (over) return;
      final done = (size * frac).round();
      final secs = sw.elapsedMilliseconds / 1000.0;
      final speed = secs > 0 ? done / secs / (1000 * 1000) : 0.0;
      progressNotifier.value = FileOperationProgress(
        totalFiles: 1,
        currentFileIndex: 1,
        currentFileName: p.basename(path),
        percentage: frac,
        speedMBs: speed,
        eta: speed > 0 ? Duration(seconds: ((size - done) / (speed * 1000 * 1000)).round()) : Duration.zero,
        totalBytes: size > 0 ? size : 1,
        bytesProcessed: done,
      );
    }

    report(0);
    final dialogClosed = context.mounted ? FileOperationProgressDialog.show(context, this) : Future<void>.value();
    final abort = _openAbort = Completer<void>();
    try {
      final folder = p.dirname(local);
      _downloadingDirs.update(folder, (n) => n + 1, ifAbsent: () => 1); // the cache trim leaves it alone
      try {
        await _remote(path, (c, rp) => c.downloadFile(rp, local, report),
            lane: RemoteLane.download, abort: abort.future);
      } finally {
        if ((_downloadingDirs[folder] = _downloadingDirs[folder]! - 1) <= 0) _downloadingDirs.remove(folder);
      }
      if (_isOperationCancelled) {
        _deleteQuietly(local);
        return null;
      }
      try {
        // Server time on the copy: how a later open recognizes the same version
        if (known) cached.setLastModifiedSync(modified);
        cached.setLastAccessedSync(DateTime.now());
      } catch (_) {}
      // (Renamed or moved meanwhile: the copy is the new path's)
      final now = _downloads[local] ?? path;
      _markCached(local, now);
      await _recordBase(local, now, size, modified, since: since);
      _trimRemoteCache(cacheRoot, keep: local);
      return local;
    } catch (e) {
      _deleteQuietly(local);
      if (!_isOperationCancelled) _notifyRemote('Download failed: ${_errorText(e)}');
      return null;
    } finally {
      _downloads.remove(local);
      if (identical(_openAbort, abort)) _openAbort = null;
      over = true;
      progressNotifier.value = null;
      // The progress dialog pops itself (top route) once progress is null; wait
      // until it is really gone so the viewer / chooser opened next isn't popped.
      await dialogClosed.timeout(const Duration(seconds: 2), onTimeout: () {});
    }
  }

  /// Opens [path] in another app via Android's chooser. A cached network file
  /// goes with a writable URI (its edits are uploaded back).
  Future<void> _openExternally(String path) async {
    if ((remotePathOf(path) != null || OnPhoneFiles.handles(path)) && await OpenWithService.openSystem(path)) return;
    await OpenFilex.open(path);
  }

  /// Whether [path] is a local cache file of a network file (not staging),
  /// linked or not.
  bool isRemoteCacheFile(String path) {
    final root = _remoteCacheRootPath;
    return root != null && p.isWithin(root, path) && !p.isWithin(p.join(root, 'stage'), path);
  }

  /// The network file a cached copy came from, or null for ordinary files.
  /// From the copy's record (loaded at startup by [syncEditedRemoteCopies]).
  /// (Being downloaded again: no record meanwhile, still that file's copy)
  String? remotePathOf(String localPath) => _cacheBaseMap?[localPath]?.remotePath ?? _downloads[localPath];

  /// Text editor Save: the file is already saved on the phone; the upload runs
  /// in the background (saves of one file go up in order). A failure is shown
  /// and the edit stays pending: it's retried like any other edited copy.
  void uploadSavedCopy(String localPath) {
    final name = p.basename(remotePathOf(localPath) ?? localPath);
    late final Future<void> next;
    next = (_editorUploads[localPath] ?? Future<void>.value()).then((_) async {
      try {
        await saveBackToRemote(localPath);
      } catch (e) {
        _notifyRemote('Saved on the phone, but uploading "$name" failed (will retry): ${_errorText(e)}');
      }
    }).whenComplete(() {
      if (identical(_editorUploads[localPath], next)) _editorUploads.remove(localPath);
    });
    _editorUploads[localPath] = next;
  }

  final Map<String, Future<void>> _editorUploads = {};

  /// Uploads an edited cached copy back to its network file. Throws on failure
  /// so the caller can report it.
  Future<void> saveBackToRemote(String localPath) async {
    final bases = await _bases();
    // An earlier save of this copy is still uploading (sweep), or a rename on
    // its server is under way (it may move this file): wait, then upload
    for (Future<void>? busy;
        (busy = _uploadingEdits[localPath] ?? _renameOf(bases[localPath]?.remotePath)) != null;) {
      await busy;
    }
    // No record: being downloaded again, or removed from the cache meanwhile.
    // Not uploaded blind (no way to tell if the server's file changed)
    if (bases[localPath] == null) {
      throw Exception('This copy is no longer linked to the network file. Open the file again');
    }
    await _uploadEdit(localPath, throwOnError: true, quiet: true, force: true);
  }

  // ─── Edits to cached copies go back to the server ─────────────────────────
  //
  // A cached copy can be edited by the text editor or by another app (opened
  // with a writable URI). What was downloaded (server size / time, and the
  // copy's own size / time right after) is recorded per copy; a copy that
  // differs from its record has been edited and is uploaded: when the app comes
  // back to the foreground, at startup, and before the file is opened again.
  // Edited copies are never evicted or downloaded over until uploaded.

  Map<String, _CacheBase>? _cacheBaseMap;
  Future<Map<String, _CacheBase>>? _cacheBaseLoad;
  Future<void> _cacheBaseSave = Future.value();
  final Map<String, Future<void>> _uploadingEdits = {}; // copy → its running upload
  final Map<String, ({int size, int ms})?> _editFailures = {}; // edits whose failure was shown

  Future<File> _cacheBaseFile() async =>
      File(p.join((await getApplicationSupportDirectory()).path, 'remote_cache_versions.json'));

  Future<Map<String, _CacheBase>> _bases() {
    final m = _cacheBaseMap;
    if (m != null) return Future.value(m);
    return _cacheBaseLoad ??= () async {
      final map = <String, _CacheBase>{};
      try {
        final f = await _cacheBaseFile();
        if (await f.exists()) {
          final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
          j.forEach((k, v) {
            try {
              map[k] = _CacheBase.fromJson(Map<String, dynamic>.from(v as Map));
            } catch (_) {}
          });
        }
      } catch (_) {}
      await _recoverRestore(map);
      return _cacheBaseMap = map;
    }();
  }

  /// The app was killed during a settings restore ([beginRestore]): edits
  /// whose connection still points where it did before it are uploadable again.
  Future<void> _recoverRestore(Map<String, _CacheBase> map) async {
    try {
      final pending = await _restorePendingFile();
      if (!await pending.exists()) return;
      final j = jsonDecode(await pending.readAsString()) as Map<String, dynamic>;
      final before = Map<String, dynamic>.from(j['before'] as Map);
      final marked = Map<String, dynamic>.from(j['marked'] as Map);
      await NetworkConnectionsService.init();
      if (NetworkConnectionsService.loadFailed) return; // (kept for a later start)
      final now = {for (final c in NetworkConnectionsService.getConnections()) c.id: _targetOf(c)};
      var undone = false;
      marked.forEach((local, wasSuperseded) {
        final b = map[local];
        final id = b == null ? null : RemotePaths.connId(b.remotePath);
        if (b == null || !b.stranded || id == null || now[id] == null || now[id] != before[id]) return;
        map[local] = b._with(stranded: false, superseded: wasSuperseded == true);
        undone = true;
      });
      if (undone) {
        final f = await _cacheBaseFile();
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))), flush: true);
        await tmp.rename(f.path);
      }
      await pending.delete();
    } catch (_) {}
  }

  void _saveBases() {
    _remoteToLocalMap = null; // (every change to the records ends here)
    final m = _cacheBaseMap;
    if (m == null) return;
    final text = jsonEncode(m.map((k, v) => MapEntry(k, v.toJson())));
    _cacheBaseSave = _cacheBaseSave.then((_) async {
      try {
        final f = await _cacheBaseFile();
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(f.path);
      } catch (_) {}
    });
  }

  /// Remembers that [local] now holds the server's version of [remotePath].
  /// [since]: [_restoreGen] when the download started: if a settings restore
  /// moved the connection since, this content is of its old server (stranded).
  Future<void> _recordBase(String local, String remotePath, int size, DateTime? modified, {int? since}) async {
    final bases = await _bases();
    final movedAt = _movedAtGen[RemotePaths.connId(remotePath)];
    // (During a restore: [endRestore] marks the records of connections it moved)
    final id = RemotePaths.connId(remotePath);
    final during = _restoring != null && _restoreMoving.contains(id);
    // (or stranded meanwhile: an upload finishing after its connection changed)
    final stale = during || (since != null && movedAt != null && since <= movedAt) || bases[local]?.stranded == true;
    try {
      final f = File(local);
      final b = _CacheBase(
        remotePath: remotePath,
        size: size,
        modifiedMs: modified?.millisecondsSinceEpoch ?? 0,
        localSize: f.lengthSync(),
        localMs: f.lastModifiedSync().millisecondsSinceEpoch,
        driveId: _driveIdOf(remotePath),
        md5: _driveMd5Of(remotePath),
      );
      if (stale) {
        bases[local] = b._with(stranded: true, superseded: true);
        if (during) _strandedByRestore[local] = b; // (undone if the restore fails)
        if (_cachedRemote.remove(remotePath)) notifyListeners();
      } else {
        bases[local] = b;
        _dropOlderRecords(bases, local, remotePath);
      }
    } catch (_) {
      bases.remove(local);
    }
    _saveBases();
  }

  /// One local cache file in use per network file: [local] is now
  /// [remotePath]'s, so other local cache files of it are superseded (not
  /// looked up, no mark). Their records stay: an editor or another app may
  /// still have one open, and an edit saved to it later is uploaded like any
  /// other (conflict check included). Their files go with the cache trim;
  /// records of files already gone are removed.
  void _dropOlderRecords(Map<String, _CacheBase> bases, String local, String remotePath) {
    for (final e in bases.entries.toList()) {
      final b = e.value;
      if (e.key == local || b.remotePath != remotePath || b.superseded) continue;
      if (!File(e.key).existsSync()) {
        bases.remove(e.key);
      } else {
        bases[e.key] = b.asSuperseded();
      }
    }
  }

  Future<void> _forgetBase(String local) async {
    if ((await _bases()).remove(local) != null) _saveBases();
  }

  /// Whether cached copy [local] was changed after it was downloaded.
  Future<bool> _isEditedCopy(String local) async {
    final b = (await _bases())[local];
    if (b == null) return false;
    try {
      final f = File(local);
      if (!f.existsSync()) return false;
      // (Exact: both are this file's own time, read back after it was set)
      return f.lengthSync() != b.localSize || f.lastModifiedSync().millisecondsSinceEpoch != b.localMs;
    } catch (_) {
      return false;
    }
  }

  /// Last upload error per local cache file with an edit (this run of the app).
  final Map<String, String> _editErrors = {};

  /// Settings › Remote File Cache › Unsent Changes: edits to local cache files
  /// not on the server yet (offline, or their file / folder is gone there).
  Future<List<UnsentEdit>> unsentEdits() async {
    final bases = await _bases();
    final out = <UnsentEdit>[];
    for (final e in bases.entries.toList()) {
      if (!await _isEditedCopy(e.key)) continue;
      DateTime saved;
      try {
        saved = File(e.key).lastModifiedSync();
      } catch (_) {
        continue;
      }
      out.add(UnsentEdit(
          local: e.key,
          remotePath: e.value.remotePath,
          saved: saved,
          error: e.value.stranded ? null : _editErrors[e.key],
          partial: e.value.sending,
          stranded: e.value.stranded));
    }
    out.sort((a, b) => b.saved.compareTo(a.saved));
    return out;
  }

  /// Uploads it now. Throws with the reason if it can't.
  Future<void> retryUnsent(String local) async {
    if (!await _uploadEdit(local, throwOnError: true, quiet: true)) {
      throw Exception('It is being uploaded or was replaced meanwhile. Try again');
    }
  }

  /// Copies the edited file to the Download folder (a free name; its date
  /// kept). Returns the new file's path. The edit stays unsent.
  Future<String> saveUnsentToPhone(String local) async {
    final b = (await _bases())[local];
    // (Names that shared storage refuses: Google Drive allows any)
    // (A Google Docs file's edited export: "Notes.docx", not "Notes.gdoc")
    var name = p.basename(b?.remotePath ?? local);
    final exported = GoogleDriveClient.exportNameFor(name);
    if (exported != null && p.extension(exported) == p.extension(local).toLowerCase()) name = exported;
    name = name.replaceAll(RegExp(r'[\\:*?"<>|]'), '_');
    const dir = '/storage/emulated/0/Download';
    var dest = p.join(dir, name);
    for (var i = 1; File(dest).existsSync() || Directory(dest).existsSync(); i++) {
      dest = p.join(dir, '${p.basenameWithoutExtension(name)} ($i)${p.extension(name)}');
    }
    final src = File(local);
    final copy = await src.copy(dest);
    try {
      await copy.setLastModified(await src.lastModified());
      await copy.setLastAccessed(await src.lastAccessed());
    } catch (_) {}
    return dest;
  }

  /// Throws the edit away: the local cache file and its record go.
  Future<void> discardUnsent(String local) async {
    for (Future<void>? busy; (busy = _uploadingEdits[local]) != null;) {
      await busy;
    }
    final b = (await _bases())[local];
    _deleteQuietly(local);
    await _forgetBase(local);
    _editErrors.remove(local);
    _editFailures.remove(local);
    if (b != null && _cachedRemote.remove(b.remotePath)) notifyListeners();
  }

  /// Uploads edited copies (app back in the foreground, startup). Forgets
  /// records of copies that are gone.
  Future<void> syncEditedRemoteCopies() async {
    final bases = await _bases();
    final gone = bases.keys.where((k) => !File(k).existsSync()).toList();
    if (gone.isNotEmpty) {
      gone.forEach(bases.remove);
      _saveBases();
    }
    var again = false;
    for (final local in bases.keys.toList()) {
      if (!await _isEditedCopy(local)) continue;
      // Still being written (an editor saving in the background): not half of it
      final seen = _statOf(local);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (_statOf(local) != seen) {
        again = true;
        continue;
      }
      await _uploadEdit(local, sweep: true);
    }
    if (again) _sweepEditsLater();
  }

  void _sweepEditsLater() {
    _editSweep?.cancel();
    _editSweep = Timer(const Duration(seconds: 4), () => unawaited(syncEditedRemoteCopies()));
  }

  /// Uploads edited copy [local] to its network file. If the file changed on
  /// the server since it was downloaded, the server's version is kept and the
  /// edit is uploaded next to it as "name (edited on phone).ext". Returns
  /// whether the edit is on the server. [quiet]: no message on success.
  /// [force]: upload even if the copy looks unchanged (the text editor just
  /// wrote it). [sweep]: a failure is reported once per edit, not at every retry.
  Future<bool> _uploadEdit(
    String local, {
    bool throwOnError = false,
    bool quiet = false,
    bool force = false,
    bool sweep = false,
  }) async {
    final bases = await _bases();
    // A rename on its server first (it may move this file: then the edit goes
    // to the new path)
    // (and for a settings restore: it may strand this edit)
    for (Future<void>? r; (r = _renameOf(bases[local]?.remotePath) ?? _restoring?.future) != null;) {
      await r;
    }
    final first = bases[local];
    if (first == null) return false;
    if (first.stranded) {
      const why = 'Its connection was removed or now points elsewhere: save a copy or discard it';
      _editErrors[local] = why;
      if (throwOnError) throw Exception(why);
      return false;
    }
    if (_uploadingEdits.containsKey(local)) return false;
    final done = Completer<void>();
    _uploadingEdits[local] = done.future;
    var remotePath = first.remotePath;
    var name = p.basename(remotePath);
    try {
      if (RemotePaths.connectionFor(remotePath) == null) {
        throw Exception('This network connection no longer exists');
      }
      var folder = p.dirname(remotePath);
      var listed = <FileItemModel>[];
      Future<bool> follow() async {
        final moved = await _followDriveId(local, remotePath);
        if (moved == null) return false;
        // A rename that started before the record moved there didn't wait
        // for this upload: not now (retried by the next sweep)
        if (_renameOf(moved) != null) throw Exception('A rename is under way there; will retry');
        remotePath = moved;
        name = p.basename(moved);
        folder = p.dirname(moved);
        listed = await _listRemote(folder);
        return true;
      }

      try {
        listed = await _listRemote(folder);
      } catch (_) {
        // Its folder is gone: on Google Drive the file may be elsewhere now
        if (!await follow()) rethrow;
      }
      // Not in its folder any more: same (Google Drive)
      if (!listed.any((f) => f.path == remotePath)) await follow();
      // The listing waited for the connection's other transfers: the copy may
      // have been downloaded again or evicted meanwhile
      final b = (await _bases())[local];
      if (b == null || b.remotePath != remotePath || b.stranded) {
        if (throwOnError) throw Exception('"$name" was replaced meanwhile. Save again');
        return false;
      }
      if (!force && !await _isEditedCopy(local)) return true; // nothing left to upload
      final now = listed.where((f) => f.path == remotePath).firstOrNull;
      // (b.sending: an earlier upload of this edit was cut short, so what's
      // there is our own partial file, not a change made on the server)
      final sameOnServer = b.md5 != null && _driveMd5Of(remotePath) == b.md5; // (Drive: only renamed / time changed)
      // A Google Docs / Sheets / Slides file can't take an uploaded file as
      // its content: the edit goes up beside it ("(edited on phone)")
      // (Removed there meanwhile: the edited export goes up as a file of its
      // own, never under the Google Docs file's ".gdoc" name)
      // (A Google Docs file's export: its local cache file has the export's
      // extension; a real file named "x.gdoc" doesn't)
      final exported = _exportNameOf(remotePath);
      final exportName =
          exported != null && p.extension(exported) == p.extension(local).toLowerCase() ? exported : null;
      final docGone = now == null && exportName != null;
      final changed = docGone ||
          now != null &&
          (_driveIsExport(remotePath) ||
          !sameOnServer &&
          (now.isDirectory ||
              (!b.sending &&
                  (now.size != b.size ||
                      (b.modifiedMs > 0 && (now.modified.millisecondsSinceEpoch - b.modifiedMs).abs() >= 2000)))));
      if (!changed) {
        // Same version as downloaded (or deleted there meanwhile): replace it
        final sent = _statOf(local);
        // Google Drive replaces a file only once the whole upload has arrived
        var mark = !b.sending && RemotePaths.connectionFor(remotePath)?.type != 'GDrive';
        await _upload(local, remotePath, track: true, onProgress: (_) {
          // Under way: the server's file is being overwritten from now on
          if (!mark) return;
          mark = false;
          final bases = _cacheBaseMap;
          if (bases == null || !identical(bases[local], b)) return;
          bases[local] = b.asSending();
          _saveBases();
        });
        await _afterUpload(local, remotePath, sent);
        _editFailures.remove(local);
        _editErrors.remove(local);
        if (!quiet) _notifyRemote('Uploaded your changes to "$name"');
        return true;
      }
      // Changed on the server too: keep both
      final taken = listed.map((f) => p.basename(f.path).toLowerCase()).toSet();
      // (A Google Docs file: the edited export, "Notes (edited on phone).docx")
      final sentName = exportName ?? name;
      final stem = p.basenameWithoutExtension(sentName);
      final ext = p.extension(sentName);
      var copyName = '$stem (edited on phone)$ext';
      for (var i = 2; taken.contains(copyName.toLowerCase()); i++) {
        copyName = '$stem (edited on phone $i)$ext';
      }
      final copyPath = p.join(folder, copyName);
      final sent = _statOf(local);
      await _upload(local, copyPath, track: true);
      // The cached copy isn't the original's version any more. It stays, as the
      // copy of that new file: an editor that still has it open saves there
      // (deleted, its next save would be a file nobody uploads). Opening the
      // original downloads over it.
      if (_cachedRemote.remove(remotePath)) notifyListeners();
      await _afterUpload(local, copyPath, sent, mark: false);
      _editFailures.remove(local);
      _editErrors.remove(local);
      _notifyRemote(docGone
          ? '"$name" is no longer on Google Drive. Your changes were saved as "$copyName"'
          : '"$name" also changed on the server. Your changes were saved as "$copyName"');
      return true;
    } catch (e) {
      if (throwOnError) rethrow;
      final edit = _statOf(local);
      if (!sweep || !_editFailures.containsKey(local) || _editFailures[local] != edit) {
        _notifyRemote('Could not upload your changes to "$name" (will retry; see Settings › Remote File Cache › '
            'Unsent Changes): ${_errorText(e)}');
      }
      _editFailures[local] = edit;
      _editErrors[local] = _errorText(e);
      return false;
    } finally {
      _uploadingEdits.remove(local);
      done.complete();
    }
  }

  static ({int size, int ms})? _statOf(String path) {
    try {
      final f = File(path);
      return (size: f.lengthSync(), ms: f.lastModifiedSync().millisecondsSinceEpoch);
    } catch (_) {
      return null;
    }
  }

  /// After [local] was uploaded to [remotePath]: the copy is the server's new
  /// version (server time on it, so it stays a current copy), recorded as such.
  /// [sent]: the copy's size / time when the upload started; if it was saved
  /// again meanwhile, that newer edit stays pending (uploaded next time).
  /// [mark]: false if [local] isn't where [remotePath]'s cached copy lives (the
  /// "(edited on phone)" file of a conflict): no mark in the list.
  Future<void> _afterUpload(String local, String remotePath, ({int size, int ms})? sent, {bool mark = true}) async {
    final folder = p.dirname(remotePath);
    FileItemModel? after;
    try {
      after = (await _listRemote(folder)).where((f) => f.path == remotePath).firstOrNull;
    } catch (_) {}
    final copy = File(local);
    final modified = after?.modified;
    final now = _statOf(local);
    if (sent == null || now == null || now.size != sent.size || now.ms != sent.ms) {
      // Changed during the upload: record what was sent, so it counts as edited
      final bases = await _bases();
      final wasStranded = bases[local]?.stranded == true;
      final b = _CacheBase(
        remotePath: remotePath,
        size: after?.size ?? sent?.size ?? 0,
        modifiedMs: modified?.millisecondsSinceEpoch ?? 0,
        localSize: sent?.size ?? -1,
        localMs: sent?.ms ?? 0,
        driveId: _driveIdOf(remotePath),
        md5: _driveMd5Of(remotePath),
      );
      // (Stranded meanwhile: its connection was removed or now points
      // elsewhere; the rest of this edit must not go there)
      if (wasStranded) {
        bases[local] = b._with(stranded: true, superseded: true);
        if (_cachedRemote.remove(remotePath)) notifyListeners();
      } else {
        bases[local] = b;
        _dropOlderRecords(bases, local, remotePath);
      }
      _saveBases();
      if (currentPath == folder) await loadDirectory(currentPath, showLoading: false);
      return;
    }
    if (modified != null && modified.millisecondsSinceEpoch > 0) {
      try {
        copy.setLastModifiedSync(modified);
      } catch (_) {}
    }
    int size;
    try {
      size = after?.size ?? copy.lengthSync();
    } catch (_) {
      size = 0;
    }
    await _recordBase(local, remotePath, size, modified);
    // (Not when it's stranded: not that network file's current copy any more)
    if (mark && (await _bases())[local]?.stranded != true) _markCached(local, remotePath);
    if (currentPath == folder) await loadDirectory(currentPath, showLoading: false);
  }

  static void _deleteQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// Where the cached copy of network file [path] lives:
  /// remote_cache/<connection id>/<folder key>/<name>. The folder key is the
  /// first 16 hex digits of SHA-1(connection id + folder path), the same in
  /// every app version (String.hashCode isn't guaranteed to be).
  /// [n] > 1: the n-th slot beside it, "<folder key>-<n>" (see [_freeSlot]).
  static String _cachePathFor(String cacheRoot, String connId, String path, {int n = 1}) {
    final folder = RemotePaths.remotePath(p.dirname(path));
    final folderKey = sha1.convert(utf8.encode('$connId\n$folder')).toString().substring(0, 16);
    return p.join(cacheRoot, connId, n > 1 ? '$folderKey-$n' : folderKey, _downloadNameOf(path));
  }

  /// Folder names in a connection's cache folder: a folder key, maybe "-<n>".
  static final _slotFolder = RegExp(r'^[0-9a-f]{16}(-[0-9]+)?$');

  /// Where a new local cache file of [path] goes: its slot, unless that holds
  /// another network file's local cache file (one renamed in the app away
  /// from this name, the "(edited on phone)" file of a conflict) or a
  /// superseded one something may still have open. Then the next free slot
  /// beside it: never written over.
  String _freeSlot(Map<String, _CacheBase> bases, String cacheRoot, String connId, String path) {
    for (var n = 1; n < 100; n++) {
      final slot = _cachePathFor(cacheRoot, connId, path, n: n);
      final b = bases[slot];
      if (b == null || (b.remotePath == path && !b.superseded)) return slot;
    }
    return _cachePathFor(cacheRoot, connId, path);
  }

  // ─── Renamed / moved in the app: cached copies follow ─────────────────────
  //
  // A copy stays where it was downloaded ([_cachePathFor] of the old path): an
  // editor or another app may still have it open and save there. Only its
  // record (and marks) move to the new path; lookups go through [_copyFor].

  /// Records reversed: network file → its copy (rebuilt after any change).
  Map<String, String>? _remoteToLocalMap;

  /// Per connection: a rename on the server and the update of the records
  /// after it. Waiters check it again right after their await, with no await
  /// in between before they act (or two could pass at once).
  final Map<String, Future<void>> _renaming = {};

  /// Network files being downloaded: copy → the file (a rename meanwhile
  /// changes it, and the record written afterwards follows).
  final Map<String, String> _downloads = {};

  /// Where the cached copy of network file [path] is (it may not exist yet).
  Future<String> _copyFor(String cacheRoot, String connId, String path) async =>
      _copyIn(await _bases(), cacheRoot, connId, path);

  String _copyIn(Map<String, _CacheBase> bases, String cacheRoot, String connId, String path) {
    final slot = _cachePathFor(cacheRoot, connId, path);
    final there = bases[slot];
    if (there != null && !there.superseded && there.remotePath == path) return slot;
    // Renamed or moved in the app after it was downloaded
    final map = _remoteToLocalMap ??= {
      for (final e in bases.entries)
        if (!e.value.superseded) e.value.remotePath: e.key
    };
    final moved = map[path];
    if (moved != null && moved != slot && File(moved).existsSync()) return moved;
    return _freeSlot(bases, cacheRoot, connId, path);
  }

  /// The rename under way on the server of network file [path], if any.
  Future<void>? _renameOf(String? path) => path == null ? null : _renaming[RemotePaths.connId(path)];

  /// Renames or moves [from] to [to] on one server; cached copies under [from]
  /// then belong to [to]. Edits being uploaded under [from] finish first, and
  /// none start until the records are updated (or they'd go to the old path).
  Future<void> _renameOnServer(String from, String to, {Future<void>? abort}) async {
    final connId = RemotePaths.connId(from) ?? '';
    final bases = await _bases();
    for (Future<void>? r; (r = _renaming[connId]) != null;) {
      await r;
    }
    final done = Completer<void>();
    _renaming[connId] = done.future;
    try {
      bool under(String r) => r == from || r.startsWith('$from/');
      var aborted = false;
      abort?.then((_) => aborted = true, onError: (_) => aborted = true);
      for (var busy = true; busy;) {
        final uploads = [
          for (final e in bases.entries)
            if (under(e.value.remotePath)) ?_uploadingEdits[e.key]
        ];
        busy = uploads.isNotEmpty;
        await Future.any([Future.wait(uploads), ?abort]);
        if (aborted) throw Exception('Cancelled');
      }
      // Local cache files of what's at [to] now (renamed over, where the
      // server allows it): not [from]'s (a case-only rename)
      bool atTo(String r) => (r == to || r.startsWith('$to/')) && !under(r);
      final replaced = [
        for (final e in bases.entries)
          if (atTo(e.value.remotePath)) e.key
      ];
      try {
        await _remote(from, (c, rp) => c.rename(rp, RemotePaths.remotePath(to)), abort: abort);
      } catch (_) {
        // Cancelled or timed out, the rename may still have gone through
        // on the server: then the copies follow anyway
        if (!await _renamedAnyway(from, to)) rethrow;
      }
      _replacedOnServer(replaced, bases);
      _moveCopies(from, to, bases);
      _takeRenameTime(to, bases);
    } finally {
      _renaming.remove(connId);
      done.complete();
    }
  }

  Future<bool> _renamedAnyway(String from, String to) async {
    try {
      final there = (await _listRemote(p.dirname(to))).any((f) => f.path == to);
      final gone = !(await _listRemote(p.dirname(from))).any((f) => f.path == from);
      return there && gone;
    } catch (_) {
      return false;
    }
  }

  /// Google Docs file [path] ("Notes.gdoc"): the name its download gets
  /// ("Notes.docx"); null for any other file.
  static String? _exportNameOf(String path) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null || conn.type != 'GDrive') return null;
    return GoogleDriveClient.exportNameOf(conn.id, RemotePaths.remotePath(path));
  }

  /// The name network file [path]'s download gets (a Google Docs file: its export's).
  static String _downloadNameOf(String path) => _exportNameOf(path) ?? p.basename(path);

  /// Google Drive: the ID of network file [path] if its connection's client
  /// knows it (it was just listed, downloaded or uploaded); null elsewhere.
  static String? _driveIdOf(String path) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null || conn.type != 'GDrive') return null;
    return GoogleDriveClient.cachedIdOf(conn.id, RemotePaths.remotePath(path));
  }

  /// Google Docs / Sheets / Slides (downloaded as exports): no MD5 and the
  /// listed size isn't the export's, so the size check can't tell. Current
  /// while Drive still lists the size and time recorded at download, same ID.
  static bool _driveIsExport(String path) {
    final conn = RemotePaths.connectionFor(path);
    return conn != null && conn.type == 'GDrive' && GoogleDriveClient.cachedIsExport(conn.id, RemotePaths.remotePath(path));
  }

  /// Google Docs file [path]'s type ("Google Docs"); null for any other file.
  static String? googleTypeOf(String path) =>
      _shownAsExport(path) ? GoogleDriveClient.typeNameFor(p.basename(path)) : null;

  /// (As shown: also when Drive's cache was just emptied, by its name)
  static bool _shownAsExport(String path) {
    final conn = RemotePaths.connectionFor(path);
    return conn != null && conn.type == 'GDrive' && GoogleDriveClient.shownAsExport(conn.id, RemotePaths.remotePath(path));
  }

  /// Where [path] really is on this phone: a local path as is, an item of a
  /// picked folder whose app names files by path (Termux) under that path;
  /// null when unknown.
  static String? _physicalPath(String path) {
    if (!RemotePaths.isRemote(path)) return path;
    if (!RemotePaths.isOnPhone(path)) return null;
    final real = RemotePaths.connectionFor(path)?.safRealPath;
    if (real == null) return null;
    final rel = RemotePaths.remotePath(path);
    return rel == '/' ? real : p.join(real, rel.substring(1));
  }

  /// Like [_exportNameOf], but an item Drive's cache doesn't know (emptied)
  /// is looked up first: a real file named "x.gdoc" keeps its name.
  Future<String?> _exportNameChecked(String path, {Future<void>? abort}) async {
    final name = _exportNameOf(path);
    if (name == null) return null;
    final conn = RemotePaths.connectionFor(path)!;
    if (GoogleDriveClient.cachedIdOf(conn.id, RemotePaths.remotePath(path)) != null) return name;
    final url = await _remote(path, (c, rp) => (c as GoogleDriveClient).webUrl(rp), abort: abort);
    return url != null ? name : null;
  }

  /// [size] of file [path] as shown: "—" for a Google Docs file Drive gives
  /// no size for (0 would look like an empty file).
  static String sizeText(String path, int size, int decimals) =>
      size == 0 && _shownAsExport(path) ? '—' : FileUtils.formatBytes(size, decimals);

  static bool _driveExportCurrent(String path, _CacheBase? b, String local, int size, DateTime? modified) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null || conn.type != 'GDrive' || b == null || modified == null) return false;
    if (!GoogleDriveClient.cachedIsExport(conn.id, RemotePaths.remotePath(path))) return false;
    final id = _driveIdOf(path);
    return id != null &&
        b.driveId == id &&
        b.remotePath == path &&
        !b.superseded &&
        b.size == size &&
        (b.modifiedMs - modified.millisecondsSinceEpoch).abs() < 2000 &&
        File(local).existsSync() &&
        _unedited(local, b);
  }

  /// Google Drive: the MD5 of network file [path]'s content from its last
  /// listing; null elsewhere.
  static String? _driveMd5Of(String path) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null || conn.type != 'GDrive') return null;
    return GoogleDriveClient.cachedMd5Of(conn.id, RemotePaths.remotePath(path));
  }

  /// Whether unedited local cache file [local] (record [b]) holds the content
  /// whose MD5 is [md5]: from the record (no reading), or, for a record without
  /// one (older versions), by reading the file if it's small.
  /// [memo]: MD5s already computed (one listing's scan hashes a file once).
  Future<bool> _sameContent(String local, _CacheBase b, String md5, [Map<String, String?>? memo]) async {
    if (b.md5 != null) return b.md5 == md5;
    if (b.localSize > 64 * 1024 * 1024) return false; // (a large file: downloaded again instead)
    if (memo != null && memo.containsKey(local)) return memo[local] == md5;
    final h = await _md5Of(local);
    memo?[local] = h;
    return h == md5;
  }

  /// Google Drive: network file [path] (local cache file [local]'s) isn't
  /// there; if its ID is known and it was renamed or moved elsewhere (another
  /// app, the website), its records follow it. Returns where it is now, or
  /// null (not Drive, no ID, trashed or deleted, or still at [path]).
  Future<String?> _followDriveId(String local, String path) async {
    final id = (await _bases())[local]?.driveId;
    final connId = RemotePaths.connId(path);
    if (id == null || connId == null) return null;
    String? now;
    try {
      now = await _remote(path, (c, _) async => c is GoogleDriveClient ? await c.pathOfId(id) : null);
    } catch (_) {
      return null;
    }
    if (now == null) return null;
    final moved = RemotePaths.make(connId, now);
    if (moved == path) return null;
    // Only this record: others at [path] may be another file's (one that
    // replaced it there)
    final bases = await _bases();
    final b = bases[local];
    if (b == null || b.remotePath != path) return null;
    bases[local] = b.movedTo(moved);
    _saveBases();
    if (!b.superseded && _cachedRemote.remove(path)) notifyListeners();
    return moved;
  }

  /// Local cache files [locals] are of files replaced on the server (renamed
  /// over): superseded, and an edit still to upload goes up as a conflict
  /// copy ("(edited on phone)"), never over the file that replaced them.
  void _replacedOnServer(List<String> locals, Map<String, _CacheBase> bases) {
    for (final local in locals) {
      final b = bases[local];
      if (b == null) continue;
      bases[local] = b.replaced();
      if (_cachedRemote.remove(b.remotePath)) notifyListeners();
    }
    if (locals.isNotEmpty) _saveBases();
  }

  /// [from] (a file or folder) is now [to] on the server.
  /// A Google Docs / Sheets / Slides file renamed or moved here: Drive gave
  /// it a new modified time, its content unchanged. Its local cache file,
  /// current right before (recorded time = Drive's time just before the
  /// rename), takes the new time and stays current (these files have no MD5
  /// to show it otherwise).
  void _takeRenameTime(String to, Map<String, _CacheBase> bases) {
    final conn = RemotePaths.connectionFor(to);
    if (conn == null || conn.type != 'GDrive') return;
    final rp = RemotePaths.remotePath(to);
    final times = GoogleDriveClient.takeRenameTimes(conn.id, rp);
    if (times == null || !GoogleDriveClient.cachedIsExport(conn.id, rp)) return;
    var changed = false;
    for (final e in bases.entries.toList()) {
      final b = e.value;
      if (b.remotePath != to || b.superseded || b.stranded) continue;
      if ((b.modifiedMs - times.before.millisecondsSinceEpoch).abs() >= 2000) continue;
      bases[e.key] = b._with(modifiedMs: times.after.millisecondsSinceEpoch);
      changed = true;
    }
    if (changed) _saveBases();
  }

  void _moveCopies(String from, String to, Map<String, _CacheBase> bases) {
    bool under(String r) => r == from || r.startsWith('$from/');
    String moved(String r) => to + r.substring(from.length);
    var changed = false;
    for (final e in bases.entries.toList()) {
      // (Stranded: of the connection as it was before, not this one)
      if (e.value.stranded || !under(e.value.remotePath)) continue;
      bases[e.key] = e.value.movedTo(moved(e.value.remotePath));
      changed = true;
    }
    for (final e in _downloads.entries.toList()) {
      if (under(e.value)) _downloads[e.key] = moved(e.value);
    }
    if (changed) _saveBases();
    final marks = _cachedRemote.where(under).toList();
    if (marks.isNotEmpty) {
      _cachedRemote
        ..removeAll(marks)
        ..addAll(marks.map(moved));
      notifyListeners();
    }
  }

  /// Changed files of connection [connId] not uploaded yet (Unmount says so first).
  Future<int> unsentCountFor(String connId) async =>
      (await unsentEdits()).where((e) => RemotePaths.connId(e.remotePath) == connId).length;

  /// Connection [connId] is about to be removed, or to become another Google
  /// account: edits of its files not uploaded yet are marked stranded, never
  /// to be uploaded (they'd reach the wrong account), only saved elsewhere or
  /// discarded (Unsent Changes). [strict]: throws (nothing marked) if the
  /// marks couldn't be saved, so the caller doesn't go on.
  Future<void> strandConnectionEdits(String connId, {bool strict = false}) async {
    // Downloads of it that started before now get stranded records ([_recordBase])
    _movedAtGen[connId] = _restoreGen++;
    final bases = await _bases();
    final marked = <String, _CacheBase>{};
    for (final e in bases.entries.toList()) {
      if (e.value.stranded || RemotePaths.connId(e.value.remotePath) != connId) continue;
      marked[e.key] = e.value;
      bases[e.key] = e.value._with(stranded: true, superseded: true);
    }
    if (marked.isEmpty) return;
    try {
      await _saveBasesNow();
    } catch (_) {
      if (!strict) return;
      marked.forEach((local, b) {
        final now = bases[local];
        if (now != null && now.stranded) bases[local] = now._with(stranded: false, superseded: b.superseded);
      });
      _saveBases();
      throw Exception('Couldn\'t save the network file cache records (storage full?)');
    }
  }

  /// Waits for running uploads of edits of connection [connId]: before it
  /// becomes another account, they finish to the one they started on. Throws
  /// if they haven't within 30 s (the switch doesn't happen).
  Future<void> waitForUploadsOf(String connId) async {
    final bases = await _bases();
    final until = DateTime.now().add(const Duration(seconds: 30));
    while (true) {
      final running = [
        for (final e in _uploadingEdits.entries)
          if (RemotePaths.connId(bases[e.key]?.remotePath ?? '') == connId) e.value
      ];
      if (running.isEmpty) return;
      final left = until.difference(DateTime.now());
      try {
        if (left.isNegative) throw TimeoutException(null);
        await Future.wait(running).timeout(left);
      } on TimeoutException {
        throw Exception('Changes to a Google Drive file are still uploading; try again when that\'s done');
      }
    }
  }


  /// Deletes the local cache files of connection [connId] (unmounted, or its
  /// Google account replaced) and drops their ✓ marks. Edits not uploaded yet
  /// stay, stranded: Unsent Changes, to save a copy or discard.
  Future<void> dropRemoteCacheFor(String connId) async {
    await strandConnectionEdits(connId);
    final bases = await _bases();
    final records = bases.length;
    var kept = false;
    // Connection ids are millisecond timestamps; anything else could reach
    // outside one connection's folder (".", "stage", "../x")
    if (RegExp(r'^[0-9]+$').hasMatch(connId)) {
      try {
        final dir = Directory(p.join((await _remoteCacheRoot()).path, connId));
        if (await dir.exists()) {
          final cutoff = DateTime.now().subtract(const Duration(days: 1));
          await for (final f in dir.list(recursive: true, followLinks: false)) {
            if (f is! File) continue;
            // Edited, or used within a day: an app may still have it open (an
            // edit saved there later shows up in Unsent Changes); the trim
            // deletes it after a day
            if (await _isEditedCopy(f.path) || (bases[f.path]?.stranded == true && await _usedSince(f, cutoff))) {
              kept = true;
            } else {
              _deleteQuietly(f.path);
            }
          }
          if (!kept) await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
    // (Records of the files kept stay)
    bases.removeWhere((local, b) => local.contains('/remote_cache/$connId/') && !(b.stranded && File(local).existsSync()));
    if (bases.length != records) _saveBases();
    final prefix = RemotePaths.make(connId, '/');
    final before = _cachedRemote.length;
    _cachedRemote.removeWhere((e) => e == prefix || e.startsWith('$prefix/'));
    if (_cachedRemote.length != before) notifyListeners();
  }

  /// Cache folders downloads are writing into right now (folder → count).
  final Map<String, int> _downloadingDirs = {};

  /// Forgets what's known about connection [connId] (usage on its Home card,
  /// listed sizes / times): its credentials or account changed.
  void forgetRemoteState(String connId) {
    _remoteSpaceCache.remove(connId);
    final prefix = RemotePaths.make(connId, '/');
    _remoteInfo.removeWhere((k, _) => k == prefix || k.startsWith('$prefix/'));
    notifyListeners();
  }

  /// Whether [copy] is the current version of a network file of [size] bytes
  /// last changed at [modified] on the server.
  static bool _isFreshCopy(File copy, int size, DateTime? modified) {
    if (modified == null || modified.millisecondsSinceEpoch <= 0 || size <= 0) return false;
    try {
      return copy.existsSync() &&
          copy.lengthSync() == size &&
          copy.lastModifiedSync().difference(modified).inSeconds.abs() < 2;
    } catch (_) {
      return false;
    }
  }

  /// Network files with a current copy in the cache (the list shows a mark).
  final Set<String> _cachedRemote = {};
  /// (Cache off: the copy of the file just opened stays until the next open,
  /// but it isn't a cached file to the user: no mark)
  bool isRemoteCached(String path) => cacheOnFor(path) && _cachedRemote.contains(path);

  /// Whether network file [path]'s connection keeps opened files (Settings >
  /// Remote File Cache: Cache Remote Files, and its Storage Types).
  static bool cacheOnFor(String path) {
    if (!PreferencesService.getRemoteCacheEnabled()) return false;
    final type = RemotePaths.connectionFor(path)?.type;
    // (Folders on this phone: never kept twice. A cloud app's folder: cached
    // like a server's)
    if (RemotePaths.isOnPhone(path)) return false;
    return type == null || PreferencesService.getRemoteCacheTypeEnabled(type);
  }

  /// After Settings > Remote File Cache > Storage Types changed: files of
  /// types turned off go now (but the one last opened), and the marks follow.
  Future<void> remoteCacheTypesChanged() => trimRemoteCacheNow();

  void _markCached(String local, String path) {
    if (_cachedRemote.add(path)) notifyListeners();
  }

  /// Finds which files of a just-listed network folder have a cached copy.
  /// Scans started per folder ([_scanRemoteCache]).
  final Map<String, int> _scans = {};

  Future<void> _scanRemoteCache(String folder, List<FileItemModel> files) async {
    final conn = RemotePaths.connectionFor(folder);
    if (conn == null) return;
    // (A newer scan of this folder may finish first: then this one's marks
    // don't count)
    final scan = _scans[folder] = (_scans[folder] ?? 0) + 1;
    final root = (await _remoteCacheRoot()).path;
    final bases = await _bases();
    final found = <String>{};
    final hashed = <String, String?>{};
    var recorded = false;
    // Google Drive: local cache files by the file's ID, to follow files
    // renamed or moved elsewhere (the website, another app)
    final byId = conn.type != 'GDrive'
        ? const <String, String>{}
        : {
            for (final e in bases.entries)
              if (!e.value.superseded && e.value.driveId != null && RemotePaths.connId(e.value.remotePath) == conn.id)
                e.value.driveId!: e.key
          };
    final isDrive = conn.type == 'GDrive';
    String? md5Of(String path) => isDrive ? GoogleDriveClient.cachedMd5Of(conn.id, RemotePaths.remotePath(path)) : null;
    // Google Drive, records without an ID (older versions) of files no longer
    // listed here under their name: renamed elsewhere, maybe; found by content
    final listedPaths = {for (final f in files) f.path};
    final noId = !isDrive
        ? <String>[]
        : [
            for (final e in bases.entries)
              if (!e.value.superseded &&
                  e.value.driveId == null &&
                  p.dirname(e.value.remotePath) == folder &&
                  !listedPaths.contains(e.value.remotePath))
                e.key
          ];
    // (Not into the Trash: an edit there could never be uploaded; trashed
    // elsewhere, it's uploaded as before, re-creating the file)
    final inTrash = isDrive && GoogleDriveClient.isTrashPath(RemotePaths.remotePath(folder));
    for (final f in files) {
      if (f.isDirectory) continue;
      var local = _copyIn(bases, root, conn.id, f.path);
      var b = bases[local];
      final listedMd5 = inTrash ? null : md5Of(f.path);
      if (!inTrash && byId.isNotEmpty && (b == null || b.remotePath != f.path)) {
        final id = _driveIdOf(f.path);
        final other = id == null ? null : byId[id];
        final ob = other == null ? null : bases[other];
        if (other != null && ob != null && ob.remotePath != f.path) {
          // Same file (same ID) under a new name or folder: its record follows
          if (_cachedRemote.remove(ob.remotePath)) recorded = true;
          bases[other] = ob.movedTo(f.path);
          _remoteToLocalMap = null;
          recorded = true;
          local = other;
          b = bases[other];
        }
      }
      if (b == null && listedMd5 != null && noId.isNotEmpty) {
        for (final other in noId.toList()) {
          final ob = bases[other];
          if (ob == null || ob.localSize != f.size || !_unedited(other, ob)) continue;
          if (!await _sameContent(other, ob, listedMd5, hashed)) continue;
          // (Changed meanwhile: edited, downloaded again)
          if (!identical(bases[other], ob) || !_unedited(other, ob)) continue;
          // Same content, its old name gone from the folder: renamed elsewhere
          noId.remove(other);
          if (_cachedRemote.remove(ob.remotePath)) recorded = true;
          bases[other] = ob.movedTo(f.path);
          _remoteToLocalMap = null;
          recorded = true;
          local = other;
          b = bases[other];
          break;
        }
      }
      if (b != null && (b.remotePath != f.path || b.superseded)) continue; // another / older local cache file
      if (b != null && b.driveId == null) {
        // (Recorded by an older version, or while the Drive client didn't know it)
        final id = _driveIdOf(f.path);
        if (id != null) {
          bases[local] = b.withDriveId(id);
          recorded = true;
        }
      }
      var fresh = _isFreshCopy(File(local), f.size, f.modified) || _driveExportCurrent(f.path, b, local, f.size, f.modified);
      // Google Drive changes a file's modified time when it's only renamed (or
      // its details change): same size and content (MD5), not edited here →
      // still current; the new time is taken over
      if (!fresh && b != null && listedMd5 != null && f.size > 0 && _unedited(local, b) && b.localSize == f.size) {
        final same = await _sameContent(local, b, listedMd5, hashed);
        // (Changed meanwhile: edited by another app, downloaded again)
        if (same && identical(bases[local], b) && _unedited(local, b) && !_downloads.containsKey(local)) {
          try {
            File(local).setLastModifiedSync(f.modified);
            final st = _statOf(local)!;
            bases[local] = b.rebased(modifiedMs: f.modified.millisecondsSinceEpoch, localMs: st.ms, md5: listedMd5);
            recorded = true;
            fresh = true;
          } catch (_) {}
        }
      }
      if (isDrive && !fresh && b != null) {
        debugPrint('remote cache: ${f.path} not current: size ${f.size}/${b.localSize}, '
            'mtime ${f.modified.millisecondsSinceEpoch}/${_statOf(local)?.ms}, md5 $listedMd5, id ${b.driveId}');
      }
      if (!fresh) continue;
      found.add(f.path);
      // A current copy without a record (cached by an older version, or its
      // record lost): recorded as it is, the server's version
      if (b == null && !_downloads.containsKey(local)) {
        final st = _statOf(local);
        if (st == null) continue;
        bases[local] = _CacheBase(
            remotePath: f.path,
            size: f.size,
            modifiedMs: f.modified.millisecondsSinceEpoch,
            localSize: st.size,
            localMs: st.ms,
            driveId: _driveIdOf(f.path),
            md5: md5Of(f.path));
        _dropOlderRecords(bases, local, f.path);
        recorded = true;
      }
    }
    if (recorded) _saveBases();
    if (_scans[folder] != scan) return;
    final before = _cachedRemote.where((e) => p.dirname(e) == folder).toSet();
    if (before.length == found.length && before.containsAll(found)) return;
    _cachedRemote
      ..removeAll(before)
      ..addAll(found);
    notifyListeners();
  }

  /// Whether [f] was used (read or written) after [t].
  static Future<bool> _usedSince(File f, DateTime t) async {
    try {
      final st = await f.stat();
      return (st.accessed.isAfter(st.modified) ? st.accessed : st.modified).isAfter(t);
    } catch (_) {
      return false;
    }
  }

  /// Whether local cache file [local] is as its record [b] says (not edited).
  static bool _unedited(String local, _CacheBase b) {
    final st = _statOf(local);
    return st != null && st.size == b.localSize && st.ms == b.localMs;
  }

  /// MD5 of a local file, computed off the UI thread; null if unreadable.
  static Future<String?> _md5Of(String path) async {
    try {
      return await Isolate.run(() async => (await md5.bind(File(path).openRead()).first).toString());
    } catch (_) {
      return null;
    }
  }

  Future<Directory> _remoteCacheRoot() async =>
      Directory(_remoteCacheRootPath = p.join((await getTemporaryDirectory()).path, 'remote_cache'));

  /// Set once the cache root was looked up (any open of a network file does).
  String? _remoteCacheRootPath;

  /// Bytes of downloaded network files kept in the cache (Settings shows it).
  Future<int> remoteCacheBytes() async {
    var total = 0;
    try {
      final root = await _remoteCacheRoot();
      if (!await root.exists()) return 0;
      await for (final e in root.list(recursive: true, followLinks: false)) {
        if (e is File) total += await e.length();
      }
    } catch (_) {}
    return total;
  }

  /// Settings > Remote File Cache > Clear Local Cache Now: deletes every cached
  /// network file (not copy / move staging). Returns the bytes freed.
  Future<int> clearRemoteCache() async {
    var freed = 0;
    final bases = await _bases();
    var forgot = false;
    try {
      final root = await _remoteCacheRoot();
      if (await root.exists()) {
        final stage = '${p.join(root.path, 'stage')}/';
        await for (final e in root.list(recursive: true, followLinks: false)) {
          if (e is! File || e.path.startsWith(stage)) continue;
          if (await _isEditedCopy(e.path)) continue; // not uploaded yet
          try {
            final size = await e.length();
            await e.delete();
            freed += size;
            forgot |= bases.remove(e.path) != null;
          } catch (_) {}
        }
      }
    } catch (_) {}
    if (forgot) _saveBases();
    if (_cachedRemote.isNotEmpty) {
      _cachedRemote.clear();
      notifyListeners();
    }
    return freed;
  }

  /// Whether [path] is an item in a Google Drive connection's Trash folder
  /// (it can be restored).
  bool isInDriveTrash(String path) {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null || conn.type != 'GDrive') return false;
    // (Top of the Trash only: what's inside a trashed folder comes back with it)
    return p.posix.dirname(RemotePaths.remotePath(path)) == '/${GoogleDriveClient.trashName}';
  }

  /// Context menu > Restore: takes Google Drive items out of the Trash, back
  /// where they were deleted from.
  Future<void> restoreFromTrash(List<String> paths) async {
    var done = 0;
    for (final path in paths) {
      if (!isInDriveTrash(path)) continue;
      try {
        await _remote(path, (c, rp) async {
          if (c is! GoogleDriveClient) throw Exception('Not Google Drive');
          await c.restore(rp);
        });
        done++;
      } catch (e) {
        _notifyRemote('Could not restore "${p.basename(path)}": ${_errorText(e)}');
      }
    }
    if (done > 0) _notifyRemote('Restored $done item${done == 1 ? '' : 's'}');
    await loadDirectory(currentPath, showLoading: false);
  }

  // A settings restore is under way: uploads of edits wait for it (they could
  // go to a server it replaces). Set by [beginRestore], cleared by [endRestore]
  Completer<void>? _restoring;
  // Connections before the restore, and the records [beginRestore] marked
  // stranded as they were (put back if the restore fails)
  Map<String, NetworkConnectionModel> _restoreBefore = {};
  Map<String, _CacheBase> _strandedByRestore = {};
  // Connections the restore under way removes or points elsewhere
  Set<String> _restoreMoving = {};

  // Restores so far (this run): a download that started before one that moved
  // its connection gets a stranded record ([_recordBase])
  int _restoreGen = 0;
  final Map<String, int> _movedAtGen = {};

  /// Where connection [c] points (server, account, folder, type): what a
  /// restore must keep for edits of its files to stay uploadable.
  static String _targetOf(NetworkConnectionModel c) =>
      jsonEncode([c.type, c.host, c.port, c.username, c.rootPath, c.protocol]);

  static bool _sameTarget(NetworkConnectionModel a, NetworkConnectionModel b) => _targetOf(a) == _targetOf(b);

  /// Written by [beginRestore], deleted by [endRestore]: if the app is killed
  /// in between, the next start undoes the marks of edits whose connection
  /// still points where it did (the restore didn't happen, or kept it).
  Future<File> _restorePendingFile() async =>
      File(p.join((await getApplicationSupportDirectory()).path, 'remote_cache_restore_pending.json'));

  /// [_saveBases], but awaited and failing if the records couldn't be written.
  Future<void> _saveBasesNow() async {
    _remoteToLocalMap = null;
    final m = _cacheBaseMap;
    if (m == null) return;
    final text = jsonEncode(m.map((k, v) => MapEntry(k, v.toJson())));
    final before = _cacheBaseSave;
    final write = () async {
      await before;
      final f = await _cacheBaseFile();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(f.path);
    }();
    _cacheBaseSave = write.catchError((_) {});
    await write;
  }

  /// Settings restore, step 1, before it writes anything. Holds uploads of
  /// edits (running ones finish first, to the current servers), then marks the
  /// records of every connection the backup removes or points elsewhere
  /// (another server, account, folder or type) stranded and superseded: an
  /// edit there is never uploaded (it could land on the wrong server), only
  /// saved elsewhere or discarded (Unsent Changes). So are leftovers of
  /// connections removed earlier, as the backup could bring their id back.
  /// Saved before it returns, so even if the app is killed mid-restore nothing
  /// goes to the wrong server. [restored]: the backup's connections;
  /// [partial]: some couldn't be read (left alone: the app won't have them).
  /// Returns the connections to close in [endRestore], which must follow.
  /// Throws (nothing changed) if an upload doesn't finish within 30 s.
  Future<Set<String>> beginRestore(List<NetworkConnectionModel> restored, {required bool partial}) async {
    while (_restoring != null) {
      await _restoring!.future;
    }
    final hold = _restoring = Completer<void>();
    try {
      try {
        while (_uploadingEdits.isNotEmpty) {
          await Future.wait(_uploadingEdits.values.toList()).timeout(const Duration(seconds: 30));
        }
      } on TimeoutException {
        throw Exception('Changes to a network file are still uploading; try again when that\'s done');
      }
      await NetworkConnectionsService.init();
      final before = {for (final c in NetworkConnectionsService.getConnections()) c.id: c};
      final after = {for (final c in restored) c.id: c};
      bool moving(String id) {
        final now = after[id];
        if (now == null) return !partial;
        final old = before[id];
        return old == null || !_sameTarget(old, now);
      }

      // (From now on a finished download of these gets a stranded record)
      _restoreMoving = {
        for (final id in {...before.keys, ...after.keys}) if (moving(id)) id
      };
      _strandedByRestore = {}; // (downloads recorded from now on are added)
      final bases = await _bases();
      final marked = <String, _CacheBase>{};
      for (final e in bases.entries) {
        if (!e.value.stranded && moving(RemotePaths.connId(e.value.remotePath) ?? '')) marked[e.key] = e.value;
      }
      _restoreGen++;
      if (marked.isNotEmpty) {
        // What to undo if the app is killed before the settings are written
        final pending = await _restorePendingFile();
        final tmp = File('${pending.path}.tmp');
        await tmp.writeAsString(
            jsonEncode({
              'before': {for (final c in before.values) c.id: _targetOf(c)},
              'marked': {for (final e in marked.entries) e.key: e.value.superseded},
            }),
            flush: true);
        await tmp.rename(pending.path);
        // (The records as they are now: a download may have rewritten one meanwhile)
        for (final local in marked.keys.toList()) {
          final b = bases[local];
          if (b == null || b.stranded) {
            marked.remove(local);
            continue;
          }
          marked[local] = b;
          bases[local] = b._with(stranded: true, superseded: true);
        }
        try {
          await _saveBasesNow();
        } catch (_) {
          marked.forEach((local, b) {
            final now = bases[local];
            if (now != null && now.stranded) bases[local] = now._with(stranded: false, superseded: b.superseded);
          });
          _saveBases();
          try {
            await pending.delete();
          } catch (_) {}
          throw Exception('Couldn\'t save the network file cache records (storage full?)');
        }
      }
      _restoreBefore = before;
      _strandedByRestore.addAll(marked);
      return {for (final id in before.keys) if (moving(id)) id};
    } catch (_) {
      _restoreMoving = {};
      _strandedByRestore = {};
      _restoring = null;
      hold.complete();
      rethrow;
    }
  }

  /// Settings restore, step 2: after it wrote the backup's settings
  /// ([applied]), or put the old ones back (the marks of step 1 are undone).
  /// Closes and forgets connections [moved] by it, closes sessions whose
  /// password changed (they reconnect with the new one), lets uploads go on
  /// and trims the cache (restored cache settings, removed connections).
  /// Never throws.
  Future<void> endRestore(Set<String> moved, {required bool applied}) async {
    var keepMarker = false;
    try {
      final bases = await _bases();
      if (!applied) {
        var undone = false;
        for (final e in _strandedByRestore.entries) {
          final now = bases[e.key];
          if (now == null || !now.stranded) continue;
          bases[e.key] = now._with(stranded: false, superseded: e.value.superseded);
          undone = true;
        }
        if (undone) {
          try {
            await _saveBasesNow();
          } catch (_) {
            keepMarker = true; // (the next start undoes them)
          }
        }
      } else {
        for (final id in moved) {
          _movedAtGen[id] = _restoreGen;
        }
        // Downloads that finished during the restore: their records are of
        // the old server too
        var more = false;
        for (final e in bases.entries.toList()) {
          if (e.value.stranded || !moved.contains(RemotePaths.connId(e.value.remotePath))) continue;
          bases[e.key] = e.value._with(stranded: true, superseded: true);
          more = true;
        }
        if (more) {
          try {
            await _saveBasesNow();
          } catch (_) {}
        }
        var after = <String, NetworkConnectionModel>{};
        try {
          await NetworkConnectionsService.init();
          after = {for (final c in NetworkConnectionsService.getConnections()) c.id: c};
        } catch (_) {}
        for (final old in _restoreBefore.values) {
          // (Not in the app now: removed, or unreadable in the backup)
          final gone = moved.contains(old.id) || after[old.id] == null;
          if (!gone && after[old.id]?.password == old.password) continue;
          try {
            // (An unreachable server must not keep uploads on hold)
            await RemoteSessions.close(old.id).timeout(const Duration(seconds: 5));
          } catch (_) {}
          GoogleDriveClient.forgetNodes(old.id);
          forgetRemoteState(old.id);
          if (gone) _cachedRemote.removeWhere((path) => RemotePaths.connId(path) == old.id);
        }
      }
      if (!keepMarker) {
        try {
          await (await _restorePendingFile()).delete();
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _restoreGen++; // (downloads from now on: connections as restored)
      _restoreBefore = {};
      _strandedByRestore = {};
      _restoreMoving = {};
      final hold = _restoring;
      _restoring = null;
      hold?.complete();
    }
    notifyListeners();
    try {
      await trimRemoteCacheNow();
    } catch (_) {}
  }

  /// Context menu > Evict: deletes the cached copy of network file [path]; the
  /// file stays on the server and downloads again when opened.
  Future<void> evictRemoteCache(String path) async {
    final conn = RemotePaths.connectionFor(path);
    if (conn == null) return;
    final local = await _copyFor((await _remoteCacheRoot()).path, conn.id, path);
    // Edited copy: its changes go to the server first, or it stays
    if (await _isEditedCopy(local)) {
      if (!await _uploadEdit(local)) return;
      // Saved again while that upload ran: the newer edit isn't on the server
      if (await _isEditedCopy(local)) {
        _notifyRemote('"${p.basename(path)}" has changes not uploaded yet. Try Evict again');
        return;
      }
    }
    _deleteQuietly(local);
    await _forgetBase(local);
    if (_cachedRemote.remove(path)) notifyListeners();
  }

  /// Applies the cache limit now (after it was changed in Settings).
  Future<void> trimRemoteCacheNow() async {
    _trimRemoteCache(await _remoteCacheRoot());
    notifyListeners(); // (marks follow the Cache Remote Files switch)
  }

  /// LRU cache of downloaded network files: past the size limit (Settings >
  /// Remote File Cache > Cache Size) the least recently opened go first,
  /// and files not opened within the retention period go regardless; [keep]
  /// (the file being opened) stays. Copy / move staging folders go after a day.
  void _trimRemoteCache(Directory cacheRoot, {String? keep}) {
    // Cache off: only the file being opened stays
    final limit =
        PreferencesService.getRemoteCacheEnabled() ? PreferencesService.getRemoteCacheLimitMB() * 1024 * 1024 : 0;
    final retentionDays = PreferencesService.getRemoteCacheRetentionDays();
    final expiry = retentionDays > 0 ? DateTime.now().subtract(Duration(days: retentionDays)) : null;
    Future(() async {
      try {
        if (!await cacheRoot.exists()) return;
        final stageRoot = Directory(p.join(cacheRoot.path, 'stage'));
        final stage = '${stageRoot.path}/';
        // Operation folders, as a whole: left by an earlier run of the app (a
        // job can't still be using them), or over a day old and not in use.
        // By when the folder was made, not its files' times: extracted files
        // keep the archive's (often old) dates.
        final stageCutoff = DateTime.now().subtract(const Duration(days: 1));
        if (await stageRoot.exists()) {
          await for (final d in stageRoot.list(followLinks: false)) {
            if (_activeStages.contains(d.path)) continue;
            final made = _stageMadeAt(p.basename(d.path)) ?? (await d.stat()).modified;
            if (made.isBefore(_startedAt) || made.isBefore(stageCutoff)) {
              try {
                await d.delete(recursive: true);
              } catch (_) {}
            }
          }
        }
        final files = <({File file, int size, DateTime used})>[];
        var total = 0;
        await for (final e in cacheRoot.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          if (e.path.startsWith(stage)) continue;
          final st = await e.stat();
          // Copies under the old hashCode folder keys (8 hex digits or fewer) are
          // never found again: delete them
          final parts = p.split(p.relative(e.path, from: cacheRoot.path));
          if (parts.length == 3 && !_slotFolder.hasMatch(parts[1])) {
            _deleteQuietly(e.path);
            continue;
          }
          total += st.size;
          // The file being opened, and files of downloads still writing
          if (e.path == keep || _downloadingDirs.containsKey(p.dirname(e.path))) continue;
          if (await _isEditedCopy(e.path)) continue; // not uploaded yet
          files.add((file: e, size: st.size, used: st.accessed.isAfter(st.modified) ? st.accessed : st.modified));
        }
        files.sort((a, b) => a.used.compareTo(b.used));
        final bases = await _bases();
        var unmarked = false;
        var forgot = false;
        // Superseded local cache files (a newer one of the same network file is
        // in use), not edited: kept only while something might still have them
        // open, so a day after they were last used
        final supersededCutoff = DateTime.now().subtract(const Duration(days: 1));
        // Connections whose type isn't cached (Settings > Remote File Cache >
        // Storage Types): as with the cache off, only the file being opened stays
        await NetworkConnectionsService.init();
        final offIds = {
          for (final c in NetworkConnectionsService.getConnections())
            if (c.onPhone || !PreferencesService.getRemoteCacheTypeEnabled(c.type)) c.id
        };
        // Of a connection removed or replaced, used within a day: an
        // app may still have it open (an edit saved there later shows up in
        // Unsent Changes, instead of being lost). Not counted toward the limit;
        // after a day, as superseded
        bool keptStranded(({File file, int size, DateTime used}) f) =>
            bases[f.file.path]?.stranded == true && f.used.isAfter(supersededCutoff);
        for (final f in files) {
          if (keptStranded(f)) total -= f.size;
        }
        // Oldest first: past the limit, or not opened within the retention period
        for (final f in files) {
          final expired = expiry != null && f.used.isBefore(expiry);
          final stale = bases[f.file.path]?.superseded == true && f.used.isBefore(supersededCutoff);
          final off = offIds.contains(p.split(p.relative(f.file.path, from: cacheRoot.path)).first);
          if (total <= limit && !expired && !stale && !off) continue;
          if (keptStranded(f)) continue;
          _deleteQuietly(f.file.path);
          total -= f.size;
          final remotePath = bases.remove(f.file.path)?.remotePath;
          if (remotePath == null) continue;
          forgot = true;
          // (Another copy of it may stay: a renamed file opened again)
          if (bases.values.any((b) => b.remotePath == remotePath && !b.superseded)) continue;
          if (_cachedRemote.remove(remotePath)) unmarked = true;
        }
        if (forgot) _saveBases();
        if (unmarked) notifyListeners();

        // Folders of connections that no longer exist (removed before unmount
        // cleaned up after itself), and folders left empty
        await NetworkConnectionsService.init(); // loaded, even right after a Restore
        final ids = NetworkConnectionsService.getConnections().map((c) => c.id).toSet();
        var forgotThere = false;
        await for (final e in cacheRoot.list(followLinks: false)) {
          final name = p.basename(e.path);
          if (e is! Directory || name == 'stage') continue;
          if (RegExp(r'^[0-9]+$').hasMatch(name) && !ids.contains(name) && !NetworkConnectionsService.loadFailed) {
            // (Edits not uploaded stay: Unsent Changes, to save or discard)
            var kept = false;
            try {
              await for (final f in e.list(recursive: true, followLinks: false)) {
                if (f is! File) continue;
                if (await _isEditedCopy(f.path)) {
                  kept = true;
                } else if (bases[f.path]?.stranded == true && await _usedSince(f, supersededCutoff)) {
                  // Its connection removed or replaced, used within a day: an app
                  // may still have it open, and an edit saved there later
                  // shows up in Unsent Changes
                  kept = true;
                } else {
                  _deleteQuietly(f.path);
                  if (bases.remove(f.path) != null) forgotThere = true;
                }
              }
              if (!kept) await e.delete(recursive: true);
            } catch (_) {}
            continue;
          }
          // Empty for a while only: a download creates its folder before the file
          final young = DateTime.now().subtract(const Duration(minutes: 10));
          await for (final sub in e.list(followLinks: false)) {
            if (sub is Directory &&
                !_downloadingDirs.containsKey(sub.path) &&
                (await sub.stat()).modified.isBefore(young) &&
                await sub.list().isEmpty) {
              try {
                await sub.delete();
              } catch (_) {}
            }
          }
        }
        if (forgotThere) _saveBases();
      } catch (_) {}
    });
  }

  /// Copies / moves [sources] into [destDir] when either side is a network folder.
  /// Folders are copied recursively; name clashes get a "(1)" suffix.
  /// [hideable]: the dialog offers Hide; [startHidden]: no dialog at all, a
  /// notification (the upload after a hidden Compress / Extract). [use]: the
  /// caller's run, to see afterwards whether it was hidden. [dialog]: false
  /// when nobody shows a progress dialog for it (drag and drop): it then
  /// leaves the dialog state alone (a download dialog opened meanwhile shows
  /// its own progress, and its Cancel stops only that download).
  /// Whether [e] means the connection (or the whole storage) is gone rather
  /// than one item failing: a copy then stops.
  static bool _connectionGone(Object e) {
    if (e is SocketException || e is TimeoutException || e is TlsException || e is HttpException) return true;
    if (e is GoogleDriveException) {
      return e.status == 401 || e.reason == 'storageQuotaExceeded' || e.reason == 'quotaExceeded';
    }
    final t = e.toString().toLowerCase();
    return t.contains('broken pipe') ||
        t.contains('not connected') ||
        t.contains('timed out') ||
        t.contains('no space left') ||
        (t.contains('connection') && (t.contains('closed') || t.contains('reset') || t.contains('refused') || t.contains('lost')));
  }

  Future<bool> _transferRemote(List<String> sources, String destDir,
      {required bool isCut,
      bool quiet = false,
      bool? hideable,
      bool startHidden = false,
      bool dialog = true,
      BuildContext? ask,
      _TransferRun? use,
      Map<String, String>? landed}) async {
    final visible = !startHidden && dialog;
    // (Started hidden: Cancel just pressed in another operation's dialog stays)
    if (visible) _isOperationCancelled = false;
    final run = (use ?? _TransferRun(hideable: hideable ?? !quiet, isCut: isCut))..hidden = startHidden;
    if (visible) _visibleTransfer = run;
    if (startHidden) run.holdWork(); // runs in the background from the start
    void show(FileOperationProgress? v) => _reportRun(run, v);

    show(FileOperationProgress(
      totalFiles: 1,
      currentFileIndex: 1,
      currentFileName: 'Preparing...',
      percentage: 0,
      speedMBs: 0,
      eta: Duration.zero,
      totalBytes: 1,
      bytesProcessed: 0,
    ));

    // Operations list: one entry per item (a quiet copy into the cache, part
    // of another operation, isn't listed)
    final track = !quiet || (hideable ?? false);
    final entries = <_TransferJob, OngoingOperation>{};
    final errors = <String>[];
    var moved = 0;
    final abort = run.aborted;
    try {
      final tempDir = (await getTemporaryDirectory()).path;
      // Into a folder on this phone reached through Android (Termux), or from
      // one into a local folder: a name already there is asked about, as in a
      // local paste ([ask]: the screen to ask on). [inDest]: what's in that
      // folder. (A cloud app's folder keeps both, as a server does)
      final destSaf = RemotePaths.isOnPhone(destDir);
      final destLocal = !RemotePaths.isRemote(destDir);
      final inDest = ask != null && destSaf ? await _listRemote(destDir, abort: abort) : null;
      // (The same for a local folder, listed once)
      // (Names only: an item is looked at only when its name matches, so a
      // folder of 20,000 photos isn't read entry by entry first)
      List<String>? inLocal;
      if (ask != null && destLocal) {
        try {
          inLocal = [for (final e in Directory(destDir).listSync()) p.basename(e.path)];
        } catch (_) {}
      }
      final existing =
          inDest == null ? await _namesIn(destDir, abort: abort) : inDest.map((e) => e.name.toLowerCase()).toSet();
      final toPhone = !RemotePaths.isRemote(destDir) && FileUtils.isPhoneStorage(destDir);
      // "Apply to all" answers: [forAll], and [forAllKept] for the items
      // Replace isn't offered for once [forAll] is Replace
      ConflictResult? forAll, forAllKept;
      // Files there already taken by a Replace: a second item of that name
      // (from another folder) keeps both, never replaces the first one's copy
      final claimed = <String>{};
      // Other spellings match only where letter case doesn't count (phone
      // storage); an app's storage (Termux) tells "README" from "readme"
      final destIgnoresCase =
          Uri.tryParse(RemotePaths.connectionFor(destDir)?.rootPath ?? '')?.authority == 'com.android.externalstorage.documents';
      // (Such a folder: "README" goes in beside "readme", not as "README (1)")
      // (Only where its files are known to be outside shared storage, e.g.
      // Termux's /data/data/...: shared storage ignores case whatever the app)
      final destReal = RemotePaths.connectionFor(destDir)?.safRealPath;
      final exactCase = inDest != null &&
          !destIgnoresCase &&
          destReal != null &&
          !destReal.startsWith('/storage/') &&
          !destReal.startsWith('/sdcard') &&
          !destReal.startsWith('/mnt/');
      if (exactCase) {
        existing
          ..clear()
          ..addAll(inDest.map((e) => e.name));
      }
      final jobs = <_TransferJob>[];
      var totalBytes = 0;

      for (final src in sources) {
        if (run.cancelled) throw Exception('Cancelled'); // not the items left
        final name = p.basename(src);
        // (Also through two picked folders reaching the same place: Termux
        // "~" and "~/proj")
        final srcAt = _physicalPath(src), destAt = _physicalPath(destDir);
        if (src == destDir ||
            destDir.startsWith('$src/') ||
            (srcAt != null && destAt != null && (srcAt == destAt || destAt.startsWith('$srcAt/')))) {
          errors.add('$name: cannot copy a folder into itself');
          continue;
        }
        final sameFolder = p.dirname(src) == destDir;
        if (isCut && sameFolder) continue;

        final srcRemote = RemotePaths.isRemote(src);
        final isDir = srcRemote ? _isKnownRemoteDir(src) : FileSystemEntity.isDirectorySync(src);
        // Move within one server: a rename, no data copied (SMB only within a share)
        final renameHere = isCut &&
            srcRemote &&
            RemotePaths.isRemote(destDir) &&
            RemotePaths.connId(src) == RemotePaths.connId(destDir) &&
            _sameSmbShareOrNotSmb(src, destDir);
        // (A Google Docs file copied: its export, "Notes.gdoc" → "Notes.docx")
        String copied = name;
        if (srcRemote && !isDir && !renameHere) {
          try {
            copied = await _exportNameChecked(src, abort: abort) ?? name;
          } catch (e) {
            // (This item only: gone on Drive, offline)
            if (run.cancelled) rethrow;
            errors.add('$name: ${_errorText(e)}');
            continue;
          }
        }
        // (Phone storage refuses some characters a server allows, e.g. ":")
        final wanted = toPhone ? FileUtils.storageSafeName(copied) : copied;
        var destName = _uniqueName(existing, wanted, isDir, asCopy: sameFolder && !isCut, exact: exactCase);
        // Replace: copied beside it first, then put in its place (a failed
        // copy loses nothing)
        String? replaces;
        // The item of that name there (its own spelling: storage that ignores
        // case). Not one this paste is only about to put there: kept both
        ({String name, String path, bool isDir, int size, DateTime modified})? there;
        // (Into a local folder: items from this phone, as in a local paste;
        // network items keep both, as before)
        final askThis = ask != null &&
            !sameFolder &&
            (destSaf || (destLocal && (!srcRemote || RemotePaths.isOnPhone(src))));
        if (askThis && inDest != null) {
          final f = inDest.where((f) => f.name == wanted).firstOrNull ??
              (destIgnoresCase ? inDest.where((f) => f.name.toLowerCase() == wanted.toLowerCase()).firstOrNull : null);
          if (f != null) there = (name: f.name, path: f.path, isDir: f.isDirectory, size: f.size, modified: f.modified);
        } else if (askThis && inLocal != null) {
          // (Other spellings only where letter case doesn't count: phone storage)
          final n = inLocal.where((f) => f == wanted).firstOrNull ??
              (toPhone ? inLocal.where((f) => f.toLowerCase() == wanted.toLowerCase()).firstOrNull : null);
          final at = n == null ? null : p.join(destDir, n);
          final st = at == null ? null : FileStat.statSync(at);
          if (n != null && at != null && st != null && st.type != FileSystemEntityType.notFound) {
            there = (name: n, path: at, isDir: st.type == FileSystemEntityType.directory, size: st.size, modified: st.modified);
          }
        }
        if (there != null && claimed.contains(there.path)) there = null;
        if (ask != null && there != null) {
          // (A file over a file only: folders can't be merged safely over SAF)
          final canReplace = !isDir && !there.isDir;
          final kept = forAll == ConflictResult.overwrite && !canReplace;
          var choice = kept ? forAllKept : forAll;
          String? customName;
          if (choice == null) {
            // Nobody to ask (hidden, and the screen it started from is gone)
            if (!ask.mounted) throw Exception('"$name" already exists there');
            final known = srcRemote ? _remoteInfo[src] : null;
            final response = await ConflictDialog.show(
              ask,
              fileName: there.name,
              sourceFile: File(src),
              destFile: File(there.path),
              // (A local source: read by the dialog itself)
              sourceInfo: srcRemote
                  ? (size: known?.size ?? 0, modified: known?.modified ?? DateTime.fromMillisecondsSinceEpoch(0))
                  : null,
              destInfo: (size: there.size, modified: there.modified),
              keepBothName: destName,
              allowReplace: canReplace,
            );
            choice = response?.result ?? ConflictResult.cancel;
            customName = response?.customName;
            if (response != null &&
                response.applyToAll &&
                choice != ConflictResult.rename &&
                choice != ConflictResult.cancel) {
              if (kept) {
                forAllKept = choice;
              } else {
                forAll = choice;
              }
            }
          }
          if (choice == ConflictResult.cancel) {
            run.cancelled = true; // the user's choice: no "failed" notification
            run.cancelledAtAsk = true;
            throw Exception('Cancelled');
          }
          if (choice == ConflictResult.skip) continue;
          if (choice == ConflictResult.rename && customName != null) {
            if (!isSafeRemoteName(customName)) {
              errors.add('$name: "$customName" can\'t be used as a name');
              continue;
            }
            destName = _uniqueName(existing, toPhone ? FileUtils.storageSafeName(customName) : customName, isDir,
                exact: exactCase);
          } else if (choice == ConflictResult.overwrite && canReplace) {
            // Moved onto itself (two picked folders reaching the same one):
            // already there. (Replaced, the move would then delete it)
            if (isCut && OnPhoneFiles.handles(src) && OnPhoneFiles.handles(there.path)) {
              final id = await OnPhoneFiles.fileId(src);
              if (id != null && id == await OnPhoneFiles.fileId(there.path)) {
                run.doneInline.add(src);
                moved++;
                continue;
              }
            }
            replaces = there.path;
            claimed.add(there.path);
          }
        }
        existing.add(exactCase ? destName : destName.toLowerCase());
        final dest = p.join(destDir, destName);
        landed?[src] = dest;

        // Move within one server: a rename, no data copied
        if (renameHere) {
          try {
            await _renameOnServer(src, dest, abort: abort);
            run.doneInline.add(src); // (moved now, before later items are asked about)
            if (replaces != null) await _replaceOnServer(dest, replaces, abort: abort);
            moved++;
            continue;
          } catch (e) {
            // A SAF folder whose app can't move documents (cloud storage):
            // copy and delete instead. Any other failure (or Cancel) is reported.
            final unsupported = e is PlatformException && e.code == 'MOVE_UNSUPPORTED';
            if (!unsupported || run.cancelled) {
              errors.add('$name: ${_errorText(e)}');
              continue;
            }
          }
        }

        final job = _TransferJob(src, dest, isDir)..replaces = replaces;
        try {
          if (isDir) {
            await _walk(src, '', job.items, abort: abort, forMove: isCut);
          } else {
            if (isCut && srcRemote) {
              final why = await _remote(src, (c, rp) async => c.moveProblem(rp), abort: abort);
              if (why != null) throw Exception(why);
            }
            job.items.add(_TransferItem('', false, srcRemote ? _knownRemoteSize(src) : File(src).lengthSync()));
          }
        } catch (e) {
          errors.add('$name: ${_errorText(e)}');
          continue;
        }
        if (isDir && (toPhone || exactCase || (srcRemote && RemotePaths.connectionFor(src)?.type == 'GDrive'))) {
          try {
            job.safeRels = await _destRels(src, job.items, toPhone: toPhone, exact: exactCase, abort: abort);
          } catch (e) {
            if (run.cancelled) rethrow;
            errors.add('$name: ${_errorText(e)}');
            continue;
          }
        }
        totalBytes += job.items.fold<int>(0, (a, b) => a + b.size);
        jobs.add(job);
      }

      final totalFiles = jobs.fold<int>(0, (a, j) => a + j.items.where((i) => !i.isDir).length);
      // Every item is listed from now on ("Waiting" until its turn)
      if (track) {
        for (final job in jobs) {
          entries[job] = _trackItem(run, job.src, destDir, canOpen: run.hideable);
        }
      }
      var fileIndex = 0;
      var bytesDone = 0;
      final sw = Stopwatch()..start();

      for (final job in jobs) {
        final entry = entries[job];
        entry?.started.value = true;
        final jobBytes = job.items.fold<int>(0, (a, b) => a + b.size);
        var jobDone = 0;
        // Items of a folder that failed: the rest still go (a rate limit or one
        // unreadable file doesn't stop the folder); listed at the end
        final failed = <String>[];
        String? firstError;
        final failedDirs = <String>[];
        bool underFailedDir(String rel) => failedDirs.any((d) => rel.startsWith('$d/'));
        void itemFailed(_TransferItem item, Object e) {
          if (run.cancelled) throw e;
          failed.add(item.rel);
          firstError ??= '${item.rel}: ${_errorText(e)}';
          // The connection is gone (or the storage full), not one item's
          // problem: stop here rather than fail every item left. Anything
          // else (a refused name, Google's rate limit after its retries)
          // skips this item only; all are listed at the end
          if (_connectionGone(e)) {
            throw Exception('${item.rel}: ${_errorText(e)} (stopped; ${failed.length} item'
                '${failed.length == 1 ? '' : 's'} not copied)');
          }
        }
        try {
          if (job.isDir) await _mkdirAny(job.dest, abort: abort);
          for (final item in job.items) {
            if (run.cancelled) throw Exception('Cancelled');
            final src = item.rel.isEmpty ? job.src : p.join(job.src, item.rel);
            final dest = item.rel.isEmpty ? job.dest : p.join(job.dest, job.destRel(item.rel));
            if (underFailedDir(item.rel)) {
              // (Its folder couldn't be made: not tried, not counted as a failure in a row)
              failed.add(item.rel);
              if (!item.isDir) {
                fileIndex++;
                bytesDone += item.size;
                jobDone += item.size;
              }
              continue;
            }
            if (item.isDir) {
              try {
                await _mkdirAny(dest, abort: abort);
              } catch (e) {
                failedDirs.add(item.rel);
                itemFailed(item, e);
              }
              continue;
            }
            fileIndex++;
            final base = bytesDone;
            void report(double frac) {
              final done = base + (item.size * frac.clamp(0.0, 1.0)).round();
              if (entry != null) {
                final mine = jobDone + (item.size * frac.clamp(0.0, 1.0)).round();
                entry.progress.value = jobBytes > 0 ? mine / jobBytes : null;
              }
              final secs = sw.elapsedMilliseconds / 1000.0;
              final speed = secs > 0 ? done / secs / (1000 * 1000) : 0.0;
              show(FileOperationProgress(
                totalFiles: totalFiles,
                currentFileIndex: fileIndex,
                currentFileName: p.basename(src),
                percentage: totalBytes > 0 ? done / totalBytes : fileIndex / (totalFiles == 0 ? 1 : totalFiles),
                speedMBs: speed,
                eta: speed > 0
                    ? Duration(seconds: ((totalBytes - done) / (speed * 1000 * 1000)).round())
                    : Duration.zero,
                totalBytes: totalBytes > 0 ? totalBytes : 1,
                bytesProcessed: done,
              ));
            }

            report(0);
            try {
              await _copyFileAny(src, dest, report, tempDir, abort: abort);
            } catch (e) {
              if (item.rel.isEmpty) rethrow; // a single file: its own error
              itemFailed(item, e);
            }
            bytesDone += item.size;
            jobDone += item.size;
            report(1);
          }
          if (failed.isNotEmpty) {
            // (A move keeps its original: nothing of it is deleted)
            throw Exception('${failed.length} of ${job.items.length} items not copied, e.g. $firstError');
          }
          // Replace: the copy is complete; the old file goes, the copy takes its name
          final replaced = job.replaces;
          if (replaced != null) {
            if (RemotePaths.isRemote(replaced)) {
              await _replaceOnServer(job.dest, replaced, abort: abort);
            } else {
              // (One rename: replaces the old file at once; nothing lost midway)
              await File(job.dest).rename(replaced);
            }
            job.dest = replaced;
          }
          if (isCut) {
            // The original goes only if everything in it is now at the
            // destination, same size: nothing added to it meanwhile (or missed
            // by the first listing) is deleted uncopied, no short copy counts
            final have = await _treeSizes(job.src, job.isDir, abort: abort);
            final got = await _treeSizes(job.dest, job.isDir, abort: abort);
            final missing = have.entries.where((e) => got[job.destRel(e.key)] != e.value).map((e) => e.key).toList();
            if (missing.isNotEmpty && RemotePaths.isRemote(job.dest) && missing.every((k) => got[job.destRel(k)] == 0)) {
              throw Exception('the server doesn\'t report the copy\'s size, so it can\'t be checked; the original was kept');
            }
            if (missing.isNotEmpty) {
              final what = missing.first.isEmpty ? '' : ' (${missing.first}${missing.length > 1 ? ' and ${missing.length - 1} more' : ''})';
              throw Exception('the copy differs from the original$what; the original was kept');
            }
            if (RemotePaths.isRemote(job.src)) {
              await _remote(job.src, (c, rp) => c.delete(rp, job.isDir), abort: abort);
            } else if (job.isDir) {
              await Directory(job.src).delete(recursive: true);
            } else {
              await File(job.src).delete();
            }
          }
          moved++;
        } catch (e) {
          if (run.cancelled) {
            errors.add('Cancelled');
            break;
          }
          errors.add('${p.basename(job.src)}: ${_errorText(e)}');
        } finally {
          // Done or failed: off the list right away
          OperationsTracker.instance.remove(entries.remove(job));
        }
      }
    } catch (e) {
      errors.add(run.cancelled ? 'Cancelled' : _errorText(e));
    } finally {
      // Items never reached (Cancel, a failure before the loop): off the list
      OperationsTracker.instance.removeAll(entries.values);
    }

    final summary = errors.isNotEmpty
        ? '${isCut ? 'Move' : 'Copy'} problem — ${errors.join('; ')}'
        : '${isCut ? 'Moved' : 'Copied'} $moved item${moved == 1 ? '' : 's'} to ${RemotePaths.isRemote(destDir) ? RemotePaths.display(destDir) : destDir}';
    _finishRun(run, message: summary, failed: errors.isNotEmpty);
    if (errors.isNotEmpty) {
      _notifyRemote(summary);
    } else if (moved > 0 && !quiet) {
      _notifyRemote('${isCut ? 'Moved' : 'Copied'} $moved item${moved == 1 ? '' : 's'}');
    }
    return errors.isEmpty;
  }

  /// Runs a transfer with the progress dialog, then waits until the dialog has
  /// closed so whatever opens next isn't the route that gets popped.
  Future<bool> _withProgress(BuildContext context, Future<bool> Function() op, {bool dialog = true}) async {
    final future = op(); // sets progressNotifier synchronously before its first await
    final dialogClosed =
        dialog && context.mounted ? FileOperationProgressDialog.show(context, this) : Future<void>.value();
    final ok = await future;
    await dialogClosed.timeout(const Duration(seconds: 2), onTimeout: () {});
    return ok;
  }

  /// A new empty folder for one operation's temporary files, deleted with
  /// [_dropStage] when the operation is over. One it leaves behind (app killed)
  /// goes at the next start; the cache trim never touches one still in use.
  Future<Directory> _newStageDir(String kind) async {
    final dir = Directory(p.join((await getTemporaryDirectory()).path, 'remote_cache', 'stage',
        '${kind}_${DateTime.now().microsecondsSinceEpoch}'));
    await dir.create(recursive: true);
    _activeStages.add(dir.path);
    return dir;
  }

  /// Stage folders an operation is still using.
  final Set<String> _activeStages = {};

  /// When this app process started: stage folders made before belong to
  /// operations that can't be running any more.
  final DateTime _startedAt = DateTime.now();

  /// An operation is done with its stage folder: deleted now.
  void _dropStage(Directory dir) {
    _activeStages.remove(dir.path);
    unawaited(() async {
      // Again a bit later if it fails (a cancelled job still finishing its
      // last write into it)
      for (final wait in const [Duration.zero, Duration(seconds: 10), Duration(seconds: 60)]) {
        await Future<void>.delayed(wait);
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
          return;
        } catch (_) {}
      }
    }());
  }

  /// When stage folder [name] (kind_microseconds) was made, or null.
  static DateTime? _stageMadeAt(String name) {
    final m = RegExp(r'_([0-9]{10,})$').firstMatch(name);
    return m == null ? null : DateTime.fromMicrosecondsSinceEpoch(int.parse(m.group(1)!));
  }

  /// Local copies of [paths]: network items are downloaded (with progress) into a
  /// fresh cache folder, local paths are returned unchanged. Null on failure.
  Future<List<String>?> localCopiesFor(BuildContext context, List<String> paths) async {
    final remote = paths.where(RemotePaths.isRemote).toList();
    if (remote.isEmpty) return paths;
    final stage = await _newStageDir('copy');
    if (!context.mounted) {
      _dropStage(stage);
      return null;
    }
    final landed = <String, String>{};
    final ok = await _withProgress(
        context, () => _transferRemote(remote, stage.path, isCut: false, quiet: true, landed: landed));
    if (!ok) {
      _dropStage(stage);
      return null;
    }
    // (The caller deletes the copies when it's done with them)
    _activeStages.remove(stage.path);
    return paths.map((x) => RemotePaths.isRemote(x) ? landed[x] ?? p.join(stage.path, p.basename(x)) : x).toList();
  }

  /// Number of items in a network folder (one listing), or -1 on error.
  /// Whether a network item's permissions can be changed (SFTP, FTP).
  bool remoteSupportsPermissions(String path) {
    final type = RemotePaths.connectionFor(path)?.type;
    return type == 'SFTP' || type == 'FTP';
  }

  /// Changes a network item's permissions on the server; null when done, else
  /// the server's reason. Updates the item in the open folder views.
  Future<String?> remoteChmod(String path, int mode) async {
    try {
      await _remote(path, (c, rp) => c.chmod(rp, mode));
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
    var changed = false;
    for (final tab in _tabs) {
      for (var i = 0; i < tab.currentFiles.length; i++) {
        final f = tab.currentFiles[i];
        if (f.path == path) {
          tab.currentFiles[i] = f.withMode((f.mode & ~0xfff) | (mode & 0xfff));
          changed = true;
        }
      }
    }
    if (changed) notifyListeners();
    return null;
  }

  Future<int> remoteItemCount(String path) async {
    try {
      return (await _listRemote(path)).length;
    } catch (_) {
      return -1;
    }
  }

  /// Archive network items: download them, compress in the cache, upload the
  /// archive into the current network folder.
  Future<void> _createRemoteArchive(
    BuildContext context,
    List<String> paths, {
    required String archiveName,
    required String format,
    required int compressionLevel,
    required bool deleteSource,
    String? password,
    int? splitSizeMB,
    bool separateArchives = false,
  }) async {
    final destFolder = currentPath;
    selectedPaths.clear();
    notifyListeners();
    final stage = await _newStageDir('archive');
    if (!context.mounted) return _dropStage(stage);
    final landed = <String, String>{};
    final ok = await _withProgress(
        context, () => _transferRemote(paths, stage.path, isCut: false, quiet: true, landed: landed));
    if (!ok || !context.mounted) return _dropStage(stage);
    final staged = paths.map((x) => landed[x] ?? p.join(stage.path, p.basename(x))).toList();
    // Archives in a folder of their own: next to the staged copies, one named
    // like the archive (backup.zip) would make it "backup (2).zip"
    final out = await _newStageDir('archive_out');
    if (!context.mounted) {
      _dropStage(stage);
      return _dropStage(out);
    }
    final archive = p.join(out.path, '$archiveName.$format');
    try {
      await BackgroundArchiveService.instance.startCompression(
        context: context,
        sourcePaths: staged,
        destinationPath: archive,
        format: format,
        level: compressionLevel,
        deleteSource: false,
        password: password,
        splitSizeMB: splitSizeMB,
        separateArchives: separateArchives,
        listFor: [...paths, destFolder],
        listDest: destFolder,
        onCancelled: () {
          _dropStage(stage);
          _dropStage(out);
        },
        onComplete: (success, hidden) async {
          _dropStage(stage); // the downloaded originals are in the archive now
          try {
            if (!success) return;
            // (The screen may be gone, also if the job was hidden and brought back
            // from another one: the upload still has to happen, without a dialog)
            if (!context.mounted) hidden = true;
            // Everything the job wrote: one archive, split parts or one per item
            final made = out.listSync().whereType<File>().map((f) => f.path).toList();
            if (made.isEmpty) return;
            final up = await _withProgress(
                context, () => _transferRemote(made, destFolder, isCut: false, quiet: true, hideable: true, startHidden: hidden),
                dialog: !hidden);
            if (up && deleteSource) await _deleteRemotePaths(paths);
            if (up) _notifyRemote('Archive saved to ${RemotePaths.display(destFolder)}');
            if (currentPath == destFolder) await loadDirectory(currentPath, showLoading: false);
          } finally {
            _dropStage(out);
          }
        },
      );
    } catch (_) {
      // Failed to start: no hook will run
      _dropStage(stage);
      _dropStage(out);
      rethrow;
    }
  }

  /// Extract a network archive: download it, extract in the cache and upload the
  /// result (or extract straight to a local folder typed into the dialog).
  Future<void> _extractRemoteArchive(BuildContext context, String path) async {
    final local = await localPathFor(context, path);
    if (local == null || !context.mounted) return;
    final suggested = p.join(p.dirname(path), _extractFolderName(path));
    final res = await ExtractArchiveDialog.show(
      context,
      archiveName: p.basename(path),
      defaultDestDir: RemotePaths.display(suggested),
    );
    if (res == null || !context.mounted) return;
    final typed = res.destinationDir.trim();
    final remoteDest = RemotePaths.isRemote(typed)
        ? typed
        : typed.contains('://')
            ? RemotePaths.parseDisplay(typed)
            : null;
    if (typed.contains('://') && remoteDest == null) {
      _notifyRemote('No saved connection for $typed');
      return;
    }
    if (remoteDest == null) {
      // A local folder: extract the downloaded copy there directly
      await BackgroundArchiveService.instance.startExtraction(
        context: context,
        archivePath: local,
        destinationDir: typed,
        password: res.password,
        listFor: [path, typed],
      );
      return;
    }
    final stage = await _newStageDir('extract');
    final out = p.join(stage.path, p.basename(remoteDest));
    if (!context.mounted) return _dropStage(stage);
    try {
      await BackgroundArchiveService.instance.startExtraction(
        context: context,
        archivePath: local,
        destinationDir: out,
        password: res.password,
        listFor: [path, remoteDest],
        listDest: p.dirname(remoteDest),
        onCancelled: () => _dropStage(stage),
        onComplete: (success, hidden) async {
          try {
            if (!success) return;
            if (!context.mounted) hidden = true; // (as for Compress)
            final up = await _withProgress(
                context,
                () => _transferRemote([out], p.dirname(remoteDest),
                    isCut: false, quiet: true, hideable: true, startHidden: hidden),
                dialog: !hidden);
            if (up) _notifyRemote('Extracted to ${RemotePaths.display(p.dirname(remoteDest))}');
            await loadDirectory(currentPath, showLoading: false);
          } finally {
            // Uploaded, failed or cancelled: the extracted copy goes
            _dropStage(stage);
          }
        },
      );
    } catch (_) {
      _dropStage(stage); // failed to start: no hook will run
      rethrow;
    }
  }

  bool _sameSmbShareOrNotSmb(String a, String b) {
    if (RemotePaths.connectionFor(a)?.type != 'LAN/SMB') return true;
    String share(String x) => RemotePaths.remotePath(x).split('/').firstWhere((e) => e.isNotEmpty, orElse: () => '');
    return share(a).isNotEmpty && share(a) == share(b);
  }

  /// Lists every file and folder under [dir] (local or remote), relative paths.
  /// [forMove]: throws if anything in [dir] can't be moved as copy + delete
  /// (left out of a listing, a link, a Google Docs export): checked before
  /// anything is copied, the original stays whole.
  Future<void> _walk(String dir, String rel, List<_TransferItem> out, {Future<void>? abort, bool forMove = false}) async {
    if (RemotePaths.isRemote(dir)) {
      final list = await _listRemote(dir, abort: abort);
      if (forMove) {
        final why = await _remote(dir, (c, rp) async => c.moveProblem(rp), abort: abort);
        if (why != null) throw Exception(why);
      }
      for (final c in list) {
        final r = rel.isEmpty ? c.name : p.join(rel, c.name);
        // Google Drive's Trash folder (My Drive's top): not part of a copy of it
        if (c.isDirectory &&
            RemotePaths.connectionFor(c.path)?.type == 'GDrive' &&
            RemotePaths.remotePath(c.path) == '/${GoogleDriveClient.trashName}') {
          continue;
        }
        if (c.isDirectory) {
          out.add(_TransferItem(r, true, 0));
          await _walk(c.path, r, out, abort: abort, forMove: forMove);
        } else {
          out.add(_TransferItem(r, false, c.size));
        }
      }
      return;
    }
    await for (final e in Directory(dir).list(recursive: true, followLinks: false)) {
      final r = p.relative(e.path, from: dir);
      if (forMove && e is Link) {
        throw Exception('"${p.basename(dir)}" holds a link (${p.basename(e.path)}), which can\'t be moved there');
      }
      if (e is Directory) {
        out.add(_TransferItem(rel.isEmpty ? r : p.join(rel, r), true, 0));
      } else if (e is File) {
        out.add(_TransferItem(rel.isEmpty ? r : p.join(rel, r), false, e.lengthSync()));
      }
    }
    // Parents before children so folders exist before their files are copied.
    out.sort((a, b) => a.rel.split('/').length.compareTo(b.rel.split('/').length));
  }

  /// Size of every file in [path] (folders: -1), keyed by relative path ('' for
  /// a file itself). Local or network.
  Future<Map<String, int>> _treeSizes(String path, bool isDir, {Future<void>? abort}) async {
    if (!isDir) {
      if (!RemotePaths.isRemote(path)) return {'': File(path).lengthSync()};
      final list = await _listRemote(p.dirname(path), abort: abort);
      // (Some servers change the case of a name)
      final f = list.where((f) => f.path == path).firstOrNull ??
          list.where((f) => f.path.toLowerCase() == path.toLowerCase()).singleOrNull;
      return {'': f == null || f.isDirectory ? -2 : f.size};
    }
    final items = <_TransferItem>[];
    await _walk(path, '', items, abort: abort);
    return {for (final i in items) i.rel: i.isDir ? -1 : i.size};
  }

  Future<void> _mkdirAny(String path, {Future<void>? abort}) async {
    if (RemotePaths.isRemote(path)) {
      await _remote(path, (c, rp) => c.createDirectory(rp), abort: abort);
    } else {
      await Directory(path).create(recursive: true);
    }
  }

  Future<void> _copyFileAny(String src, String dest, void Function(double) onProgress, String tempDir,
      {Future<void>? abort}) async {
    final srcRemote = RemotePaths.isRemote(src);
    final destRemote = RemotePaths.isRemote(dest);
    if (srcRemote && !destRemote) {
      // Into a part file, renamed when complete: a failed or cancelled download
      // leaves no truncated file under the real name (nor replaces an old one)
      final part = _partFile(dest);
      try {
        await _remote(src, (c, rp) => c.downloadFile(rp, part.path, onProgress),
            lane: RemoteLane.download, abort: abort);
      } catch (_) {
        try {
          await part.delete();
        } catch (_) {}
        // A cancelled download can still be running until its session closes
        // (and create the file after this): once more a bit later
        Future.delayed(const Duration(seconds: 30), () => part.delete().catchError((_) => part));
        rethrow;
      }
      // The server's modification time, as a local copy keeps it
      final modified = _remoteInfo[src]?.modified;
      if (modified != null && modified.millisecondsSinceEpoch > 0) {
        try {
          part.setLastModifiedSync(modified);
        } catch (_) {}
      }
      try {
        await part.rename(dest);
      } catch (_) {
        try {
          await part.delete();
        } catch (_) {}
        rethrow;
      }
    } else if (!srcRemote && destRemote) {
      await _uploadNew(src, dest, onProgress: onProgress, abort: abort);
    } else if (srcRemote && destRemote) {
      final tmp = p.join(tempDir, 'xfer_${DateTime.now().microsecondsSinceEpoch}_${p.basename(src)}');
      try {
        await _remote(src, (c, rp) => c.downloadFile(rp, tmp, (f) => onProgress(f / 2)),
            lane: RemoteLane.download, abort: abort);
        await _uploadNew(tmp, dest, onProgress: (f) => onProgress(0.5 + f / 2), abort: abort);
      } finally {
        try {
          await File(tmp).delete();
        } catch (_) {}
      }
    } else {
      await File(src).copy(dest);
      onProgress(1);
    }
  }

  Future<void> moveItem(BuildContext context, String sourcePath, String destFolderPath, {bool showToast = true}) async {
    if (RemotePaths.isRemote(sourcePath) || RemotePaths.isRemote(destFolderPath)) {
      // (No progress dialog here, so nothing to hide)
      await _transferRemote([sourcePath], destFolderPath, isCut: true, hideable: false, dialog: false);
      await loadDirectory(currentPath, showLoading: false);
      return;
    }
    final name = p.basename(sourcePath);
    var destPath = p.join(destFolderPath, name);

    if (_canonical(p.dirname(sourcePath)) == _canonical(destFolderPath) ||
        (FileSystemEntity.isDirectorySync(sourcePath) && _isIntoItself(sourcePath, destFolderPath))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cannot move a folder inside itself or same location')),
      );
      return;
    }
    // Something of that name there already: keep both (it was replaced, and
    // folders merged, without asking)
    if (FileSystemEntity.typeSync(destPath, followLinks: false) != FileSystemEntityType.notFound) {
      destPath = _getUniquePath(destPath, FileSystemEntity.isDirectorySync(sourcePath));
    }

    // Ensure destination parent directory exists recursively
    final destDir = Directory(destFolderPath);
    if (!destDir.existsSync()) {
      await destDir.create(recursive: true);
    }

    activeTab.isLoading = true;
    notifyListeners();

    // Operations list (no figure to show: a plain file system copy)
    final entry = OperationsTracker.instance.add(
      kind: OperationKind.move,
      name: p.basename(sourcePath),
      destination: displayLocation(destFolderPath),
      storages: () => {storageKeyFor(sourcePath), storageKeyFor(destFolderPath)},
      started: true,
    );
    try {
      final isDir = FileSystemEntity.isDirectorySync(sourcePath);
      if (isRestrictedPath(sourcePath) || isRestrictedPath(destFolderPath)) {
        // (Seen through root / Shizuku: the app itself may not see what's there)
        final rootIsDir = await RootShizukuService.isDirectory(sourcePath, useRoot: activeTab.useRootMode);
        destPath = await RootShizukuService.uniquePath(destPath, rootIsDir, useRoot: activeTab.useRootMode);
        await RootShizukuService.moveItem(sourcePath, destPath, useRoot: activeTab.useRootMode);
      } else {
        if (isDir) {
          final sourceDir = Directory(sourcePath);
          final destDir = Directory(destPath);
          try {
            await sourceDir.rename(destPath);
          } catch (e) {
            // Another volume: copy, and delete the original only if all of it
            // arrived (same files, same sizes)
            await destDir.create(recursive: true);
            try {
              final linksLeft = await _copyDirectory(sourceDir, destDir);
              if (linksLeft > 0) {
                throw Exception('$linksLeft link${linksLeft == 1 ? '' : 's'} to folders inside can\'t be '
                    'made there; the original was kept');
              }
              final have = await _treeSizes(sourcePath, true);
              final got = await _treeSizes(destPath, true);
              if (have.entries.any((e) => got[e.key] != e.value)) {
                throw Exception('the copy differs from the original; the original was kept');
              }
            } catch (_) {
              await _dropPartialCopy(destDir);
              rethrow;
            }
            await sourceDir.delete(recursive: true);
          }
        } else {
          final sourceFile = File(sourcePath);
          final destFile = File(destPath);
          try {
            await sourceFile.rename(destPath);
          } catch (e) {
            final size = sourceFile.lengthSync();
            await _copyPlain(sourceFile, destPath);
            _checkCopied(destFile, size, sourceFile);
            await sourceFile.delete();
          }
        }
      }
      
      if (showToast) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Moved $name successfully')),
        );
      }
    } catch (e) {
      debugPrint('Error moving item: $e');
      // (Always: without the toast a failed drag and drop said nothing)
      _notifyRemote('Couldn\'t move "$name": ${_errorText(e)}');
    } finally {
      OperationsTracker.instance.remove(entry);
    }

    await loadDirectory(currentPath, showLoading: false, clearCache: true);
  }

  /// Returns how many links inside were left out (links to folders where no
  /// links can be made).
  Future<int> _copyDirectory(Directory source, Directory destination) async {
    var linksLeft = 0;
    // (Links not followed: copied as links, so a link to a parent can't loop)
    await for (var entity in source.list(recursive: false, followLinks: false)) {
      final target = p.join(destination.absolute.path, p.basename(entity.path));
      if (entity is Directory) {
        final newDirectory = Directory(target);
        await newDirectory.create();
        linksLeft += await _copyDirectory(entity.absolute, newDirectory);
      } else if (entity is File) {
        await _copyPlain(entity, target);
      } else if (entity is Link) {
        try {
          await Link(target).create(await entity.target());
        } catch (_) {
          // No links there (shared storage, SD cards): a link to a file is
          // copied as that file; one to a folder is left out
          if (await FileSystemEntity.isFile(entity.path)) {
            await _copyPlain(File(entity.path), target);
          } else {
            linksLeft++;
          }
        }
      }
    }
    return linksLeft;
  }

  /// Removes a folder copy that failed midway (always a new, unique name).
  Future<void> _dropPartialCopy(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// Copies [src] to [dest] through a part file (no half-written file under the
  /// real name), keeping its modification time.
  Future<void> _copyPlain(File src, String dest) async {
    final part = _partFile(dest);
    try {
      await src.copy(part.path);
      try {
        await part.setLastModified(await src.lastModified());
      } catch (_) {}
      await part.rename(dest);
    } catch (_) {
      try {
        await part.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> copyItem(BuildContext context, String sourcePath, String destFolderPath, {bool showToast = true}) async {
    if (RemotePaths.isRemote(sourcePath) || RemotePaths.isRemote(destFolderPath)) {
      await _transferRemote([sourcePath], destFolderPath, isCut: false, hideable: false, dialog: false);
      await loadDirectory(currentPath, showLoading: false);
      return;
    }
    final name = p.basename(sourcePath);
    var destPath = p.join(destFolderPath, name);
    final srcIsDir = FileSystemEntity.isDirectorySync(sourcePath);

    if (srcIsDir && _isIntoItself(sourcePath, destFolderPath)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cannot copy a folder inside itself')),
      );
      return;
    }
    // Something of that name there already (or the source itself, written
    // another way): keep both. It was deleted, and folders merged, unasked
    destPath = _getUniquePath(destPath, srcIsDir);

    // Ensure destination parent directory exists recursively
    final destDir = Directory(destFolderPath);
    if (!destDir.existsSync()) {
      await destDir.create(recursive: true);
    }

    activeTab.isLoading = true;
    notifyListeners();

    // Operations list (no figure to show: a plain file system copy)
    final entry = OperationsTracker.instance.add(
      kind: OperationKind.copy,
      name: p.basename(sourcePath),
      destination: displayLocation(destFolderPath),
      storages: () => {storageKeyFor(sourcePath), storageKeyFor(destFolderPath)},
      started: true,
    );
    try {
      final isDir = FileSystemEntity.isDirectorySync(sourcePath);
      if (isRestrictedPath(sourcePath) || isRestrictedPath(destFolderPath)) {
        final rootIsDir = await RootShizukuService.isDirectory(sourcePath, useRoot: activeTab.useRootMode);
        destPath = await RootShizukuService.uniquePath(destPath, rootIsDir, useRoot: activeTab.useRootMode);
        await RootShizukuService.copyItem(sourcePath, destPath, useRoot: activeTab.useRootMode);
      } else {
        if (isDir) {
          final sourceDir = Directory(sourcePath);
          final destDir = Directory(destPath);
          await destDir.create(recursive: true);
          try {
            final linksLeft = await _copyDirectory(sourceDir, destDir);
            if (linksLeft > 0) {
              _notifyRemote('$linksLeft link${linksLeft == 1 ? '' : 's'} to folders inside "$name" '
                  '${linksLeft == 1 ? 'was' : 'were'} not copied: links can\'t be made there');
              showToast = false;
            }
          } catch (_) {
            await _dropPartialCopy(destDir);
            rethrow;
          }
        } else {
          await _copyPlain(File(sourcePath), destPath);
        }
      }
      
      if (showToast) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Copied $name successfully')),
        );
      }
    } catch (e) {
      debugPrint('Error copying item: $e');
      // (Always: without the toast a failed drag and drop said nothing)
      _notifyRemote('Couldn\'t copy "$name": ${_errorText(e)}');
    } finally {
      OperationsTracker.instance.remove(entry);
    }

    await loadDirectory(currentPath, showLoading: false, clearCache: true);
  }
}


class FileOperationProgress {
  final int totalFiles;
  final int currentFileIndex;
  final String currentFileName;
  final double percentage; // 0.0 to 1.0
  final double speedMBs; // MB/s
  final Duration eta;
  final int totalBytes;
  final int bytesProcessed;

  FileOperationProgress({
    required this.totalFiles,
    required this.currentFileIndex,
    required this.currentFileName,
    required this.percentage,
    required this.speedMBs,
    required this.eta,
    required this.totalBytes,
    required this.bytesProcessed,
  });
}

class _TransferItem {
  /// Path relative to the copied folder ('' = the item itself).
  final String rel;
  final bool isDir;
  final int size;
  _TransferItem(this.rel, this.isDir, this.size);
}

class _TransferJob {
  final String src;
  String dest;
  final bool isDir;

  /// Replace chosen: the file this one's copy then takes the place of
  String? replaces;
  final List<_TransferItem> items = [];

  /// Into phone storage, or from Google Drive: each item's path there (rel →
  /// rel with the characters phone storage refuses replaced, Google Docs
  /// files named as their exports, unique in its folder)
  Map<String, String>? safeRels;
  _TransferJob(this.src, this.dest, this.isDir);

  String destRel(String rel) => safeRels?[rel] ?? rel;
}

/// What a cached network file copy was when downloaded (or last uploaded).
class _CacheBase {
  final String remotePath; // virtual path of the network file
  final int size; // on the server
  final int modifiedMs; // on the server; 0 = unknown
  final int localSize;
  final int localMs; // the copy's mtime then
  final bool sending; // an upload over the server's file began and hasn't finished
  // A newer local cache file of the same network file is the one in use; this
  // one is kept only for edits still made to it (something had it open)
  final bool superseded;
  // Google Drive: the file's ID (stays the same when it's renamed or moved
  // elsewhere: an edit can follow it)
  final String? driveId;
  // Google Drive: the MD5 of the server's content then (what an unedited
  // local cache file holds): tells a rename (new time, same content) from an
  // edit there without reading the file
  final String? md5;
  // Its connection was removed or changed (another server or account), by
  // Unmount, a settings restore or a Google account switch: an edit to it is
  // never uploaded (it could land on the wrong server); it can only be saved
  // elsewhere or discarded. Also superseded, so nothing else uses it
  final bool stranded;
  const _CacheBase({
    required this.remotePath,
    required this.size,
    required this.modifiedMs,
    required this.localSize,
    required this.localMs,
    this.sending = false,
    this.superseded = false,
    this.driveId,
    this.md5,
    this.stranded = false,
  });

  _CacheBase _with({
    String? path,
    bool? sending,
    bool? superseded,
    int? size,
    int? modifiedMs,
    int? localSize,
    int? localMs,
    String? driveId,
    String? md5,
    bool dropMd5 = false,
    bool? stranded,
  }) =>
      _CacheBase(
          remotePath: path ?? remotePath,
          size: size ?? this.size,
          modifiedMs: modifiedMs ?? this.modifiedMs,
          localSize: localSize ?? this.localSize,
          localMs: localMs ?? this.localMs,
          sending: sending ?? this.sending,
          superseded: superseded ?? this.superseded,
          driveId: driveId ?? this.driveId,
          md5: dropMd5 ? null : (md5 ?? this.md5),
          stranded: stranded ?? this.stranded);

  _CacheBase asSending() => _with(sending: true);
  _CacheBase asSuperseded() => _with(superseded: true);

  /// The server's file was replaced by another: superseded, and an unknown
  /// server size and content, so an edit to it always counts as a conflict.
  _CacheBase replaced() => _with(superseded: true, size: -1, sending: false, dropMd5: true);
  _CacheBase movedTo(String path) => _with(path: path);
  _CacheBase withDriveId(String id) => _with(driveId: id);

  /// The same local cache file, found to be the server's current version
  /// (only its time changed there: Google Drive, renamed).
  _CacheBase rebased({required int modifiedMs, required int localMs, required String md5}) =>
      _with(modifiedMs: modifiedMs, localMs: localMs, md5: md5, sending: false);

  // ('o': the key from when the field was called origin; kept so saved records load)
  Map<String, dynamic> toJson() => {
        'o': remotePath,
        's': size,
        'm': modifiedMs,
        'ls': localSize,
        'lm': localMs,
        if (sending) 'u': 1,
        if (superseded) 'x': 1,
        if (driveId != null) 'i': driveId,
        if (md5 != null) 'h': md5,
        if (stranded) 'z': 1,
      };

  factory _CacheBase.fromJson(Map<String, dynamic> j) => _CacheBase(
        remotePath: j['o'] as String,
        size: (j['s'] as num).toInt(),
        modifiedMs: (j['m'] as num).toInt(),
        localSize: (j['ls'] as num).toInt(),
        localMs: (j['lm'] as num).toInt(),
        sending: j['u'] == 1,
        superseded: j['x'] == 1,
        driveId: j['i'] as String?,
        md5: j['h'] as String?,
        stranded: j['z'] == 1,
      );
}

/// One copy / move (its progress dialog, or notification once hidden).
class _TransferRun {
  final bool hideable;
  final bool isCut;
  final int notificationId = ProgressNotifications.newId();
  bool hidden = false;
  bool wasHidden = false; // Hide was pressed at some point (it may be shown again by now)
  bool cancelled = false;

  /// Cancelled in the "already exists" dialog, before anything was copied:
  /// the paste can be tried again (the clipboard is put back).
  bool cancelledAtAsk = false;

  /// Sources already moved while later items were still being asked about
  /// (a move within one server: a rename, done at once).
  final Set<String> doneInline = {};
  final Completer<void> _abort = Completer<void>();

  /// Completes at Cancel: its pending network call stops (RemoteSessions.run).
  Future<void> get aborted => _abort.future;

  void cancel() {
    cancelled = true;
    if (!_abort.isCompleted) _abort.complete();
  }

  bool finished = false;
  int lastPct = -1;
  FileOperationProgress? last; // latest progress once hidden
  VoidCallback? onHide;

  /// Counted in the background service (once, from its first Hide to its end).
  bool _holdsWork = false;
  void holdWork() {
    if (_holdsWork || finished) return;
    _holdsWork = true;
    ProgressNotifications.beginWork();
  }

  void releaseWork() {
    if (!_holdsWork) return;
    _holdsWork = false;
    ProgressNotifications.endWork();
  }
  _TransferRun({required this.hideable, required this.isCut});
}

/// An edit to a local cache file that isn't on the server yet.
class UnsentEdit {
  final String local;
  final String remotePath; // where it goes
  final DateTime saved; // when the edit was saved on the phone
  final String? error; // last upload error (this run of the app)
  // An upload of it was cut short: the server's file is incomplete
  final bool partial;
  // Its connection was removed or now points elsewhere: can't be uploaded
  final bool stranded;
  const UnsentEdit(
      {required this.local,
      required this.remotePath,
      required this.saved,
      this.error,
      this.partial = false,
      this.stranded = false});
}
