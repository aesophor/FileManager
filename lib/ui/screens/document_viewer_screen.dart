import 'dart:async';
import '../../services/folder_share_service.dart';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:docx_to_text/docx_to_text.dart';
import 'package:excel/excel.dart' as excel_pkg;
import 'package:excel2003/excel2003.dart';
import 'package:flutter/material.dart';
import '../../core/utils.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:xml/xml.dart';
import '../../providers/file_manager_provider.dart';
import '../../services/intent_handler_service.dart';
import '../../services/save_copy_service.dart';
import '../widgets/fast_scrollbar.dart';
import '../widgets/file_action_dialogs.dart';
import '../widgets/info_dialog.dart';

class DocumentViewerScreen extends StatefulWidget {
  final String filePath;

  const DocumentViewerScreen({super.key, required this.filePath});

  @override
  State<DocumentViewerScreen> createState() => _DocumentViewerScreenState();
}

/// PDF display settings (Display settings sheet).
enum PdfPageLayoutMode { continuous, single }

enum PdfScrollDirection { vertical, horizontal }

class _DocumentViewerScreenState extends State<DocumentViewerScreen> {
  String get _fileName => widget.filePath.split('/').last;
  String get _ext =>
      _fileName.contains('.')
          ? _fileName.substring(_fileName.lastIndexOf('.')).toLowerCase()
          : '';

  bool get _isPdf => _ext == '.pdf';
  bool get _isWord => _ext == '.doc' || _ext == '.docx';
  bool get _isExcel => _ext == '.xls' || _ext == '.xlsx';
  bool get _isPpt => _ext == '.ppt' || _ext == '.pptx';

  bool get _isText =>
      _ext == '.txt' ||
      _ext == '.csv' ||
      _ext == '.rtf' ||
      _ext == '.log' ||
      _ext == '.md';

  String _textContent = '';
  final Map<String, List<List<dynamic>>> _excelSheets = {};
  String _selectedSheet = '';
  List<String> _pptSlides = [];

  bool _isLoading = true;
  bool _isSaving = false;
  bool _isEditing = false;
  late TextEditingController _textController;

  PdfPageLayoutMode _pdfLayoutMode = PdfPageLayoutMode.continuous;
  PdfScrollDirection _pdfScrollDirection = PdfScrollDirection.vertical;
  bool _pdfEnableTextSelection = true;

  // PDF viewer state (search + page indicator, modelled on Files by Google).
  // pdfrx: PDFium, the engine of Chrome and Google Drive's viewer
  final PdfViewerController _pdfController = PdfViewerController();
  /// Made in onViewerReady: PdfTextSearcher's constructor reads the
  /// controller's document, and throws before the viewer has loaded it.
  PdfTextSearcher? _searcher;
  final TextEditingController _searchController = TextEditingController();
  bool _isSearching = false;
  /// Current page: updates only the page pill, not the whole screen
  final ValueNotifier<int> _pdfPage = ValueNotifier(1);
  int _pdfPageCount = 0;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController();
    if (_isText) {
      _loadTextFile();
    } else if (_isWord) {
      _loadWordFile();
    } else if (_isExcel) {
      _loadExcelFile();
    } else if (_isPpt) {
      _loadPptFile();
    } else {
      setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _searcher?.dispose();
    _searchController.dispose();
    _pdfPage.dispose();
    super.dispose();
  }

