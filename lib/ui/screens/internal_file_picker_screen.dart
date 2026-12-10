import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../../core/utils.dart';
import '../../models/file_item_model.dart';
import 'package:provider/provider.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/root_shizuku_service.dart';
import '../widgets/file_action_dialogs.dart';

class InternalFilePickerScreen extends StatefulWidget {
  final String rootPath;
  final bool pickDirectory;

  /// Destination mode (e.g. "Save Here"): pick the current folder only, with this
  /// button label and [title] instead of the folder-pinning wording.
  final String? confirmLabel;
  final String? title;

  /// Folder under [rootPath] to start in (if it exists), e.g. the last one picked.
  final String? initialPath;


  const InternalFilePickerScreen(
      {super.key, required this.rootPath, this.pickDirectory = false, this.confirmLabel, this.title, this.initialPath});

  static Future<List<String>?> show(BuildContext context,
      {required String rootPath, bool pickDirectory = false, String? confirmLabel, String? title, String? initialPath}) {
    return Navigator.push<List<String>>(
      context,
      MaterialPageRoute(
          builder: (_) => InternalFilePickerScreen(
              rootPath: rootPath,
              pickDirectory: pickDirectory,
              confirmLabel: confirmLabel,
              title: title,
              initialPath: initialPath)),
    );
  }

  @override
  State<InternalFilePickerScreen> createState() => _InternalFilePickerScreenState();
}

