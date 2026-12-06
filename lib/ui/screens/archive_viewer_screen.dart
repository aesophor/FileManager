import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../../core/utils.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/archive_service.dart';
import '../../services/native_archive_service.dart';
import '../widgets/dialog_header.dart';
import 'internal_file_picker_screen.dart';

class ArchiveItem {
  final String name;
  final String fullPath;
  final bool isDirectory;
  final int size;

  ArchiveItem({
    required this.name,
    required this.fullPath,
    required this.isDirectory,
    required this.size,
  });
}

/// One stored item: from the Dart archive package ([file]) or libarchive ([index]).
class _Entry {
  /// Path inside the archive; folders end with '/'
  final String name;
  final bool isFile;
  final int size;
  final ArchiveFile? file;
  final int? index;

  const _Entry({required this.name, required this.isFile, required this.size, this.file, this.index});
}

class ArchiveViewerScreen extends StatefulWidget {
  final String archivePath;

  const ArchiveViewerScreen({super.key, required this.archivePath});

  @override
  State<ArchiveViewerScreen> createState() => _ArchiveViewerScreenState();
}

class _ArchiveViewerScreenState extends State<ArchiveViewerScreen> {
  /// Null until loaded or when the archive can't be read ([_loadError])
  List<_Entry>? _entries;
  String? _loadError;

  /// RAR / 7z / TAR.ZST go through native libarchive: read-only
  /// (decided once: for a .tar.zst it looks into the file)
  late final bool _isNative = NativeArchiveService.handles(widget.archivePath);

  /// Native list / extract calls still running; cancelled when the screen closes
  final Set<String> _nativeOps = {};
  String _currentInternalPath = '';
  bool _isLoading = true;
  final Set<String> _selectedInternalPaths = {};

  String _normalizePath(String path) {
    var name = path.replaceAll('\\', '/');
    while (name.startsWith('/')) {
      name = name.substring(1);
    }
    while (name.startsWith('./')) {
      name = name.substring(2);
    }
    return name;
  }