  Future<void> _loadTextFile() async {
    try {
      final file = File(widget.filePath);
      if (await file.exists()) {
        final content = await file.readAsString();
        _textController.text = content;
        _textContent = content;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error loading: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadWordFile() async {
    try {
      final file = File(widget.filePath);
      final bytes = await file.readAsBytes();
      final text = docxToText(bytes);
      _textContent = text;
      _textController.text = text;
    } catch (e) {
      debugPrint('Error reading Word: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadExcelFile() async {
    try {
      final file = File(widget.filePath);
      final bytes = await file.readAsBytes();

      _excelSheets.clear();

      if (_ext == '.xls') {
        final xls = XlsReader.fromBytes(bytes);
        for (final sheetName in xls.sheetNames) {
          final sheet = xls.sheetByName(sheetName);
          if (sheet != null) {
            final List<List<dynamic>> rowsStr = [];
            for (final r in sheet.rows) {
              rowsStr.add(r.map((c) => c?.toString() ?? '').toList());
            }
            _excelSheets[sheetName] = rowsStr;
          }
        }
      } else {
        final excel = excel_pkg.Excel.decodeBytes(bytes);
        for (final table in excel.tables.keys) {
          final sheet = excel.tables[table]!;
          final List<List<dynamic>> rows = [];
          for (final row in sheet.rows) {
            final List<dynamic> rowData = [];
            for (final cell in row) {
              rowData.add(cell?.value?.toString() ?? '');
            }
            rows.add(rowData);
          }
          _excelSheets[table] = rows;
        }
      }

      if (_excelSheets.isNotEmpty) {
        _selectedSheet = _excelSheets.keys.first;
      }
    } catch (e) {
      debugPrint('Error reading Excel: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadPptFile() async {
    try {
      final file = File(widget.filePath);
      final bytes = await file.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);

      final slideMap = <int, String>{};

      for (final file in archive.files) {
        if (file.name.startsWith('ppt/slides/slide') && file.name.endsWith('.xml')) {
          final match = RegExp(r'slide(\d+)\.xml').firstMatch(file.name);
          if (match != null) {
            final slideNum = int.parse(match.group(1)!);
            final contentStr = utf8.decode(file.content as List<int>);
            final doc = XmlDocument.parse(contentStr);
            final textNodes = doc.findAllElements('a:t');
            final slideText = textNodes.map((node) => node.innerText).where((t) => t.trim().isNotEmpty).join('\n');
            slideMap[slideNum] = slideText.isEmpty ? '(Empty Slide)' : slideText;
          }
        }
      }

      final sortedKeys = slideMap.keys.toList()..sort();
      _pptSlides = sortedKeys.map((k) => slideMap[k]!).toList();
    } catch (e) {
      debugPrint('Error reading PPTX: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _saveFile() async {
    setState(() => _isSaving = true);
    try {
      final file = File(widget.filePath);
      await file.writeAsString(_textController.text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Saved successfully ✓'),
            duration: Duration(seconds: 2),
          ),
        );
        setState(() => _isEditing = false);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error saving: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _openExternal() async {
    await OpenFilex.open(widget.filePath);
  }

  void _showPdfSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final theme = Theme.of(context);
            final isDark = theme.brightness == Brightness.dark;
            return Container(
              decoration: BoxDecoration(
                color: theme.scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(isDark ? 0.4 : 0.1),
                    blurRadius: 20,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              padding: EdgeInsets.only(
                top: 16,
                left: 24,
                right: 24,
                bottom: MediaQuery.of(context).padding.bottom + 24,
              ),
              child: SafeArea(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Handle
                      Center(
                        child: Container(
                          width: 48,
                          height: 5,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.onSurface.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(2.5),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      // Header
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.speed_rounded,
                                color: theme.colorScheme.primary,
                                size: 22,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                'PDF Display Settings',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 18,
                                ),
                              ),
                            ],
                          ),
                          IconButton(
                            icon: Icon(Icons.close_rounded, color: theme.colorScheme.onSurface.withOpacity(0.6)),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Optimize rendering performance for large, design-heavy, or scanned documents.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurface.withOpacity(0.6),
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Quick Tuning Presets
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: theme.colorScheme.primary.withOpacity(0.2),
                            width: 1,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Quick Performance Presets',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                            const SizedBox(height: 12),
                            // Preset Buttons
                            Row(
                              children: [
                                Expanded(
                                  child: _buildPresetButton(
                                    context: context,
                                    label: 'Standard Mode',
                                    subtitle: 'Best for text documents',
                                    isActive: _pdfLayoutMode == PdfPageLayoutMode.continuous && _pdfEnableTextSelection,
                                    onTap: () {
                                      setModalState(() {
                                        _pdfLayoutMode = PdfPageLayoutMode.continuous;
                                        _pdfScrollDirection = PdfScrollDirection.vertical;
                                        _pdfEnableTextSelection = true;
                                      });
                                      setState(() {});
                                    },
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: _buildPresetButton(
                                    context: context,
                                    label: 'Lag-Free Mode',
                                    subtitle: 'Best for brochures & photos',
                                    isActive: _pdfLayoutMode == PdfPageLayoutMode.single && !_pdfEnableTextSelection,
                                    onTap: () {
                                      setModalState(() {
                                        _pdfLayoutMode = PdfPageLayoutMode.single;
                                        _pdfScrollDirection = PdfScrollDirection.horizontal;
                                        _pdfEnableTextSelection = false;
                                      });
                                      setState(() {});
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),

                      // Detail Tuning header
                      Text(
                        'Detailed Tuning Options',
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 16),

                      // Page Layout Option
                      _buildTuningOption(
                        context: context,
                        title: 'Page Layout',
                        subtitle: _pdfLayoutMode == PdfPageLayoutMode.continuous
                            ? 'Continuous (Vertical scrolling list)'
                            : 'Single Page (Instant page-by-page swipe)',
                        child: SegmentedButton<PdfPageLayoutMode>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(
                            selectedBackgroundColor: theme.colorScheme.primary.withOpacity(0.12),
                            selectedForegroundColor: theme.colorScheme.primary,
                          ),
                          segments: const [
                            ButtonSegment<PdfPageLayoutMode>(
                              value: PdfPageLayoutMode.continuous,
                              icon: Icon(Icons.view_day_outlined, size: 18),
                              label: Text('Continuous'),
                            ),
                            ButtonSegment<PdfPageLayoutMode>(
                              value: PdfPageLayoutMode.single,
                              icon: Icon(Icons.auto_stories_outlined, size: 18),
                              label: Text('Single Page'),
                            ),
                          ],
                          selected: {_pdfLayoutMode},
                          onSelectionChanged: (newSelection) {
                            setModalState(() {
                              _pdfLayoutMode = newSelection.first;
                              if (_pdfLayoutMode == PdfPageLayoutMode.single) {
                                _pdfScrollDirection = PdfScrollDirection.horizontal;
                              } else {
                                _pdfScrollDirection = PdfScrollDirection.vertical;
                              }
                            });
                            setState(() {});
                          },
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Scroll Direction Option
                      _buildTuningOption(
                        context: context,
                        title: 'Scroll Direction',
                        subtitle: _pdfScrollDirection == PdfScrollDirection.vertical
                            ? 'Vertical (Top to bottom scroll)'
                            : 'Horizontal (Left to right swipe)',
                        child: SegmentedButton<PdfScrollDirection>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(
                            selectedBackgroundColor: theme.colorScheme.primary.withOpacity(0.12),
                            selectedForegroundColor: theme.colorScheme.primary,
                          ),
                          segments: const [
                            ButtonSegment<PdfScrollDirection>(
                              value: PdfScrollDirection.vertical,
                              icon: Icon(Icons.swap_vert_rounded, size: 18),
                              label: Text('Vertical'),
                            ),
                            ButtonSegment<PdfScrollDirection>(
                              value: PdfScrollDirection.horizontal,
                              icon: Icon(Icons.swap_horiz_rounded, size: 18),
                              label: Text('Horizontal'),
                            ),
                          ],
                          selected: {_pdfScrollDirection},
                          onSelectionChanged: (newSelection) {
                            setModalState(() {
                              _pdfScrollDirection = newSelection.first;
                            });
                            setState(() {});
                          },
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Text Selection Optimization Section
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.onSurface.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          secondary: Icon(
                            Icons.text_format_rounded,
                            color: theme.colorScheme.primary,
                          ),
                          title: const Text('Enable Text Selection', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                          subtitle: const Text(
                            'Disable to significantly boost page rendering speed and eliminate scroll stutter.',
                            style: TextStyle(fontSize: 12),
                          ),
                          value: _pdfEnableTextSelection,
                          activeColor: theme.colorScheme.primary,
                          onChanged: (val) {
                            setModalState(() {
                              _pdfEnableTextSelection = val;
                            });
                            setState(() {});
                          },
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

  Widget _buildPresetButton({
    required BuildContext context,
    required String label,
    required String subtitle,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Material(
      color: isActive ? theme.colorScheme.primary : theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(12),
      elevation: isActive ? 2 : 0,
      shadowColor: theme.colorScheme.primary.withOpacity(0.4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isActive ? Colors.transparent : theme.colorScheme.outline.withOpacity(0.2),
            ),
          ),
          child: Column(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: isActive ? theme.colorScheme.onPrimary : theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: isActive ? theme.colorScheme.onPrimary.withOpacity(0.8) : theme.colorScheme.onSurface.withOpacity(0.6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTuningOption({
    required BuildContext context,
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withOpacity(0.6),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(width: double.infinity, child: child),
      ],
    );
  }

  IconData get _fileIcon {
    switch (_ext) {
      case '.pdf':
        return Icons.description_outlined;
      case '.doc':
      case '.docx':
        return Icons.article_outlined;
      case '.xls':
      case '.xlsx':
        return Icons.article_outlined;
      case '.ppt':
      case '.pptx':
        return Icons.slideshow_outlined;
      case '.txt':
      case '.md':
        return Icons.sticky_note_2_outlined;
      default:
        return Icons.description_outlined;
    }
  }

  Color get _fileColor {
    switch (_ext) {
      case '.pdf':
        return Colors.redAccent;
      case '.doc':
      case '.docx':
        return Colors.blueAccent;
      case '.xls':
      case '.xlsx':
        return Colors.green;
      case '.ppt':
      case '.pptx':
        return Colors.orangeAccent;
      case '.txt':
      case '.md':
        return Colors.purpleAccent;
      default:
        return Colors.teal;
    }
  }

  // ── PDF actions ──

  /// Move the file elsewhere; this viewer's path is then gone, so close it
  Future<void> _moveTo() async {
    final dest = await SaveCopyService.copyOrMoveTo(context, widget.filePath, move: true);
    if (dest != null && mounted) Navigator.pop(context);
  }

  void _sharePdf() => FolderShareService.shareFiles([XFile(widget.filePath)]);

  Future<void> _deletePdf() async {
    // Same dialog (red Delete, Recycle Bin wording) as deleting from a folder
    final ok = await FileActionDialogs.showConfirmDialog(
      context,
      title: 'Delete File',
      content: FileActionDialogs.deleteMessage([widget.filePath]),
    );
    if (!ok || !mounted) return;
    // Honours the recycle bin setting
    await context.read<FileManagerProvider>().deleteFile(widget.filePath);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted $_fileName'), behavior: SnackBarBehavior.floating),
    );
    Navigator.pop(context);
  }

  void _showFileInfo() {
    InfoDialog.show(context, [widget.filePath]);
  }

  void _startSearch() => setState(() => _isSearching = true);

  /// A search was run (the bar shows its count from then on).
  bool _searched = false;

  void _closeSearch() {
    _searcher?.resetTextSearch();
    _searchController.clear();
    setState(() {
      _searched = false;
      _isSearching = false;
    });
  }

  void _runSearch(String query) {
    if (query.trim().isEmpty) {
      _searcher?.resetTextSearch();
      setState(() => _searched = false);
      return;
    }
    _searcher?.startTextSearch(query.trim(), searchImmediately: true);
    setState(() => _searched = true);
  }

  void _onSearchUpdate() {
    if (mounted) setState(() {});
  }

  void _onPdfMenu(String value) {
    switch (value) {
      case 'find': _startSearch(); break;
      case 'open_with': _openExternal(); break;
      case 'move': _moveTo(); break;
      case 'copy': SaveCopyService.copyOrMoveTo(context, widget.filePath, move: false); break;
      case 'display': _showPdfSettings(); break;
      case 'info': _showFileInfo(); break;
    }
  }

  PreferredSizeWidget _buildPdfSearchBar() {
    final count = _searcher?.matches.length ?? 0;
    final label = !_searched
        ? ''
        : count == 0
            ? ((_searcher?.isSearching ?? true) ? '' : '0/0')
            : '${(_searcher?.currentIndex ?? 0) + 1}/$count';
    return AppBar(
      leading: IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Close search', onPressed: _closeSearch),
      title: TextField(
        controller: _searchController,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(hintText: 'Find in file', border: InputBorder.none),
        onSubmitted: _runSearch,
      ),
      actions: [
        if (label.isNotEmpty)
          Center(child: Text(label, style: const TextStyle(fontSize: 13))),
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_up),
          tooltip: 'Previous match',
          onPressed: count > 0 ? () => _searcher?.goToPrevMatch() : null,
        ),
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_down),
          tooltip: 'Next match',
          onPressed: count > 0 ? () => _searcher?.goToNextMatch() : null,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: _isPdf && _isSearching ? _buildPdfSearchBar() : AppBar(
        title: Text(
          _fileName,
          style: const TextStyle(fontSize: 14),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_isText) ...[
            if (_isEditing) ...[
              if (_isSaving)
                const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  icon: const Icon(Icons.save_rounded),
                  onPressed: _saveFile,
                  tooltip: 'Save',
                ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () {
                  setState(() {
                    _isEditing = false;
                    _textController.text = _textContent;
                  });
                },
                tooltip: 'Cancel',
              ),
            ] else
              IconButton(
                icon: const Icon(Icons.edit_rounded),
                onPressed: () => setState(() => _isEditing = true),
                tooltip: 'Edit',
              ),
          ],
          if (_isPdf) ...[
            IconButton(
              icon: const Icon(Icons.share_outlined),
              onPressed: _sharePdf,
              tooltip: 'Share',
            ),
            // Opened from another app (only a cached copy): offer Save instead of Delete
            if (IntentHandlerService.isIncomingCacheFile(widget.filePath))
              IconButton(
                icon: const Icon(Icons.save_alt),
                onPressed: () => SaveCopyService.copyOrMoveTo(context, widget.filePath, move: false),
                tooltip: 'Copy to',
              )
            else
              IconButton(
                icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                onPressed: _deletePdf,
                tooltip: 'Delete',
              ),
            PopupMenuButton<String>(
              tooltip: 'More options',
              icon: const Icon(Icons.more_vert),
              onSelected: _onPdfMenu,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'find', child: Row(children: [Icon(Icons.search, size: 20), SizedBox(width: 12), Text('Find in file')])),
                PopupMenuItem(value: 'open_with', child: Row(children: [Icon(Icons.open_in_new, size: 20), SizedBox(width: 12), Text('Open with')])),
                PopupMenuItem(value: 'move', child: Row(children: [Icon(Icons.drive_file_move_outline, size: 20), SizedBox(width: 12), Text('Move to')])),
                PopupMenuItem(value: 'copy', child: Row(children: [Icon(Icons.file_copy_outlined, size: 20), SizedBox(width: 12), Text('Copy to')])),
                PopupMenuItem(value: 'display', child: Row(children: [Icon(Icons.tune, size: 20), SizedBox(width: 12), Text('Display settings')])),
                PopupMenuItem(value: 'info', child: Row(children: [Icon(Icons.info_outline, size: 20), SizedBox(width: 12), Text('Info')])),
              ],
            ),
          ] else
            IconButton(
              icon: const Icon(Icons.open_in_new_rounded),
              onPressed: _openExternal,
              tooltip: 'Open with',
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _isText
              ? _buildTextViewer(theme, isDark)
              : _isWord
                  ? _buildWordViewer(theme, isDark)
                  : _isExcel
                      ? _buildExcelViewer(theme, isDark)
                      : _isPpt
                          ? _buildPptViewer(theme, isDark)
                          : _isPdf
                              ? _buildPdfViewer(theme, isDark)
                              : _buildDocumentPreview(theme, isDark),
    );
  }

  Widget _buildPdfViewer(ThemeData theme, bool isDark) {
    return Container(
      color: isDark ? const Color(0xFF0D0D1A) : const Color(0xFFF9F9FF),
      child: Stack(
        children: [
          PdfViewer.file(
            widget.filePath,
            // New layout or selection setting: lay the document out again
            key: ValueKey('$_pdfScrollDirection/$_pdfEnableTextSelection'),
            controller: _pdfController,
            params: PdfViewerParams(
              backgroundColor: isDark ? const Color(0xFF0D0D1A) : const Color(0xFFF9F9FF),
              layoutPages: _pdfScrollDirection == PdfScrollDirection.horizontal ? _layoutPagesHorizontally : null,
              textSelectionParams: PdfTextSelectionParams(enabled: _pdfEnableTextSelection),
              pagePaintCallbacks: [
                (canvas, pageRect, page) => _searcher?.pageTextMatchPaintCallback(canvas, pageRect, page),
              ],
              onViewerReady: (document, controller) {
                if (!mounted) return;
                // A searcher is tied to the loaded document: make a new one
                // (also after a layout/selection change reloads the viewer)
                _searcher?.dispose();
                _searcher = PdfTextSearcher(controller)..addListener(_onSearchUpdate);
                final query = _searchController.text.trim();
                if (_searched && query.isNotEmpty) _searcher!.startTextSearch(query, searchImmediately: true);
                setState(() => _pdfPageCount = document.pages.length);
              },
              onPageChanged: (page) {
                if (page != null) _pdfPage.value = page;
              },
              // Scrollbar on the edge that behaves like a folder's (Material
              // Scrollbar): see _PdfScrollbar
              viewerOverlayBuilder: (context, size, handleLinkTap) => [
                Positioned.fill(
                  child: _PdfScrollbar(
                    controller: _pdfController,
                    horizontal: _pdfScrollDirection == PdfScrollDirection.horizontal,
                  ),
                ),
              ],
            ),
          ),
          // "current / total" page pill, like Files by Google
          if (_pdfPageCount > 0)
            Positioned(
              top: 12,
              right: 56,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ValueListenableBuilder<int>(
                    valueListenable: _pdfPage,
                    builder: (_, page, __) => Text(
                      '$page / $_pdfPageCount',
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Pages side by side (Horizontal scroll / Single Page), centered vertically.
  static PdfPageLayout _layoutPagesHorizontally(List<PdfPage> pages, PdfViewerParams params) {
    final height = pages.fold<double>(0, (h, page) => h > page.height ? h : page.height) + params.margin * 2;
    final layouts = <Rect>[];
    var x = params.margin;
    for (final page in pages) {
      layouts.add(Rect.fromLTWH(x, (height - page.height) / 2, page.width, page.height));
      x += page.width + params.margin;
    }
    return PdfPageLayout(pageLayouts: layouts, documentSize: Size(x, height));
  }

  Widget _buildWordViewer(ThemeData theme, bool isDark) {
    if (_textContent.isEmpty) return _buildDocumentPreview(theme, isDark);

    return Container(
      color: isDark ? const Color(0xFF0D0D1A) : const Color(0xFFF9F9FF),
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E1E2E) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(isDark ? 0.4 : 0.08),
                blurRadius: 16,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: SelectableText(
            _textContent,
            style: TextStyle(
              fontSize: 15,
              height: 1.8,
              color: isDark ? Colors.white : const Color(0xFF2B2B36),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExcelViewer(ThemeData theme, bool isDark) {
    if (_excelSheets.isEmpty) return _buildDocumentPreview(theme, isDark);

    final rows = _excelSheets[_selectedSheet] ?? [];

    return Column(
      children: [
        if (_excelSheets.length > 1)
          Container(
            height: 50,
            color: theme.colorScheme.surface,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _excelSheets.keys.length,
              itemBuilder: (context, index) {
                final sheetName = _excelSheets.keys.elementAt(index);
                final isSelected = sheetName == _selectedSheet;
                return InkWell(
                  onTap: () => setState(() => _selectedSheet = sheetName),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isSelected ? Colors.green : Colors.transparent,
                          width: 3,
                        ),
                      ),
                    ),
                    child: Text(
                      sheetName,
                      style: TextStyle(
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        color: isSelected ? Colors.green : theme.colorScheme.onSurface.withOpacity(0.7),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('Empty Sheet'))
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Table(
                        border: TableBorder.all(
                          color: theme.colorScheme.onSurface.withOpacity(0.2),
                          width: 1,
                        ),
                        defaultColumnWidth: const IntrinsicColumnWidth(),
                        children: rows.map((row) {
                          final isHeader = rows.indexOf(row) == 0;
                          return TableRow(
                            decoration: BoxDecoration(
                              color: isHeader
                                  ? Colors.green.withOpacity(0.15)
                                  : (rows.indexOf(row) % 2 == 0
                                      ? theme.colorScheme.surface.withOpacity(0.5)
                                      : Colors.transparent),
                            ),
                            children: row.map((cell) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                child: Text(
                                  cell.toString(),
                                  style: TextStyle(
                                    fontWeight: isHeader ? FontWeight.bold : FontWeight.normal,
                                    fontSize: 13,
                                  ),
                                ),
                              );
                            }).toList(),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildPptViewer(ThemeData theme, bool isDark) {
    if (_pptSlides.isEmpty) return _buildDocumentPreview(theme, isDark);

    return Container(
      color: isDark ? const Color(0xFF0D0D1A) : const Color(0xFFF9F9FF),
      child: ListView.builder(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.all(24),
        itemCount: _pptSlides.length,
        itemBuilder: (context, index) {
          final slideText = _pptSlides[index];
          return Container(
            margin: const EdgeInsets.only(bottom: 24),
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E1E2E) : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.orangeAccent.withOpacity(0.3), width: 2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.4 : 0.08),
                  blurRadius: 16,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'SLIDE ${index + 1}',
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.5,
                        fontSize: 12,
                      ),
                    ),
                    const Icon(Icons.slideshow_outlined, color: Colors.orangeAccent, size: 20),
                  ],
                ),
                const Divider(height: 24),
                SelectableText(
                  slideText,
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.6,
                    color: isDark ? Colors.white : const Color(0xFF2B2B36),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildTextViewer(ThemeData theme, bool isDark) {
    if (_isEditing) {
      return Container(
        color: isDark ? const Color(0xFF0D0D1A) : const Color(0xFFF9F9FF),
        padding: const EdgeInsets.all(12),
        child: TextField(
          controller: _textController,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 13,
            color: isDark ? Colors.white70 : Colors.black87,
          ),
          decoration: InputDecoration(
            border: InputBorder.none,
            filled: true,
            fillColor: isDark ? const Color(0xFF121220) : Colors.white,
            contentPadding: const EdgeInsets.all(16),
          ),
        ),
      );
    }

    return Container(
      color: isDark ? const Color(0xFF0D0D1A) : const Color(0xFFF9F9FF),
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: SelectableText(
          _textController.text.isEmpty ? '(Empty file)' : _textController.text,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 13,
            color: isDark ? Colors.white70 : Colors.black87,
            height: 1.6,
          ),
        ),
      ),
    );
  }

  Widget _buildDocumentPreview(ThemeData theme, bool isDark) {
    final fileColor = _fileColor;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 120,
            height: 140,
            decoration: BoxDecoration(
              color: fileColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                  color: fileColor.withOpacity(0.3), width: 1.5),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(_fileIcon, color: fileColor, size: 48),
                const SizedBox(height: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: fileColor,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _ext.toUpperCase().replaceAll('.', ''),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          Text(
            _fileName,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          FutureBuilder<FileStat>(
            future: FileStat.stat(widget.filePath),
            builder: (context, snap) {
              if (snap.hasData) {
                final size = snap.data!.size;
                final sizeStr = FileUtils.formatBytes(size, 1);
                return Text(
                  sizeStr,
                  style: TextStyle(
                    color:
                        theme.colorScheme.onSurface.withOpacity(0.5),
                    fontSize: 13,
                  ),
                );
              }
              return const SizedBox();
            },
          ),
          const SizedBox(height: 40),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              icon: const Icon(Icons.open_in_new_rounded),
              label: const Text('Open with App'),
              style: FilledButton.styleFrom(
                backgroundColor: fileColor,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _openExternal,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              icon: Icon(Icons.share, color: fileColor),
              label: Text('Share', style: TextStyle(color: fileColor)),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: fileColor.withOpacity(0.5)),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Share coming soon')),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}


/// The PDF's scrollbar, made to behave like a folder's ([FastScrollbar], a
/// Material Scrollbar), which the PDF viewer can't use (it isn't a Scrollable):
/// - thumb: 4 px at 50% of the accent colour; 12 px at 90% while dragged;
///   its length the share of the document on screen, at least 48
/// - touch: the thumb and a 48 px square around its centre (thumb drag), and
///   an 8 px strip along the edge (a tap pages towards it, 80% of a screen)
/// - shown while scrolling, hidden 0.6 s after (0.3 s fade); not touchable
///   while hidden
class _PdfScrollbar extends StatefulWidget {
  final PdfViewerController controller;
  final bool horizontal;

  const _PdfScrollbar({required this.controller, required this.horizontal});

  @override
  State<_PdfScrollbar> createState() => _PdfScrollbarState();
}

class _PdfScrollbarState extends State<_PdfScrollbar> {
  // The look: the folder scrollbar's
  static const _thin = FastScrollbar.thin, _thick = FastScrollbar.thick;
  static const _margin = FastScrollbar.crossAxisMargin, _minThumb = FastScrollbar.minThumbLength;
  // Flutter's scrollbar behaviour (private in its source, so copied here)
  static const _minTouch = 48.0; // touch square on the thumb
  static const _timeToFade = Duration(milliseconds: 600);
  static const _fadeDuration = Duration(milliseconds: 300);
  static const _pageStep = 0.8; // a track tap: 80% of a screen
  static const _track = _thin + 2 * _margin; // the edge strip

  bool _visible = false;
  bool _dragging = false;
  double _dragStartThumb = 0, _dragStartPointer = 0;
  Offset? _tapDown;
  DateTime _tapAt = DateTime.now();
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    _hide?.cancel();
    super.dispose();
  }

  void _onScroll() {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(_timeToFade, () {
      if (mounted && !_dragging) setState(() => _visible = false);
    });
  }

  /// Where the document is: (scrolled fraction, scroll range, start offset,
  /// visible length, track length in pixels), or null when it all fits.
  ({double fraction, double range, double min, double visible, double track})? _metrics() {
    final c = widget.controller;
    if (!c.isReady) return null;
    final h = widget.horizontal;
    final view = c.visibleRect;
    final all = c.documentSize;
    final margin = c.params.boundaryMargin;
    final extra = margin == null ? double.infinity : (h ? margin.horizontal : margin.vertical);
    final total = (h ? all.width : all.height) + (extra.isInfinite ? 0 : extra);
    final visible = h ? view.width : view.height;
    if (total <= visible) return null;
    final range = total - visible;
    final min = extra.isInfinite ? 0.0 : -(h ? margin!.left : margin!.top);
    final offset = -(h ? c.value.x : c.value.y);
    return (
      fraction: ((offset - min) / range).clamp(0.0, 1.0),
      range: range,
      min: min,
      visible: visible,
      track: visible * c.currentZoom,
    );
  }

  /// (goTo: also stops a fling still running, as grabbing a folder's
  /// scrollbar does; setting the value directly lost to the fling)
  void _scrollToFraction(double fraction, double range, double min, {Duration duration = Duration.zero}) {
    final m = widget.controller.value.clone();
    final v = -(fraction.clamp(0.0, 1.0) * range + min);
    if (widget.horizontal) {
      m.x = v;
    } else {
      m.y = v;
    }
    widget.controller.goTo(m, duration: duration);
  }

  @override
  Widget build(BuildContext context) {
    final m = _metrics();
    if (m == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final h = widget.horizontal;
    final thumbLen = (m.track * m.visible / (m.range + m.visible)).clamp(_minThumb, m.track);
    final thumbStart = m.fraction * (m.track - thumbLen);
    final shown = _visible || _dragging;

    // Thumb touch area: the thumb over the edge strip's width, plus a 48
    // square on its centre; only the square's part on screen counts (the
    // thumb's centre is _margin + _thin / 2 from the edge)
    const squareAcross = _minTouch / 2 + _margin + _thin / 2;
    final squareStart = thumbStart + thumbLen / 2 - _minTouch / 2;

    void dragStart(DragStartDetails d) {
      setState(() {
        _dragging = true;
        _visible = true;
      });
      _dragStartThumb = thumbStart;
      _dragStartPointer = h ? d.globalPosition.dx : d.globalPosition.dy;
    }

    void dragUpdate(DragUpdateDetails d) {
      final mm = _metrics();
      if (mm == null) return;
      final len = (mm.track * mm.visible / (mm.range + mm.visible)).clamp(_minThumb, mm.track);
      final moved = (h ? d.globalPosition.dx : d.globalPosition.dy) - _dragStartPointer;
      final room = mm.track - len;
      if (room <= 0) return;
      _scrollToFraction((_dragStartThumb + moved) / room, mm.range, mm.min);
    }

    void dragEnd() {
      setState(() => _dragging = false);
      _scheduleHide();
    }

    // A tap on the strip: one page (80% of a screen) towards it
    void trackTap(Offset local) {
      final at = h ? local.dx : local.dy;
      final step = _pageStep * m.visible / m.range;
      _scrollToFraction(m.fraction + (at > thumbStart ? step : -step), m.range, m.min,
          duration: const Duration(milliseconds: 100));
    }

    Widget positioned({required double start, required double length, required double across, required Widget child}) =>
        h
            ? Positioned(left: start, width: length, bottom: 0, height: across, child: child)
            : Positioned(top: start, height: length, right: 0, width: across, child: child);

    return IgnorePointer(
      ignoring: !shown, // hidden: not touchable, as a folder's
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: _fadeDuration,
        child: Stack(
          children: [
            // Edge strip: tap to page
            positioned(
              start: 0,
              length: m.track,
              across: _track,
              // (Raw pointer events: the viewer's own tap handling won the
              // gesture arena, so a GestureDetector tap never fired)
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  _tapDown = e.localPosition;
                  _tapAt = DateTime.now();
                },
                onPointerUp: (e) {
                  final down = _tapDown;
                  _tapDown = null;
                  if (down == null || (e.localPosition - down).distance > 18) return;
                  if (DateTime.now().difference(_tapAt).inMilliseconds > 500) return;
                  trackTap(e.localPosition);
                },
              ),
            ),
            // The thumb as drawn
            positioned(
              start: thumbStart,
              length: thumbLen,
              across: (_dragging ? _thick : _thin) + 2 * _margin,
              child: Padding(
                padding: const EdgeInsets.all(_margin),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary
                        .withValues(alpha: _dragging ? FastScrollbar.dragAlpha : FastScrollbar.alpha),
                    borderRadius: BorderRadius.circular(FastScrollbar.radius),
                  ),
                ),
              ),
            ),
            // Thumb touch areas (drag)
            for (final (start, length, across) in [
              (thumbStart, thumbLen, _track),
              (squareStart, _minTouch, squareAcross),
            ])
              positioned(
                start: start,
                length: length,
                across: across,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragStart: h ? null : dragStart,
                  onVerticalDragUpdate: h ? null : dragUpdate,
                  onVerticalDragEnd: h ? null : (_) => dragEnd(),
                  onVerticalDragCancel: h ? null : dragEnd,
                  onHorizontalDragStart: h ? dragStart : null,
                  onHorizontalDragUpdate: h ? dragUpdate : null,
                  onHorizontalDragEnd: h ? (_) => dragEnd() : null,
                  onHorizontalDragCancel: h ? dragEnd : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
