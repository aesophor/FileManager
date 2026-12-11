import '../../services/folder_share_service.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:mime/mime.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:flutter_avif/flutter_avif.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../providers/file_manager_provider.dart';
import '../../providers/media_provider.dart';
import '../../services/save_copy_service.dart';
import '../../services/remote/on_phone_files.dart';
import '../widgets/file_action_dialogs.dart';
import '../widgets/info_dialog.dart';
import '../../services/preferences_service.dart';
import '../widgets/context_menu.dart';

final Uint8List _kTransparentImage = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class ImageViewerScreen extends StatefulWidget {
  final String imagePath;
  final List<String>? siblingPaths;
  final List<AssetEntity>? siblingAssets;
  final List<dynamic>? siblingItems;
  final String? initialAssetId;

  const ImageViewerScreen({
    super.key,
    required this.imagePath,
    this.siblingPaths,
    this.siblingAssets,
    this.siblingItems,
    this.initialAssetId,
  });

  @override
  State<ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends State<ImageViewerScreen> {
  late PageController _pageController;
  List<String> _imageList = [];
  final Map<int, File?> _fileCache = {};

  /// Images of a folder on this phone (Termux), read in place (no copy), by
  /// path. A failed read is kept as empty (shows "Failed to load image").
  final Map<String, Uint8List> _inPlace = {};
  final Set<String> _inPlaceLoading = {};

  void _loadInPlace(String path) {
    if (_inPlace.containsKey(path) || !_inPlaceLoading.add(path)) return;
    OnPhoneFiles.read(path).then((b) => b, onError: (_) => Uint8List(0)).then((bytes) {
      _inPlaceLoading.remove(path);
      // Swiped on meanwhile (reads wait for each other): not kept, or a
      // fast swipe through large photos would hold them all
      if (mounted && _nearCurrent(path)) setState(() => _inPlace[path] = bytes);
    });
  }

  /// [path] is the image shown or one beside it.
  bool _nearCurrent(String path) {
    for (var i = _currentIndex - 1; i <= _currentIndex + 1; i++) {
      if (i >= 0 && i < _imageList.length && _imageList[i] == path) return true;
    }
    return false;
  }
  int _currentIndex = 0;
  bool _showUI = true;
  bool _isZoomed = false;
  late List<dynamic>? _siblingItems = widget.siblingItems?.toList();
  late List<AssetEntity>? _siblingAssets = widget.siblingAssets?.toList();

  static const _nativeChannel = MethodChannel('dev.aesophor.filemanager/root_shizuku');
  late final FileManagerProvider _fileManager = context.read<FileManagerProvider>();

  @override
  void initState() {
    super.initState();
    _fileManager; // resolve the provider while the context is active (used again in dispose)
    _findSiblings();
    _pageController = PageController(initialPage: _currentIndex);
    _preloadAdjacent(_currentIndex);
  }

  void _findSiblings() {
    if (_siblingItems != null && _siblingItems!.isNotEmpty) {
      _currentIndex = _siblingItems!.indexWhere((e) {
        if (e is AssetEntity) return e.id == widget.initialAssetId;
        if (e is FileSystemEntity) return e.path == widget.imagePath;
        return false;
      });
      if (_currentIndex == -1) _currentIndex = 0;
      return;
    }

    if (_siblingAssets != null && _siblingAssets!.isNotEmpty) {
      _currentIndex = _siblingAssets!.indexWhere((e) => e.id == widget.initialAssetId);
      if (_currentIndex == -1) _currentIndex = 0;
      return;
    }

    if (widget.siblingPaths != null && widget.siblingPaths!.isNotEmpty) {
      _imageList = widget.siblingPaths!.toList();
      _currentIndex = _imageList.indexOf(widget.imagePath);
      if (_currentIndex == -1) _currentIndex = 0;
      return;
    }

    // A folder on this phone (Termux): its images as listed in the folder view
    if (OnPhoneFiles.handles(widget.imagePath)) {
      final dir = p.dirname(widget.imagePath);
      _imageList = [
        for (final f in _fileManager.currentFiles)
          if (!f.isDirectory &&
              p.dirname(f.path) == dir &&
              ((lookupMimeType(f.path)?.startsWith('image/') ?? false) || f.path.toLowerCase().endsWith('.avif')))
            f.path,
      ];
      _currentIndex = _imageList.indexOf(widget.imagePath);
      if (_currentIndex == -1) {
        _imageList.insert(0, widget.imagePath);
        _currentIndex = 0;
      }
      return;
    }

    try {
      final file = File(widget.imagePath);
      final parent = file.parent;
      final files = parent.listSync();
      final images = <String>[];
      for (final f in files) {
        if (f is File) {
          final mime = lookupMimeType(f.path);
          if ((mime != null && mime.startsWith('image/')) || f.path.toLowerCase().endsWith('.avif')) {
            images.add(f.path);
          }
        }
      }
      images.sort((a, b) => a.compareTo(b));
      _imageList = images;
      _currentIndex = _imageList.indexOf(widget.imagePath);
      if (_currentIndex == -1) {
        _imageList.insert(0, widget.imagePath);
        _currentIndex = 0;
      }
    } catch (_) {
      _imageList = [widget.imagePath];
      _currentIndex = 0;
    }
  }

  void _preloadAdjacent(int index) {
    if (_siblingItems == null && _siblingAssets == null) return;
    _loadAssetFile(index);
    _loadAssetFile(index - 1);
    _loadAssetFile(index + 1);
  }

  Future<void> _loadAssetFile(int index) async {
    final length = _siblingItems != null
        ? _siblingItems!.length
        : (_siblingAssets != null ? _siblingAssets!.length : 0);
    if (index < 0 || index >= length) return;
    if (_fileCache.containsKey(index) && _fileCache[index] != null) return;

    if (_siblingItems != null) {
      final item = _siblingItems![index];
      if (item is AssetEntity) {
        final file = await item.file;
        if (mounted && file != null) {
          setState(() {
            _fileCache[index] = file;
          });
        }
      } else if (item is FileSystemEntity) {
        setState(() {
          _fileCache[index] = File(item.path);
        });
      }
    } else if (_siblingAssets != null) {
      final asset = _siblingAssets![index];
      final file = await asset.file;
      if (mounted && file != null) {
        setState(() {
          _fileCache[index] = file;
        });
      }
    }
  }

  // ── Viewer actions (modelled on the Files by Google image viewer) ──

  /// Filesystem path of the image currently on screen, if known.
  String? _currentPath() {
    if (_siblingItems != null) {
      if (_currentIndex >= _siblingItems!.length) return null;
      final item = _siblingItems![_currentIndex];
      if (item is FileSystemEntity) return item.path;
      return _fileCache[_currentIndex]?.path;
    }
    if (_siblingAssets != null) return _fileCache[_currentIndex]?.path;
    if (_currentIndex < _imageList.length) return _imageList[_currentIndex];
    return null;
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
  }

  /// Drops the current image from the viewer (after delete / move); closes when none are left.
  void _removeCurrent() {
    final length = _siblingItems?.length ?? _siblingAssets?.length ?? _imageList.length;
    if (length <= 1) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      if (_siblingItems != null) {
        _siblingItems!.removeAt(_currentIndex);
      } else if (_siblingAssets != null) {
        _siblingAssets!.removeAt(_currentIndex);
      } else {
        _imageList.removeAt(_currentIndex);
      }
      _fileCache.clear(); // indices shifted
      if (_currentIndex >= length - 1) _currentIndex = length - 2;
    });
    _pageController.jumpToPage(_currentIndex);
    _preloadAdjacent(_currentIndex);
  }

  Future<void> _share() async {
    final path = _currentPath();
    if (path == null) return;
    // A folder on this phone (Termux): shared as from the folder view (a
    // temporary copy, deleted once File Manager is back in front)
    if (OnPhoneFiles.handles(path)) {
      await FolderShareService.sharePaths(context, [path]);
      return;
    }
    await FolderShareService.shareFiles([XFile(path)]);
  }

  Future<void> _delete() async {
    final path = _currentPath();
    if (path == null) return;
    // Same dialog (red Delete, Recycle Bin wording) as deleting from a folder
    final ok = await FileActionDialogs.showConfirmDialog(
      context,
      title: 'Delete Image',
      content: FileActionDialogs.deleteMessage([path]),
    );
    if (!ok || !mounted) return;
    // Honours the recycle bin setting
    await context.read<FileManagerProvider>().deleteFile(path);
    if (!mounted) return;
    _toast('Deleted ${p.basename(path)}');
    _removeCurrent();
  }

  Future<void> _nativeIntent(String action) async {
    final path = _currentPath();
    if (path == null) return;
    try {
      await _nativeChannel.invokeMethod('imageIntent', {
        'path': path,
        'action': action,
        // (A folder on this phone: the app gets the file itself, no copy)
        if (OnPhoneFiles.handles(path)) ...await OnPhoneFiles.intentArgs(path),
      });
    } catch (e) {
      _toast('No app available for this action');
    }
  }

  /// Copy or move the current image into a folder chosen with the built-in picker.
  Future<void> _copyOrMove({required bool move}) async {
    final path = _currentPath();
    if (path == null) return;
    final dest = await SaveCopyService.copyOrMoveTo(context, path, move: move);
    if (dest != null && move && mounted) _removeCurrent();
  }

  void _showInfo() {
    final path = _currentPath();
    if (path == null) return;
    InfoDialog.show(context, [path]);
  }

  void _onMenu(String value) {
    switch (value) {
      case 'use_as': _nativeIntent('attach'); break;
      case 'open_with': _nativeIntent('view'); break;
      case 'move': _copyOrMove(move: true); break;
      case 'copy': _copyOrMove(move: false); break;
      case 'info': _showInfo(); break;
    }
  }

  /// Tap toggles the viewer chrome; hiding it also hides the status bar
  /// (immersive), like the video player.
  void _toggleUI() {
    setState(() => _showUI = !_showUI);
    _applySystemUi();
  }

  void _applySystemUi() {
    if (!_showUI) {
      // Flag first: the app root re-applies normal system bars on rebuild unless immersive
      _fileManager.setImmersiveFullscreen(true);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      _restoreSystemUi();
    }
  }

  /// The app's normal system bars (respects "Hide Android Navigation Bar").
  void _restoreSystemUi() {
    _fileManager.setImmersiveFullscreen(false);
    if (PreferencesService.getHideNavigationBar()) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: [SystemUiOverlay.top]);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
    }
  }

  @override
  void dispose() {
    _restoreSystemUi();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final int totalCount = _siblingItems != null
        ? _siblingItems!.length
        : (_siblingAssets != null ? _siblingAssets!.length : _imageList.length);
    String currentTitle = 'Image';
    if (_siblingItems != null && _currentIndex < _siblingItems!.length) {
      final item = _siblingItems![_currentIndex];
      if (item is AssetEntity) {
        currentTitle = item.title ?? 'Image';
      } else if (item is FileSystemEntity) {
        currentTitle = item.path.split('/').last.split('\\').last;
      }
    } else if (_siblingAssets != null && _currentIndex < _siblingAssets!.length) {
      currentTitle = _siblingAssets![_currentIndex].title ?? 'Image';
    } else if (_imageList.isNotEmpty && _currentIndex < _imageList.length) {
      currentTitle = _imageList[_currentIndex].split('/').last.split('\\').last;
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        extendBodyBehindAppBar: true,
        appBar: _showUI 
            ? AppBar(
                backgroundColor: Colors.black.withValues(alpha: 0.55),
                elevation: 0,
                leading: Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 18),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                ),
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      currentTitle, 
                      style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold, letterSpacing: 0.3),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_currentIndex + 1} of $totalCount',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    tooltip: 'Share',
                    icon: const Icon(Icons.share_outlined, color: Colors.white),
                    onPressed: _share,
                  ),
                  IconButton(
                    tooltip: 'Delete',
                    icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                    onPressed: _delete,
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More options',
                    icon: const Icon(Icons.more_vert, color: Colors.white),
                    onSelected: _onMenu,
                    shape: ContextMenu.shape,
                    position: ContextMenu.position,
                    elevation: ContextMenu.elevation,
                    itemBuilder: (_) => [
                      ContextMenu.item('use_as', Icons.wallpaper, 'Use as'),
                      ContextMenu.item('open_with', Icons.open_in_new, 'Open with'),
                      ContextMenu.item('move', Icons.drive_file_move_outline, 'Move to'),
                      ContextMenu.item('copy', Icons.file_copy_outlined, 'Copy to'),
                      ContextMenu.item('info', Icons.info_outline, 'Info'),
                    ],
                  ),
                ],
              )
            : null,
        floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
        floatingActionButton: _showUI
            ? FloatingActionButton(
                tooltip: 'Edit',
                shape: const CircleBorder(),
                onPressed: () => _nativeIntent('edit'),
                child: const Icon(Icons.edit_outlined),
              )
            : null,
        body: Dismissible(
          key: const ValueKey('image_viewer_dismissible'),
          direction: _isZoomed ? DismissDirection.none : DismissDirection.vertical,
          onDismissed: (_) => Navigator.pop(context),
          dismissThresholds: const {
            DismissDirection.down: 0.2,
            DismissDirection.up: 0.2,
          },
          child: GestureDetector(
            onTap: () {
              _toggleUI();
            },
            child: PhotoViewGallery.builder(
              scrollPhysics: _isZoomed ? const NeverScrollableScrollPhysics() : const BouncingScrollPhysics(),
              pageController: _pageController,
              itemCount: totalCount,
              onPageChanged: (index) {
                setState(() {
                  _currentIndex = index;
                  // Images read in place: only this one and its neighbours stay
                  // in memory (swiping a folder of large photos)
                  // (A failed read is dropped too when its page is shown
                  // again: read once more)
                  _inPlace.removeWhere((k, v) => !_nearCurrent(k) || (v.isEmpty && index < _imageList.length && k == _imageList[index]));
                });
                _preloadAdjacent(index);
              },
              scaleStateChangedCallback: (state) {
                setState(() {
                  _isZoomed = state != PhotoViewScaleState.initial;
                });
              },
              builder: (context, index) {
                File? imgFile;
                Uint8List? thumbData;
                String tagKey = 'img_$index';

                if (_siblingItems != null) {
                  final item = _siblingItems![index];
                  if (item is AssetEntity) {
                    tagKey = item.id;
                    imgFile = _fileCache[index];
                    thumbData = ThumbnailCache.getCached(item.id);
                  } else if (item is FileSystemEntity) {
                    tagKey = item.path;
                    imgFile = File(item.path);
                  }
                } else if (_siblingAssets != null) {
                  final asset = _siblingAssets![index];
                  tagKey = asset.id;
                  imgFile = _fileCache[index];
                  thumbData = ThumbnailCache.getCached(asset.id);
                } else {
                  final path = _imageList[index];
                  tagKey = path;
                  if (OnPhoneFiles.handles(path)) {
                    _loadInPlace(path);
                  } else {
                    imgFile = File(path);
                  }
                }

                final bool isValidFile = imgFile != null && imgFile.existsSync() && imgFile.lengthSync() > 16;
                final bool isAvif = (imgFile?.path ?? tagKey).toLowerCase().endsWith('.avif');
                final inPlace = _inPlace[tagKey];

                final ImageProvider provider = isValidFile
                    ? (isAvif ? FileAvifImage(imgFile) : FileImage(imgFile)) as ImageProvider
                    : inPlace != null
                        // (Unreadable: empty, so it shows "Failed to load image")
                        ? (isAvif && inPlace.isNotEmpty ? MemoryAvifImage(inPlace) : MemoryImage(inPlace)) as ImageProvider
                        : (thumbData != null ? MemoryImage(thumbData) : MemoryImage(_kTransparentImage));

                return PhotoViewGalleryPageOptions(
                  imageProvider: provider,
                  initialScale: PhotoViewComputedScale.contained,
                  minScale: PhotoViewComputedScale.contained,
                  maxScale: PhotoViewComputedScale.covered * 4,
                  heroAttributes: PhotoViewHeroAttributes(tag: tagKey),
                  errorBuilder: (context, error, stackTrace) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.image_outlined, size: 64, color: Colors.white.withOpacity(0.5)),
                          const SizedBox(height: 16),
                          Text(
                            'Failed to load image',
                            style: TextStyle(color: Colors.white.withOpacity(0.7), fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    );
                  },
                  onTapUp: (context, details, controllerValue) {
                    _toggleUI();
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