  String get _archiveName => p.basename(widget.archivePath);
  bool get isSelectionMode => _selectedInternalPaths.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadArchive();
  }

  @override
  void dispose() {
    // Don't keep unpacking a big solid RAR for a screen that's gone
    for (final id in _nativeOps) {
      NativeArchiveService.cancel(id);
    }
    super.dispose();
  }

  /// Runs a native call under a fresh operation id; with [cancelOnClose],
  /// [dispose] cancels it (listing, opening). Extracting and copying out were
  /// asked for, so they finish even if the screen is left.
  Future<T> _native<T>(Future<T> Function(String opId) call, {bool cancelOnClose = true}) async {
    final id = NativeArchiveService.newOperationId();
    if (cancelOnClose) _nativeOps.add(id);
    try {
      return await call(id);
    } finally {
      _nativeOps.remove(id);
    }
  }

  Future<void> _loadArchive() async {
    setState(() => _isLoading = true);
    List<_Entry>? entries;
    String? error;
    if (_isNative) {
      try {
        final list = await _native((id) => NativeArchiveService.list(widget.archivePath, operationId: id));
        entries = [
          for (final e in list)
            if (e.path.isNotEmpty)
              // Hard links read their data from the entry they point at
              _Entry(name: e.isDir ? '${e.path}/' : e.path, isFile: !e.isDir, size: e.size, index: e.dataIndex),
        ];
      } catch (e) {
        error = 'Could not read archive: $e';
      }
    } else {
      final arch = await ArchiveService.readArchive(widget.archivePath);
      if (arch == null) {
        error = 'Could not read archive';
      } else {
        entries = [
          for (final f in arch.files) _Entry(name: f.name, isFile: f.isFile, size: f.size, file: f),
        ];
      }
    }
    if (mounted) {
      setState(() {
        _entries = entries;
        _loadError = error;
        _isLoading = false;
        _selectedInternalPaths.clear();
      });
    }
  }

  /// Writes each entry to its output file (parent folders created, existing files replaced).
  Future<void> _writeEntries(List<(_Entry, String)> items, {bool cancelOnClose = false}) async {
    if (items.isEmpty) return;
    if (_isNative) {
      // One call: libarchive reads the archive once for all of them
      await _native(
        (id) => NativeArchiveService.extract(
          widget.archivePath,
          targets: [for (final (e, out) in items) (e.index!, out)],
          operationId: id,
        ),
        cancelOnClose: cancelOnClose,
      );
      return;
    }
    for (final (e, out) in items) {
      final f = File(out);
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(e.file!.content as List<int>);
    }
  }

  /// Files inside the folder [prefix] (ends with '/'), with their path below it.
  List<(_Entry, String)> _filesUnder(String prefix) => [
        for (final f in _entries ?? const <_Entry>[])
          if (f.isFile && _normalizePath(f.name).startsWith(prefix))
            (f, _normalizePath(f.name).substring(prefix.length)),
      ];

  _Entry _fileEntry(String internalPath) =>
      _entries!.firstWhere((f) => f.isFile && _normalizePath(f.name) == internalPath);

  void _showError(Object e) {
    if (e is ArchiveCancelledException || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
  }

  List<ArchiveItem> get _currentItems {
    if (_entries == null) return [];

    final Set<String> folders = {};
    final List<ArchiveItem> items = [];

    for (final f in _entries!) {
      final name = _normalizePath(f.name);
      if (name.isEmpty || name == _currentInternalPath) continue;

      if (name.startsWith(_currentInternalPath)) {
        final remaining = name.substring(_currentInternalPath.length);
        final parts = remaining.split('/');

        if (parts.length == 1 || (parts.length == 2 && parts[1].isEmpty)) {
          if (parts.length == 2 && parts[1].isEmpty) {
            final folderName = parts[0];
            if (!folders.contains(folderName)) {
              folders.add(folderName);
              items.add(ArchiveItem(
                name: folderName,
                fullPath: '$_currentInternalPath$folderName/',
                isDirectory: true,
                size: 0,
              ));
            }
          } else {
            items.add(ArchiveItem(
              name: parts[0],
              fullPath: name,
              isDirectory: false,
              size: f.size,
            ));
          }
        } else {
          final folderName = parts[0];
          if (!folders.contains(folderName)) {
            folders.add(folderName);
            items.add(ArchiveItem(
              name: folderName,
              fullPath: '$_currentInternalPath$folderName/',
              isDirectory: true,
              size: 0,
            ));
          }
        }
      }
    }

    items.sort((a, b) {
      if (a.isDirectory && !b.isDirectory) return -1;
      if (!a.isDirectory && b.isDirectory) return 1;
      return FileUtils.compareNatural(a.name, b.name);
    });

    return items;
  }

  void _toggleSelect(ArchiveItem item) {
    setState(() {
      if (_selectedInternalPaths.contains(item.fullPath)) {
        _selectedInternalPaths.remove(item.fullPath);
      } else {
        _selectedInternalPaths.add(item.fullPath);
      }
    });
  }

  Future<bool> _handlePop() async {
    if (_currentInternalPath.isNotEmpty) {
      final parts = _currentInternalPath.substring(0, _currentInternalPath.length - 1).split('/');
      if (parts.length <= 1) {
        setState(() => _currentInternalPath = '');
      } else {
        parts.removeLast();
        setState(() => _currentInternalPath = '${parts.join('/')}/');
      }
      return false;
    }
    return true;
  }

  Future<void> _openArchiveItem(ArchiveItem item) async {
    try {
      final fileObj = _fileEntry(item.fullPath);
      final tempDir = Directory.systemTemp.createTempSync('zip_preview');
      final tempFile = File(p.join(tempDir.path, item.name));
      // A file late in a big solid RAR / 7z can take a while to unpack
      if (_isNative) setState(() => _isLoading = true);
      try {
        await _writeEntries([(fileObj, tempFile.path)], cancelOnClose: true);
      } finally {
        if (_isNative && mounted) setState(() => _isLoading = false);
      }

      if (mounted) {
        final provider = context.read<FileManagerProvider>();
        await provider.openFile(context, tempFile.path);
      }
    } catch (e) {
      debugPrint('Error opening item: $e');
      _showError(e);
    }
  }

  Future<void> _extractItemOut(ArchiveItem item) async {
    final provider = context.read<FileManagerProvider>();
    final destDir = provider.currentPath;

    setState(() => _isLoading = true);

    try {
      if (!item.isDirectory) {
        await _writeEntries([(_fileEntry(item.fullPath), p.join(destDir, item.name))]);
      } else {
        Directory(p.join(destDir, item.name)).createSync(recursive: true);
        await _writeEntries([
          for (final (f, rel) in _filesUnder(item.fullPath)) (f, p.join(destDir, item.name, rel)),
        ]);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Extracted ${item.name} to ${p.basename(destDir)}')));
      }
      await provider.loadDirectory(destDir, showLoading: false);
    } catch (e) {
      debugPrint('Error extracting out: $e');
      _showError(e);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _copySelectedToClipboard({required bool isCut}) async {
    if (_selectedInternalPaths.isEmpty || _entries == null) return;
    setState(() => _isLoading = true);

    try {
      final tempDir = Directory.systemTemp.createTempSync('archive_clipboard');
      final List<String> physicalPaths = [];
      final toWrite = <(_Entry, String)>[];

      for (final internalPath in _selectedInternalPaths) {
        final isDir = internalPath.endsWith('/');
        if (!isDir) {
          final fileName = p.basename(internalPath);
          final physicalPath = p.join(tempDir.path, fileName);
          toWrite.add((_fileEntry(internalPath), physicalPath));
          physicalPaths.add(physicalPath);
        } else {
          final folderName = p.basename(internalPath.substring(0, internalPath.length - 1));
          final targetSubDir = Directory(p.join(tempDir.path, folderName));
          targetSubDir.createSync(recursive: true);
          physicalPaths.add(targetSubDir.path);
          for (final (f, rel) in _filesUnder(internalPath)) {
            toWrite.add((f, p.join(targetSubDir.path, rel)));
          }
        }
      }
      // One pass: a solid RAR / 7z is unpacked once instead of per file
      await _writeEntries(toWrite);
      if (!mounted) return;

      final provider = context.read<FileManagerProvider>();
      provider.setClipboard(
        physicalPaths,
        isCut: isCut,
        sourceArchive: isCut ? widget.archivePath : null,
        internalSourcePaths: isCut ? _selectedInternalPaths.toList() : null,
      );

      setState(() {
        _selectedInternalPaths.clear();
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${physicalPaths.length} item(s) copied to clipboard ✓')));
      }
    } catch (e) {
      debugPrint('Error copying to clipboard: $e');
      _showError(e);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _deleteSelectedInternalItems() async {
    if (_selectedInternalPaths.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: DialogHeader(title: 'Delete Selected Items', subtitle: 'Are you sure you want to delete precisely these ${_selectedInternalPaths.length} item(s) from the archive? This cannot be undone.', subtitleMaxLines: null),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    ) ?? false;

    if (confirm) {
      setState(() => _isLoading = true);
      final success = await ArchiveService.deleteItemsFromArchive(
        archivePath: widget.archivePath,
        internalPathsToDelete: _selectedInternalPaths.toList(),
      );

      _selectedInternalPaths.clear();
      await _loadArchive();

      if (mounted) {
        if (success) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Items deleted successfully ✓')));
        } else {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Failed to delete items')));
        }
      }
    }
  }

  Future<void> _addNewFile() async {
    final provider = context.read<FileManagerProvider>();
    final selectedPaths = await InternalFilePickerScreen.show(context, rootPath: provider.rootPath);

    if (selectedPaths != null && selectedPaths.isNotEmpty) {
      setState(() => _isLoading = true);
      int successCount = 0;

      for (final path in selectedPaths) {
        final type = FileSystemEntity.typeSync(path);
        if (type == FileSystemEntityType.directory) {
          final dir = Directory(path);
          final folderBaseName = p.basename(path);
          final entities = dir.listSync(recursive: true);

          for (final entity in entities) {
            if (entity is File) {
              final relPath = entity.path.substring(path.length + 1);
              final targetInternalPath = p.join(_currentInternalPath, folderBaseName, p.dirname(relPath)).replaceAll('\\', '/');
              final success = await ArchiveService.addFileToArchive(
                archivePath: widget.archivePath,
                filePathToAdd: entity.path,
                internalPath: targetInternalPath == '.' ? '' : '$targetInternalPath/',
              );
              if (success) successCount++;
            }
          }
        } else {
          final success = await ArchiveService.addFileToArchive(
            archivePath: widget.archivePath,
            filePathToAdd: path,
            internalPath: _currentInternalPath,
          );
          if (success) successCount++;
        }
      }

      await _loadArchive();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Successfully added $successCount item(s) into archive ✓'),
        ));
      }
    }
  }

  Future<void> _pasteFromClipboard() async {
    final provider = context.read<FileManagerProvider>();
    if (!provider.hasClipboard) return;

    setState(() => _isLoading = true);

    int count = 0;
    for (final path in provider.clipboardPaths) {
      final success = await ArchiveService.addFileToArchive(
        archivePath: widget.archivePath,
        filePathToAdd: path,
        internalPath: _currentInternalPath,
      );
      if (success) {
        count++;
        if (provider.isCut) {
          try {
            await File(path).delete();
          } catch (_) {}
        }
      }
    }

    provider.clearClipboard();
    await _loadArchive();

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pasted $count item(s) into archive ✓')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final provider = context.watch<FileManagerProvider>();
    final items = _currentItems;

    return PopScope(
      canPop: _currentInternalPath.isEmpty && !isSelectionMode,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        if (isSelectionMode) {
          setState(() => _selectedInternalPaths.clear());
        } else {
          await _handlePop();
        }
      },
      child: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        appBar: isSelectionMode
            ? AppBar(
                backgroundColor: theme.colorScheme.primaryContainer,
                leading: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _selectedInternalPaths.clear()),
                ),
                title: Text('${_selectedInternalPaths.length} selected', style: TextStyle(color: theme.colorScheme.onPrimaryContainer, fontWeight: FontWeight.bold, fontSize: 18)),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.content_copy),
                    tooltip: 'Copy',
                    onPressed: () => _copySelectedToClipboard(isCut: false),
                  ),
                  // RAR / 7z are read-only
                  if (!_isNative) ...[
                    IconButton(
                      icon: const Icon(Icons.content_cut),
                      tooltip: 'Cut',
                      onPressed: () => _copySelectedToClipboard(isCut: true),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      color: Colors.redAccent,
                      tooltip: 'Delete',
                      onPressed: _deleteSelectedInternalItems,
                    ),
                  ],
                  IconButton(
                    icon: const Icon(Icons.checklist),
                    tooltip: 'Select All',
                    onPressed: () {
                      setState(() {
                        for (final item in items) {
                          _selectedInternalPaths.add(item.fullPath);
                        }
                      });
                    },
                  ),
                ],
              )
            : AppBar(
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_archiveName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    if (_currentInternalPath.isNotEmpty)
                      Text('/$_currentInternalPath', style: TextStyle(fontSize: 12, color: theme.colorScheme.primary)),
                  ],
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    onPressed: _loadArchive,
                    tooltip: 'Refresh',
                  ),
                  if (items.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.checklist),
                      tooltip: 'Select All',
                      onPressed: () {
                        setState(() {
                          for (final item in items) {
                            _selectedInternalPaths.add(item.fullPath);
                          }
                        });
                      },
                    ),
                ],
              ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _entries == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_loadError ?? 'Could not read archive', textAlign: TextAlign.center),
                    ),
                  )
                : items.isEmpty
                    ? const Center(child: Text('Folder is empty'))
                    : ListView.builder(
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: items.length,
                        itemBuilder: (context, index) {
                          final item = items[index];
                          final isSelected = _selectedInternalPaths.contains(item.fullPath);
                          final iconColor = item.isDirectory ? theme.colorScheme.primary : FileUtils.getColorForFile(item.name, context);

                          return Card(
                            // Same sizing as the directory list (FileItem): follows the
                            // item padding and icon size settings
                            margin: EdgeInsets.symmetric(
                              horizontal: (16 * provider.itemPaddingMultiplier).clamp(4.0, 32.0),
                              vertical: (4 * provider.itemPaddingMultiplier).clamp(1.0, 16.0),
                            ),
                            color: isSelected ? theme.colorScheme.primaryContainer.withOpacity(0.4) : theme.colorScheme.surface,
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
                                if (isSelectionMode) {
                                  _toggleSelect(item);
                                } else if (item.isDirectory) {
                                  setState(() => _currentInternalPath = item.fullPath);
                                } else {
                                  _openArchiveItem(item);
                                }
                              },
                              onLongPress: () => _toggleSelect(item),
                              borderRadius: BorderRadius.circular(12),
                              child: Padding(
                                padding: EdgeInsets.all((12.0 * provider.itemPaddingMultiplier).clamp(4.0, 24.0)),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 48 * provider.iconScale,
                                      height: 48 * provider.iconScale,
                                      decoration: BoxDecoration(
                                        color: isSelected ? theme.colorScheme.primary : (item.isDirectory ? theme.colorScheme.primary.withOpacity(0.1) : iconColor.withOpacity(0.1)),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Icon(
                                        isSelected ? Icons.check_circle : (item.isDirectory ? FileUtils.getFolderIcon(context.watch<FileManagerProvider>().folderIconOption) : FileUtils.getIconForFile(item.name)),
                                        color: isSelected ? theme.colorScheme.onPrimary : iconColor,
                                        size: 28 * provider.iconScale,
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
                                              fontSize: 15 * (1 + (provider.iconScale - 1) * 0.3),
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          // Second line for every row (folders too) so heights match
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
                                    PopupMenuButton<String>(
                                      icon: const Icon(Icons.more_vert, size: 22),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                      position: PopupMenuPosition.under,
                                      elevation: 8,
                                      onSelected: (action) {
                                        if (action == 'extract') {
                                          _extractItemOut(item);
                                        }
                                      },
                                      itemBuilder: (context) => [
                                        PopupMenuItem(
                                          value: 'extract',
                                          child: Row(
                                            children: [
                                              Icon(Icons.file_download_outlined, size: 20, color: theme.colorScheme.primary),
                                              const SizedBox(width: 12),
                                              const Text('Extract to Current Folder', style: TextStyle(fontWeight: FontWeight.w500)),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
        floatingActionButton: _isNative || _entries == null
            ? null
            : provider.hasClipboard
            ? FloatingActionButton.extended(
                onPressed: _pasteFromClipboard,
                backgroundColor: theme.colorScheme.primaryContainer,
                foregroundColor: theme.colorScheme.onPrimaryContainer,
                icon: const Icon(Icons.file_download_outlined),
                label: Text('Paste Here (${provider.clipboardPaths.length})'),
              )
            : FloatingActionButton(
                onPressed: _addNewFile,
                tooltip: 'Add File',
                child: const Icon(Icons.add),
              ),
      ),
    );
  }
}
