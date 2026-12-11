import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../core/utils.dart';
import 'choice_button.dart';
import 'dialog_header.dart';
import '../../services/archive_names.dart';

enum ConflictResult {
  overwrite,
  keepBoth,
  skip,
  rename,
  cancel,
}

class ConflictDialogResponse {
  final ConflictResult result;
  final bool applyToAll;
  final String? customName;

  ConflictDialogResponse({
    required this.result,
    required this.applyToAll,
    this.customName,
  });
}

class ConflictDialog extends StatefulWidget {
  final String fileName;
  final File sourceFile;
  final File destFile;

  /// Network / SAF items (no local file to read): their size and time, the
  /// name Keep both gives, and whether Replace is offered (not for folders)
  final ({int size, DateTime modified})? sourceInfo;
  final ({int size, DateTime modified})? destInfo;
  final String? keepBothName;
  final bool allowReplace;

  const ConflictDialog({
    super.key,
    required this.fileName,
    required this.sourceFile,
    required this.destFile,
    this.sourceInfo,
    this.destInfo,
    this.keepBothName,
    this.allowReplace = true,
  });

  static Future<ConflictDialogResponse?> show(
    BuildContext context, {
    required String fileName,
    required File sourceFile,
    required File destFile,
    ({int size, DateTime modified})? sourceInfo,
    ({int size, DateTime modified})? destInfo,
    String? keepBothName,
    bool allowReplace = true,
  }) {
    return showDialog<ConflictDialogResponse>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConflictDialog(
        fileName: fileName,
        sourceFile: sourceFile,
        destFile: destFile,
        sourceInfo: sourceInfo,
        destInfo: destInfo,
        keepBothName: keepBothName,
        allowReplace: allowReplace,
      ),
    );
  }

  @override
  State<ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<ConflictDialog> {
  bool _applyToAll = false;
  late final ({int size, DateTime modified}) _sourceStat;
  late final ({int size, DateTime modified}) _destStat;
  bool _statsLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    try {
      Future<({int size, DateTime modified})> info(File f, ({int size, DateTime modified})? given) async {
        if (given != null) return given;
        final st = await f.stat();
        if (st.type == FileSystemEntityType.notFound) throw FileSystemException('not found', f.path);
        return (size: st.size, modified: st.modified);
      }

      final srcStat = await info(widget.sourceFile, widget.sourceInfo);
      final dstStat = await info(widget.destFile, widget.destInfo);
      if (mounted) {
        setState(() {
          _sourceStat = srcStat;
          _destStat = dstStat;
          _statsLoaded = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _statsLoaded = false;
        });
      }
    }
  }

  /// The choice Confirm applies (Keep both: nothing is lost)
  ConflictResult _choice = ConflictResult.keepBoth;

  Future<void> _confirm() async {
    if (_choice == ConflictResult.rename) {
      final newName = await _showRenameDialog(context, widget.fileName);
      if (newName == null || newName.isEmpty || !mounted) return;
      Navigator.pop(context, ConflictDialogResponse(result: ConflictResult.rename, applyToAll: _applyToAll, customName: newName));
      return;
    }
    Navigator.pop(context, ConflictDialogResponse(result: _choice, applyToAll: _applyToAll));
  }

  /// The name "Keep both" will give the new copy: "name (1).ext", like the paste does.
  String _keepBothName() {
    if (widget.keepBothName != null) return widget.keepBothName!;
    final dest = widget.destFile.path;
    final isDir = FileSystemEntity.isDirectorySync(dest);
    final dir = p.dirname(dest);
    final base = isDir ? p.basename(dest) : p.basenameWithoutExtension(dest);
    final ext = isDir ? '' : p.extension(dest);
    for (var n = 1;; n++) {
      final name = '$base ($n)$ext';
      if (FileSystemEntity.typeSync(p.join(dir, name)) == FileSystemEntityType.notFound) return name;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      // Same header as Create Archive / Batch Rename
      title: DialogHeader(
        title: 'File Already Exists',
        subtitle: '"${widget.fileName}" already exists in this folder.',
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      // Scrolls if a small screen still can't fit it
      content: SingleChildScrollView(
        child: SizedBox(
        width: MediaQuery.of(context).size.width * 0.9,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Side-by-side or stacked file details comparison
            if (_statsLoaded)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Existing File Card
                  Expanded(
                    child: _buildFileComparisonCard(
                      theme: theme,
                      title: 'Existing File',
                      size: _destStat.size,
                      modified: _destStat.modified,
                      isNewer: _destStat.modified.isAfter(_sourceStat.modified),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // New File Card
                  Expanded(
                    child: _buildFileComparisonCard(
                      theme: theme,
                      title: 'New File',
                      size: _sourceStat.size,
                      modified: _sourceStat.modified,
                      isNewer: _sourceStat.modified.isAfter(_destStat.modified),
                    ),
                  ),
                ],
              )
            else
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(16.0),
                  child: CircularProgressIndicator(),
                ),
              ),
            const SizedBox(height: 12),

            // Choices, most common first, as a 2x2 grid so the dialog fits a
            // 720 px screen. Picked here, done with Confirm
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.allowReplace) ...[
                    Expanded(
                      child: ChoiceButton(
                        selected: _choice == ConflictResult.overwrite,
                        onTap: () => setState(() => _choice = ConflictResult.overwrite),
                        child: const Text('Replace'),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: ChoiceButton(
                      selected: _choice == ConflictResult.keepBoth,
                      onTap: () => setState(() => _choice = ConflictResult.keepBoth),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Keep both'),
                          // The name the new copy gets (each differs with Apply to all)
                          if (!_applyToAll)
                            Text(
                              _keepBothName(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              // Readable on the filled (light blue in dark mode) button too
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _choice == ConflictResult.keepBoth
                                    ? theme.colorScheme.onPrimary.withOpacity(0.75)
                                    : theme.colorScheme.onSurface.withOpacity(0.6),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ChoiceButton(
                    selected: _choice == ConflictResult.skip,
                    onTap: () => setState(() => _choice = ConflictResult.skip),
                    child: const Text('Skip'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceButton(
                    selected: _choice == ConflictResult.rename,
                    onTap: () => setState(() => _choice = ConflictResult.rename),
                    child: const Text('Rename…'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Apply to all (for the choice above)
            InkWell(
              onTap: () => setState(() => _applyToAll = !_applyToAll),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 4.0),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: Checkbox(
                        value: _applyToAll,
                        onChanged: (val) => setState(() => _applyToAll = val ?? false),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Apply to all',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurface.withOpacity(0.8),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Cancel stops the whole paste
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(
                    context,
                    ConflictDialogResponse(result: ConflictResult.cancel, applyToAll: false),
                  ),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _confirm,
                  child: const Text('Confirm'),
                ),
              ],
            ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildFileComparisonCard({
    required ThemeData theme,
    required String title,
    required int size,
    required DateTime modified,
    required bool isNewer,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceVariant.withOpacity(0.3),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isNewer ? theme.colorScheme.primary.withOpacity(0.4) : theme.dividerColor.withOpacity(0.1),
          width: isNewer ? 1.8 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The newer one keeps its accent title and border (no badge)
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 13,
              color: isNewer ? theme.colorScheme.primary : theme.colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            FileUtils.formatBytes(size, 2),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(
            FileUtils.formatDate(modified),
            style: TextStyle(
              fontSize: 11,
              color: theme.colorScheme.onSurface.withOpacity(0.6),
            ),
          ),
        ],
      ),
    );
  }

  Future<String?> _showRenameDialog(BuildContext context, String currentName) {
    final controller = TextEditingController(text: currentName)
      ..selection = TextSelection(baseOffset: 0, extentOffset: nameStemLength(currentName));
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename File'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'New filename',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
  }
}