class _InternalFilePickerScreenState extends State<InternalFilePickerScreen> {
  late String _activeRootPath;
  late String _currentPath;
  bool _isLoading = true;
  List<FileItemModel> _items = [];
  final Set<String> _selectedPaths = {};
  final Map<String, double> _scrollOffsets = {};
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _activeRootPath = widget.rootPath;
    final start = widget.initialPath;
    _currentPath = start != null && p.isWithin(widget.rootPath, start) && Directory(start).existsSync()
        ? start
        : widget.rootPath;
    _scrollController.addListener(() {
      _scrollOffsets[_currentPath] = _scrollController.offset;
    });
    _loadDirectory(_currentPath);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadDirectory(String path) async {
    setState(() => _isLoading = true);

    try {
      final provider = context.read<FileManagerProvider>();
      final isRestricted = provider.isRestrictedPath(path);

      if (isRestricted) {
        final items = await RootShizukuService.listFiles(
          path,
          useRoot: provider.useRootMode,
          showHiddenFiles: provider.showHiddenFiles,
        );

        final folders = <FileItemModel>[];
        final files = <FileItemModel>[];

        for (var item in items) {
          if (item.isDirectory) {
            folders.add(item);
          } else if (!widget.pickDirectory) {
            files.add(item);
          }
        }

        folders.sort((a, b) => FileUtils.compareNatural(a.name, b.name));
        files.sort((a, b) => FileUtils.compareNatural(a.name, b.name));

        if (mounted) {
          setState(() {
            _currentPath = path;
            _items = [...folders, ...files];
            _isLoading = false;
          });

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scrollController.hasClients) {
              final offset = _scrollOffsets[_currentPath] ?? 0.0;
              _scrollController.jumpTo(offset);
            }
          });
        }
        return;
      }

      final dir = Directory(path);
      if (await dir.exists()) {
        _currentPath = path;
        final entities = await dir.list().toList();

        final folders = <FileItemModel>[];
        final files = <FileItemModel>[];

        final items = await Future.wait(entities.map((e) => FileItemModel.fromEntityAsync(e)));

        for (var item in items) {
          try {
            if (item.isDirectory) {
              folders.add(item);
            } else if (!widget.pickDirectory) {
              files.add(item);
            }
          } catch (_) {}
        }

        folders.sort((a, b) => FileUtils.compareNatural(a.name, b.name));
        files.sort((a, b) => FileUtils.compareNatural(a.name, b.name));

        if (mounted) {
          setState(() {
            _items = [...folders, ...files];
            _isLoading = false;
          });

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scrollController.hasClients) {
              final offset = _scrollOffsets[_currentPath] ?? 0.0;
              _scrollController.jumpTo(offset);
            }
          });
        }
        return;
      }
    } catch (e) {
      debugPrint('Error loading directory: $e');
    }

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<bool> _goBack() async {
    if (_currentPath == _activeRootPath || _currentPath == '/' || p.dirname(_currentPath) == _currentPath) {
      return false;
    }
    final parent = p.dirname(_currentPath);
    await _loadDirectory(parent);
    return true;
  }

  Future<void> _createFolder() async {
    final newFolderName = await FileActionDialogs.showTextInputDialog(
      context,
      title: 'Create Folder',
      hint: 'Enter folder name',
      actionText: 'Create',
    );
    if (newFolderName != null && newFolderName.isNotEmpty) {
      setState(() => _isLoading = true);
      try {
        final provider = context.read<FileManagerProvider>();
        final isRestricted = provider.isRestrictedPath(_currentPath);
        final targetPath = p.join(_currentPath, newFolderName);
        
        if (isRestricted) {
          await RootShizukuService.createFolder(
            _currentPath, 
            newFolderName, 
            useRoot: provider.useRootMode
          );
        } else {
          await Directory(targetPath).create();
        }
        
        await _loadDirectory(_currentPath);
      } catch (e) {
        debugPrint('Error creating folder in picker: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error creating folder: $e')),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    }
  }

  void _toggleSelect(String path) {
    setState(() {
      if (_selectedPaths.contains(path)) {
        _selectedPaths.remove(path);
      } else {
        _selectedPaths.add(path);
      }
    });
  }

  void _showStorageVolumeModal(BuildContext context) {
    try {
      HapticFeedback.mediumImpact();
    } catch (_) {}

    final theme = Theme.of(context);
    final provider = context.read<FileManagerProvider>();

    // Opened right at app start (Save File from another app): the volumes may
    // not be detected yet, so re-detect and update the list when they are
    unawaited(provider.refreshStorageVolumes());

    // Same look as the folder view's storage switcher (directory_screen.dart)
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => ListenableBuilder(
        listenable: provider,
        builder: (ctx, _) => SafeArea(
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
                    child: Text(
                      'Storage Volumes',
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 16),
                  ...provider.storageVolumes.map((vol) {
                    final isSelected = _activeRootPath == vol.path;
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
                          vol.isInternal
                              ? Icons.phone_android_outlined
                              : (vol.isUsb ? Icons.usb_rounded : Icons.sd_card_outlined),
                          color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                          size: 22,
                        ),
                      ),
                      title: Text(
                        vol.name,
                        style: TextStyle(
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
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
                      trailing: isSelected ? Icon(Icons.check_circle, color: theme.colorScheme.primary) : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          _activeRootPath = vol.path;
                          _selectedPaths.clear();
                        });
                        _loadDirectory(vol.path);
                      },
                    );
                  }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return PopScope(
      canPop: _currentPath == _activeRootPath || _currentPath == '/',
      onPopInvoked: (didPop) async {
        if (didPop) return;
        await _goBack();
      },
      child: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () async {
              if (!await _goBack()) {
                if (context.mounted) Navigator.pop(context, null);
              }
            },
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.title ?? (widget.pickDirectory ? 'Select Folders' : 'Select Files & Folders'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              Text(_currentPath, style: TextStyle(fontSize: 12, color: theme.colorScheme.primary)),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.create_new_folder_outlined),
              tooltip: 'Create Folder',
              onPressed: _createFolder,
            ),
            IconButton(
              icon: const Icon(Icons.sd_storage_rounded),
              tooltip: 'Select Storage',
              onPressed: () => _showStorageVolumeModal(context),
            ),
            if (_selectedPaths.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Clear Selection',
                onPressed: () => setState(() => _selectedPaths.clear()),
              ),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty
                ? const Center(child: Text('Folder is empty'))
                : ListView.builder(
                    controller: _scrollController,
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      // Same sizing as the directory list (FileItem)
                      final fm = context.read<FileManagerProvider>();
                      final pad = fm.itemPaddingMultiplier;
                      final scale = fm.iconScale;
                      final isSelected = _selectedPaths.contains(item.path);
                      final iconColor = item.isDirectory ? theme.colorScheme.primary : FileUtils.getColorForFile(item.name, context);

                      return Card(
                        margin: EdgeInsets.symmetric(
                          horizontal: (16 * pad).clamp(4.0, 32.0),
                          vertical: (4 * pad).clamp(1.0, 16.0),
                        ),
                        color: isSelected ? theme.colorScheme.primaryContainer.withOpacity(0.5) : theme.colorScheme.surface,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: isSelected ? theme.colorScheme.primary : theme.dividerColor.withOpacity(0.1),
                            width: isSelected ? 1.5 : 1.0,
                          ),
                        ),
                        child: InkWell(
                          onTap: () {
                            if (item.isDirectory) {
                              _loadDirectory(item.path);
                            } else {
                              _toggleSelect(item.path);
                            }
                          },
                          onLongPress: () => _toggleSelect(item.path),
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: EdgeInsets.all((12.0 * pad).clamp(4.0, 24.0)),
                            child: Row(
                              children: [
                                GestureDetector(
                                  onTap: () => _toggleSelect(item.path),
                                  child: Container(
                                    width: 48 * scale,
                                    height: 48 * scale,
                                    decoration: BoxDecoration(
                                      color: isSelected ? theme.colorScheme.primary : (item.isDirectory ? theme.colorScheme.primary.withOpacity(0.1) : iconColor.withOpacity(0.1)),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Icon(
                                      isSelected ? Icons.check_circle : (item.isDirectory ? FileUtils.getFolderIcon(context.read<FileManagerProvider>().folderIconOption) : FileUtils.getIconForFile(item.name)),
                                      color: isSelected ? theme.colorScheme.onPrimary : iconColor,
                                      size: 28 * scale,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.name,
                                        style: theme.textTheme.titleMedium?.copyWith(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15 * (1 + (scale - 1) * 0.3),
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      // Second line for folders too, so all rows are the same height
                                      ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          item.isDirectory ? 'Folder' : FileUtils.formatBytes(item.size, 2),
                                          style: theme.textTheme.bodySmall?.copyWith(
                                            color: theme.textTheme.bodySmall?.color?.withOpacity(0.6),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                Checkbox(
                                  value: isSelected,
                                  onChanged: (_) => _toggleSelect(item.path),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
        floatingActionButton: widget.confirmLabel != null
            ? FloatingActionButton.extended(
                onPressed: () => Navigator.pop(context, [_currentPath]),
                backgroundColor: theme.colorScheme.primary,
                foregroundColor: theme.colorScheme.onPrimary,
                icon: const Icon(Icons.save_alt),
                label: Text(widget.confirmLabel!),
              )
            : widget.pickDirectory
            ? _selectedPaths.isNotEmpty
                ? FloatingActionButton.extended(
                    onPressed: () => Navigator.pop(context, _selectedPaths.toList()),
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: Text('Select (${_selectedPaths.length})'),
                  )
                : FloatingActionButton.extended(
                    onPressed: () => Navigator.pop(context, [_currentPath]),
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Select This Folder'),
                  )
            : _selectedPaths.isNotEmpty
                ? FloatingActionButton.extended(
                    onPressed: () => Navigator.pop(context, _selectedPaths.toList()),
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    icon: const Icon(Icons.add),
                    label: Text('Add Selected (${_selectedPaths.length})'),
                  )
                : null,
      ),
    );
  }
}
