import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../../services/remote/on_phone_files.dart';
import '../../providers/file_manager_provider.dart';
import 'html_viewer_screen.dart';
import 'markdown_viewer_screen.dart';
import '../../services/intent_handler_service.dart';
import '../widgets/dialog_header.dart';
import '../../services/root_shizuku_service.dart';
import '../widgets/context_menu.dart';

class CodeTextEditingController extends TextEditingController {
  String language;
  bool isDark;
  double fontSize;

  // Caching variables for high performance scrolling
  String? _lastParsedText;
  String? _lastParsedLanguage;
  bool? _lastParsedIsDark;
  double? _lastParsedFontSize;
  TextSpan? _lastParsedSpan;

  CodeTextEditingController({
    this.language = 'plain',
    this.isDark = true,
    this.fontSize = 14.0,
    super.text,
  });

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final defaultStyle = style ?? TextStyle(fontFamily: 'monospace', fontSize: fontSize, height: 1.45);
    
    // Bypasses highlighting for large files to guarantee buttery smooth 60fps/120fps scrolling and editing
    final isTooLargeForHighlight = text.length > 50000;
    final effectiveLanguage = isTooLargeForHighlight ? 'plain' : language;

    if (effectiveLanguage == 'plain' || text.isEmpty) {
      return TextSpan(text: text, style: defaultStyle);
    }

    // Cache hit: immediately return cached span during scrolling/selection/caret blink
    if (text == _lastParsedText &&
        effectiveLanguage == _lastParsedLanguage &&
        isDark == _lastParsedIsDark &&
        fontSize == _lastParsedFontSize &&
        _lastParsedSpan != null) {
      return _lastParsedSpan!;
    }

    final commentColor = isDark ? const Color(0xFF7F848E) : const Color(0xFF808080);
    final stringColor = isDark ? const Color(0xFF98C379) : const Color(0xFF008000);
    final keywordColor = isDark ? const Color(0xFFC678DD) : const Color(0xFF0000FF);
    final numberColor = isDark ? const Color(0xFFD19A66) : const Color(0xFFFF8C00);
    final tagColor = isDark ? const Color(0xFF61AFEF) : const Color(0xFF008080);
    final attrColor = isDark ? const Color(0xFFE5C07B) : const Color(0xFFA52A2A);

    RegExp regExp;
    if (effectiveLanguage == 'html' || effectiveLanguage == 'xml') {
      regExp = RegExp(
        r'(?<comment><!--[\s\S]*?-->)|(?<string>"[^"]*"|\x27[^\x27]*\x27)|(?<tag><\/?[\w\-_:]+)|(?<attr>\b[\w\-_:]+)(?=\s*=)',
        multiLine: true,
      );
    } else if (effectiveLanguage == 'json') {
      regExp = RegExp(
        r'(?<string>"[^"]*")|(?<number>\b-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b)|(?<keyword>\b(?:true|false|null)\b)',
        multiLine: true,
      );
    } else {
      regExp = RegExp(
        r'(?<comment>\/\*[\s\S]*?\*\/|\/\/.*$|#.*$)|(?<string>"[^"\\]*(?:\\.[^"\\]*)*"|\x27[^\x27\\]*(?:\\.[^\x27\\]*)*\x27)|(?<number>\b\d+(?:\.\d+)?\b)|(?<keyword>\b(?:class|import|package|void|public|private|protected|static|final|const|let|var|function|def|return|if|elif|else|while|for|switch|case|break|continue|true|false|null|new|this|super|extends|implements|async|await|override)\b|\B\.(?:class|super|source|field|method|end method|registers|param|local|line)\b)',
        multiLine: true,
      );
    }

    final matches = regExp.allMatches(text);
    final spans = <TextSpan>[];
    int lastEnd = 0;

    String? getGroup(RegExpMatch m, String name) {
      try {
        if (m.groupNames.contains(name)) {
          return m.namedGroup(name);
        }
      } catch (_) {}
      return null;
    }

    for (final m in matches) {
      if (m.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, m.start), style: defaultStyle));
      }

      TextStyle tokenStyle = defaultStyle;
      if (getGroup(m, 'comment') != null) {
        tokenStyle = defaultStyle.copyWith(color: commentColor, fontStyle: FontStyle.italic);
      } else if (getGroup(m, 'string') != null) {
        tokenStyle = defaultStyle.copyWith(color: stringColor);
      } else if (getGroup(m, 'keyword') != null) {
        tokenStyle = defaultStyle.copyWith(color: keywordColor, fontWeight: FontWeight.bold);
      } else if (getGroup(m, 'number') != null) {
        tokenStyle = defaultStyle.copyWith(color: numberColor);
      } else if (getGroup(m, 'tag') != null) {
        tokenStyle = defaultStyle.copyWith(color: tagColor, fontWeight: FontWeight.bold);
      } else if (getGroup(m, 'attr') != null) {
        tokenStyle = defaultStyle.copyWith(color: attrColor);
      }

      spans.add(TextSpan(text: m.group(0), style: tokenStyle));
      lastEnd = m.end;
    }

    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd), style: defaultStyle));
    }

    final resultSpan = TextSpan(children: spans);
    
    // Save to cache
    _lastParsedText = text;
    _lastParsedLanguage = effectiveLanguage;
    _lastParsedIsDark = isDark;
    _lastParsedFontSize = fontSize;
    _lastParsedSpan = resultSpan;

    return resultSpan;
  }
}

class TextEditorScreen extends StatefulWidget {
  final String filePath;

  const TextEditorScreen({super.key, required this.filePath});

  @override
  State<TextEditorScreen> createState() => _TextEditorScreenState();
}

class _TextEditorScreenState extends State<TextEditorScreen> {
  late CodeTextEditingController _controller;
  final ScrollController _textScrollController = ScrollController();
  // The editor's text box: the gutter reads each line's position from its layout
  final GlobalKey _editorKey = GlobalKey();
  final GlobalKey _gutterKey = GlobalKey();

  final TextEditingController _findController = TextEditingController();
  final TextEditingController _replaceController = TextEditingController();

  bool _isLoading = true;
  bool _isSaving = false;
  bool _isModified = false;

  /// The text as of the last change seen: the controller also notifies when
  /// only the cursor or selection moves (e.g. the keyboard opening), which
  /// isn't an edit
  String _lastText = '';

  bool _showFindReplace = false;
  bool _wordWrap = false;
  bool _readOnly = false;
  bool _showLineNumbers = true;
  String _selectedLanguage = 'auto'; // auto, plain, html, xml, json, dart, java, js, python, cpp, css, smali, markdown
  int _currentLineCount = 1;

  double _fontSize = 14.0;
  double _baseFontSize = 14.0;
  bool _zoomLocked = false;

  final List<String> _history = [];
  final List<String> _redoHistory = [];
  Timer? _debounceTimer;

  final List<String> _quickSymbols = [
    '\t', '{', '}', '[', ']', '(', ')', '<', '>', '/', '\\', '=', '"', '\x27', ':', ';', ',', '.', '+', '-', '*', '&', '|', '!'
  ];

  late final String _normalizedPath;

  @override
  void initState() {
    super.initState();
    // Normalize path to collapse double slashes
    String norm = widget.filePath.replaceAll(RegExp(r'/+'), '/');
    if (widget.filePath.startsWith('/') && !norm.startsWith('/')) {
      norm = '/$norm';
    }
    _normalizedPath = norm;

    _controller = CodeTextEditingController(fontSize: _fontSize);
    _detectLanguage();
    

    _controller.addListener(_onTextChanged);
    _loadFile();
  }

  void _detectLanguage() {
    final ext = p.extension(_normalizedPath).toLowerCase();
    switch (ext) {
      case '.html':
      case '.htm':
        _selectedLanguage = 'html';
        break;
      case '.xml':
        _selectedLanguage = 'xml';
        break;
      case '.json':
        _selectedLanguage = 'json';
        break;
      case '.dart':
        _selectedLanguage = 'dart';
        break;
      case '.java':
        _selectedLanguage = 'java';
        break;
      case '.js':
      case '.ts':
        _selectedLanguage = 'js';
        break;
      case '.py':
        _selectedLanguage = 'python';
        break;
      case '.cpp':
      case '.c':
      case '.h':
        _selectedLanguage = 'cpp';
        break;
      case '.css':
        _selectedLanguage = 'css';
        break;
      case '.smali':
        _selectedLanguage = 'smali';
        break;
      case '.md':
        _selectedLanguage = 'markdown';
        break;
      default:
        _selectedLanguage = 'plain';
        break;
    }
    _controller.language = _selectedLanguage;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.isDark = Theme.of(context).brightness == Brightness.dark;
  }

  void _onTextChanged() {
    if (_isLoading) return;
    if (_controller.text == _lastText) return; // cursor / selection only
    _lastText = _controller.text;
    final int newLines = _controller.text.split('\n').length;
    if (newLines != _currentLineCount) {
      _currentLineCount = newLines;
      if (mounted) setState(() {});
    } else if (mounted) {
      _growNoWrapWidth();
    }

    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      if (_history.isEmpty || _history.last != _controller.text) {
        _history.add(_controller.text);
        if (_history.length > 50) _history.removeAt(0); // Max 50 undo steps
        _redoHistory.clear();
      }
      if (!_isModified && mounted) {
        setState(() {
          _isModified = true;
        });
      }
    });
  }

  void _undo() {
    if (_history.length > 1) {
      final current = _history.removeLast();
      _redoHistory.add(current);
      final previous = _history.last;
      
      _controller.removeListener(_onTextChanged);
      _controller.text = previous;
      _lastText = previous;
      _currentLineCount = previous.split('\n').length;
      _controller.selection = TextSelection.collapsed(offset: previous.length);
      _controller.addListener(_onTextChanged);
      setState(() {});
    }
  }

  void _redo() {
    if (_redoHistory.isNotEmpty) {
      final next = _redoHistory.removeLast();
      _history.add(next);
      
      _controller.removeListener(_onTextChanged);
      _controller.text = next;
      _lastText = next;
      _currentLineCount = next.split('\n').length;
      _controller.selection = TextSelection.collapsed(offset: next.length);
      _controller.addListener(_onTextChanged);
      setState(() {});
    }
  }

  Future<void> _loadFile() async {
    try {
      final provider = context.read<FileManagerProvider>();
      String content;
      if (provider.isRestrictedPath(_normalizedPath)) {
        final tempDir = Directory('/storage/emulated/0/.nfile_temp');
        if (!tempDir.existsSync()) {
          tempDir.createSync(recursive: true);
        }
        final tempFile = File(p.join(tempDir.path, 'temp_read_${DateTime.now().millisecondsSinceEpoch}.txt'));
        await RootShizukuService.copyItem(_normalizedPath, tempFile.path, useRoot: provider.useRootMode);
        content = await tempFile.readAsString();
        try {
          await tempFile.delete();
        } catch (_) {}
      } else if (OnPhoneFiles.handles(_normalizedPath)) {
        // A folder on this phone (Termux): read in place, no copy
        content = await OnPhoneFiles.readString(_normalizedPath);
      } else {
        final file = File(_normalizedPath);
        content = await file.readAsString();
      }
      
      _controller.removeListener(_onTextChanged);
      _controller.text = content;
      _lastText = content;
      _currentLineCount = content.split('\n').length;
      _loadGen++;
      _history.add(content);
      _controller.addListener(_onTextChanged);
    } catch (e) {
      if (mounted) {
        final why = e is FormatException ? 'it isn\'t UTF-8 text' : '$e';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Can\'t open "${p.basename(widget.filePath)}": $why')));
        // Nothing loaded: an empty editor's Save would empty the file. The
        // editor's own screen is closed (its menu may be on top), and Save
        // stays off meanwhile
        _loadFailed = true;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
        return;
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  /// Save / Discard prompt for unsaved changes. True = leave the editor
  /// (saved or discarded); false = stay (dismissed, or saving failed).
  Future<bool> _confirmLeave() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: DialogHeader(title: 'Save changes?', subtitle: '"${p.basename(widget.filePath)}" has unsaved changes.', subtitleMaxLines: null),
        actions: [
          // Cancel = stay in the editor (same as tapping outside the dialog)
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'discard'), child: const Text('Discard')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
        ],
      ),
    );
    if (choice == 'discard') return true;
    if (choice == 'save') {
      await _saveFile();
      return !_isModified; // still modified = the save failed (its snackbar says why)
    }
    return false;
  }

  /// The file couldn't be read: nothing to save over it.
  bool _loadFailed = false;

  Future<void> _saveFile() async {
    // (Still loading, or the load failed: the text isn't the file's)
    if (_isLoading || _loadFailed) return;
    setState(() => _isSaving = true);
    try {
      final provider = context.read<FileManagerProvider>();
      if (provider.isRestrictedPath(_normalizedPath)) {
        final tempDir = Directory('/storage/emulated/0/.nfile_temp');
        if (!tempDir.existsSync()) {
          tempDir.createSync(recursive: true);
        }
        final tempFile = File(p.join(tempDir.path, 'temp_save_${DateTime.now().millisecondsSinceEpoch}.txt'));
        await tempFile.writeAsString(_controller.text);
        await RootShizukuService.copyItem(tempFile.path, _normalizedPath, useRoot: provider.useRootMode, overwrite: true);
        try {
          await tempFile.delete();
        } catch (_) {}
      } else if (OnPhoneFiles.handles(_normalizedPath)) {
        // Saved in place; the folder view shows the new size and date
        await OnPhoneFiles.writeString(_normalizedPath, _controller.text);
        if (mounted) {
          final fm = context.read<FileManagerProvider>();
          if (p.dirname(_normalizedPath) == fm.currentPath) {
            unawaited(fm.loadDirectory(fm.currentPath, showLoading: false, clearCache: true));
          }
        }
      } else {
        final file = File(_normalizedPath);
        await file.writeAsString(_controller.text);
      }

      try {
        if (mounted) {
          context.read<FileManagerProvider>().updateFileInList(_normalizedPath);
        }
      } catch (_) {}

      // Opened from a network folder: upload the saved copy back to the server
      // in the background (Save doesn't wait for the network)
      if (mounted) {
        final fm = context.read<FileManagerProvider>();
        if (fm.remotePathOf(_normalizedPath) != null) {
          fm.uploadSavedCopy(_normalizedPath);
        } else if (fm.isRemoteCacheFile(_normalizedPath)) {
          // Removed from the cache meanwhile (Clear Cache): nothing says
          // which network file it was, so nothing to upload to
          if (mounted) setState(() => _isModified = false);
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Saved on the phone only: this file is no longer linked to the network file. '
                  'Copy your changes, then open the file again from its network folder')));
          return;
        }
      }

      if (IntentHandlerService.isIncomingCacheFile(_normalizedPath)) {
        final success = await IntentHandlerService.saveContentUriFile(_normalizedPath, _controller.text);
        if (!success) {
          throw Exception("Failed to save changes back to external storage.");
        }
      }

      if (mounted) {
        setState(() => _isModified = false);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('File saved successfully')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error saving file: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  void _insertSymbol(String symbol) {
    if (_readOnly) return;
    final text = _controller.text;
    final selection = _controller.selection;
    if (selection.isValid) {
      final newText = text.replaceRange(selection.start, selection.end, symbol);
      final newOffset = selection.start + symbol.length;
      _controller.text = newText;
      _controller.selection = TextSelection.collapsed(offset: newOffset);
    } else {
      _controller.text = text + symbol;
      _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
    }
  }

  void _findNext() {
    final query = _findController.text;
    if (query.isEmpty) return;
    final text = _controller.text;
    final start = _controller.selection.end;
    int idx = text.indexOf(query, start);
    if (idx == -1) idx = text.indexOf(query, 0); // Wrap around
    if (idx != -1) {
      _controller.selection = TextSelection(baseOffset: idx, extentOffset: idx + query.length);
    }
  }

  void _replace() {
    if (_readOnly) return;
    final query = _findController.text;
    final replacement = _replaceController.text;
    if (query.isEmpty) return;
    final selection = _controller.selection;
    if (selection.isValid && _controller.text.substring(selection.start, selection.end) == query) {
      final text = _controller.text;
      final newText = text.replaceRange(selection.start, selection.end, replacement);
      _controller.text = newText;
      _controller.selection = TextSelection.collapsed(offset: selection.start + replacement.length);
      _findNext();
    } else {
      _findNext();
    }
  }

  void _replaceAll() {
    if (_readOnly) return;
    final query = _findController.text;
    final replacement = _replaceController.text;
    if (query.isEmpty) return;
    final text = _controller.text;
    final count = query.allMatches(text).length;
    if (count > 0) {
      _controller.text = text.replaceAll(query, replacement);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Replaced $count occurrences')));
    }
  }

  void _showSyntaxPicker() {
    final languages = [
      {'key': 'plain', 'name': 'Plain Text'},
      {'key': 'html', 'name': 'HTML'},
      {'key': 'xml', 'name': 'XML'},
      {'key': 'json', 'name': 'JSON'},
      {'key': 'dart', 'name': 'Dart'},
      {'key': 'java', 'name': 'Java'},
      {'key': 'js', 'name': 'JavaScript / TS'},
      {'key': 'python', 'name': 'Python'},
      {'key': 'cpp', 'name': 'C / C++'},
      {'key': 'css', 'name': 'CSS'},
      {'key': 'smali', 'name': 'Smali'},
      {'key': 'markdown', 'name': 'Markdown'},
    ];

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text('Select Syntax', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: languages.length,
                itemBuilder: (context, index) {
                  final lang = languages[index];
                  final isSelected = lang['key'] == _selectedLanguage;
                  return ListTile(
                    title: Text(lang['name']!),
                    trailing: isSelected ? Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary) : null,
                    onTap: () {
                      // Sheet closed first; the editor may be gone meanwhile
                      // (closed by a failed load while the sheet was open)
                      Navigator.pop(context);
                      if (!mounted) return;
                      setState(() {
                        _selectedLanguage = lang['key']!;
                        _controller.language = lang['key']!;
                      });
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _controller.dispose();
    _textScrollController.dispose();
    _findController.dispose();
    _replaceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lineCount = _currentLineCount;
    final bool isKeyboardVisible = MediaQuery.of(context).viewInsets.bottom > 0;

    final lowerPath = _normalizedPath.toLowerCase();
    final isHtml = lowerPath.endsWith('.html') || lowerPath.endsWith('.htm');
    final isMd = lowerPath.endsWith('.md') || lowerPath.endsWith('.markdown');

    // Unsaved changes: ask Save / Discard before leaving (Back key or ← button)
    return PopScope(
      canPop: !_isModified,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && mounted) Navigator.pop(context);
      },
      child: Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.colorScheme.surface,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.maybePop(context),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              p.basename(_normalizedPath),
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              '$_selectedLanguage • $lineCount lines${_isModified ? ' (Modified)' : ''}',
              style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withValues(alpha: 0.5)),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(_showFindReplace ? Icons.zoom_out : Icons.search),
            tooltip: 'Find / Replace',
            onPressed: () => setState(() => _showFindReplace = !_showFindReplace),
          ),
          if (_isSaving)
            const Padding(
              padding: EdgeInsets.all(16.0),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.save_outlined),
              tooltip: 'Save File',
              onPressed: _saveFile,
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            tooltip: 'More Options',
            shape: ContextMenu.shape,
            position: ContextMenu.position,
            elevation: ContextMenu.elevation,
            onSelected: (value) async {
              if (value == 'html_preview') {
                if (context.mounted) {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => HtmlViewerScreen(
                        filePath: _normalizedPath,
                        initialContent: _controller.text,
                      ),
                    ),
                  );
                }
              } else if (value == 'md_preview') {
                if (context.mounted) {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => MarkdownViewerScreen(
                        filePath: _normalizedPath,
                        initialContent: _controller.text,
                      ),
                    ),
                  );
                }
              } else if (value == 'reset_zoom') {
                setState(() {
                  _fontSize = 14.0;
                  _controller.fontSize = 14.0;
                });
              } else if (value == 'lock_zoom') {
                setState(() => _zoomLocked = !_zoomLocked);
              } else if (value == 'word_wrap') {
                setState(() => _wordWrap = !_wordWrap);
              } else if (value == 'read_only') {
                setState(() => _readOnly = !_readOnly);
              } else if (value == 'toggle_line_numbers') {
                setState(() => _showLineNumbers = !_showLineNumbers);
              } else if (value == 'syntax') {
                _showSyntaxPicker();
              }
            },
            itemBuilder: (context) => [
              if (isHtml)
                ContextMenu.item('html_preview', Icons.public, 'HTML Preview', color: Colors.blueAccent),
              if (isMd)
                ContextMenu.item('md_preview', Icons.article_outlined, 'Markdown Preview', color: Colors.blueAccent),
              ContextMenu.item('reset_zoom', Icons.zoom_in, 'Default Zoom (${_fontSize.toInt()}pt)'),
              ContextMenu.item('lock_zoom', _zoomLocked ? Icons.lock_outline : Icons.lock_open, _zoomLocked ? 'Unlock Zoom' : 'Lock Zoom'),
              ContextMenu.item('word_wrap', _wordWrap ? Icons.format_align_justify : Icons.format_align_left, _wordWrap ? 'Word Wrap: ON' : 'Word Wrap: OFF'),
              ContextMenu.item('read_only', _readOnly ? Icons.lock_outline : Icons.edit_outlined, _readOnly ? 'Edit Lock: ON' : 'Edit Lock: OFF'),
              ContextMenu.item('toggle_line_numbers', _showLineNumbers ? Icons.visibility_off_outlined : Icons.visibility_outlined, _showLineNumbers ? 'Hide Line Numbers' : 'Show Line Numbers'),
              ContextMenu.item('syntax', Icons.code, 'Syntax ($_selectedLanguage)'),
            ],
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Find and Replace Toolbar
                if (_showFindReplace)
                  Container(
                    padding: const EdgeInsets.all(8),
                    color: theme.colorScheme.surface,
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.search, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SizedBox(
                                height: 36,
                                child: TextField(
                                  controller: _findController,
                                  decoration: const InputDecoration(
                                    hintText: 'Find...',
                                    border: OutlineInputBorder(),
                                    contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 0),
                                  ),
                                  onSubmitted: (_) => _findNext(),
                                ),
                              ),
                            ),
                            IconButton(icon: const Icon(Icons.chevron_right), onPressed: _findNext),
                          ],
                        ),
                        if (!_readOnly) ...[
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              const Icon(Icons.edit_outlined, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: SizedBox(
                                  height: 36,
                                  child: TextField(
                                    controller: _replaceController,
                                    decoration: const InputDecoration(
                                      hintText: 'Replace with...',
                                      border: OutlineInputBorder(),
                                      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 0),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(onPressed: _replace, child: const Text('Replace')),
                              const SizedBox(width: 6),
                              ElevatedButton(onPressed: _replaceAll, child: const Text('Replace All')),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),

                // Editor and Gutter wrapped in GestureDetector for Pinch-to-Zoom
                Expanded(
                  child: GestureDetector(
                    onScaleStart: (_) {
                      if (_zoomLocked) return;
                      _baseFontSize = _fontSize;
                    },
                    onScaleUpdate: (details) {
                      if (_zoomLocked || details.scale == 1.0) return;
                      final newSize = (_baseFontSize * details.scale).clamp(8.0, 48.0);
                      if ((newSize - _fontSize).abs() > 0.5) {
                        setState(() {
                          _fontSize = newSize;
                          _controller.fontSize = newSize;
                        });
                      }
                    },
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Line Numbers Gutter
                        if (_showLineNumbers)
                          Container(
                            // Room for the largest number (5+ digits too)
                            width: math.max(48.0, 16 + _lineWidth(context, '0' * '$lineCount'.length, _fieldStyle(context))),
                            padding: const EdgeInsets.only(right: 8),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surface,
                              border: Border(right: BorderSide(color: theme.dividerColor.withValues(alpha: 0.2))),
                            ),
                            child: ClipRect(
                              child: CustomPaint(
                                key: _gutterKey,
                                size: Size.infinite,
                                painter: _GutterPainter(
                                  editable: _findEditable,
                                  gutter: () => _gutterKey.currentContext?.findRenderObject() as RenderBox?,
                                  lineStarts: _lineStarts,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: _fontSize,
                                    height: 1.45,
                                    color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
                                  ),
                                  textScaler: MediaQuery.textScalerOf(context),
                                  repaint: Listenable.merge([_textScrollController, _controller]),
                                ),
                              ),
                            ),
                          ),

                        // Code Editor TextField
                        Expanded(
                          child: _wordWrap
                              ? _buildTextField(theme)
                              : SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  child: SizedBox(
                                    // Wide enough for the longest line: no wrapping
                                    width: _noWrapWidth(context),
                                    child: _buildTextField(theme),
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Quick Symbols / Shortcut Bar (MH-TextEditor style)
                if (!_readOnly && isKeyboardVisible)
                  Container(
                    height: 44,
                    color: theme.colorScheme.surface,
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.rotate_left, size: 18),
                          tooltip: 'Undo',
                          onPressed: _history.length > 1 ? _undo : null,
                        ),
                        IconButton(
                          icon: const Icon(Icons.rotate_right, size: 18),
                          tooltip: 'Redo',
                          onPressed: _redoHistory.isNotEmpty ? _redo : null,
                        ),
                        Container(width: 1, height: 24, color: theme.dividerColor.withValues(alpha: 0.2)),
                        Expanded(
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            itemCount: _quickSymbols.length,
                            itemBuilder: (context, index) {
                              final sym = _quickSymbols[index];
                              return InkWell(
                                onTap: () => _insertSymbol(sym),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14),
                                  alignment: Alignment.center,
                                  child: Text(
                                    sym == '\t' ? 'TAB' : sym,
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.bold,
                                      fontSize: sym == '\t' ? 12 : 16,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    ),
    );
  }

  RenderEditable? _findEditable() {
    RenderEditable? find(RenderObject r) {
      if (r is RenderEditable) return r;
      RenderEditable? found;
      r.visitChildren((c) => found ??= find(c));
      return found;
    }

    final root = _editorKey.currentContext?.findRenderObject();
    return root == null ? null : find(root);
  }

  // No-wrap width: measured in full when the file loads, the font size or the
  // line count changes; in-line edits only grow it (see _growNoWrapWidth)
  (double, int, int)? _widthKey;
  int _loadGen = 0;
  double _widthCache = 0;

  /// The style the TextField really lays out with: the theme's (its letter
  /// spacing) + ours.
  TextStyle _fieldStyle(BuildContext context) {
    final theme = Theme.of(context);
    return (theme.useMaterial3 ? theme.textTheme.bodyLarge : theme.textTheme.titleMedium)!
        .merge(TextStyle(fontFamily: 'monospace', fontSize: _fontSize, height: 1.45));
  }

  double _lineWidth(BuildContext context, String line, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: line, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w;
  }

  /// Text width of the longest line (measured on the few widest candidates:
  /// wide CJK characters count double), plus the field's padding and caret.
  double _noWrapWidth(BuildContext context) {
    final viewport = MediaQuery.of(context).size.width;
    final key = (_fontSize, _currentLineCount, _loadGen);
    if (key != _widthKey) {
      _widthKey = key;
      final weighted = <(int, String)>[];
      for (final l in _controller.text.split('\n')) {
        var w = 0;
        for (var k = 0; k < l.length; k++) {
          w += l.codeUnitAt(k) >= 0x1100 ? 2 : 1;
        }
        weighted.add((w, l));
      }
      weighted.sort((a, b) => b.$1.compareTo(a.$1));
      final style = _fieldStyle(context);
      var widest = 0.0;
      for (final (_, l) in weighted.take(5)) {
        final w = _lineWidth(context, l, style);
        if (w > widest) widest = w;
      }
      _widthCache = widest;
    }
    // 24: horizontal padding; 3: caret space; 32: some room after the last char
    return (_widthCache + 24 + 3 + 32).clamp(viewport, double.infinity);
  }

  /// Typing within a line: wider than the editor now? Then widen it (no wrap).
  void _growNoWrapWidth() {
    if (_wordWrap || _widthKey == null) return;
    final text = _controller.text;
    final at = _controller.selection.baseOffset.clamp(0, text.length);
    final start = at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1;
    var end = text.indexOf('\n', at);
    if (end < 0) end = text.length;
    final w = _lineWidth(context, text.substring(start, end), _fieldStyle(context));
    if (w > _widthCache) {
      _widthCache = w;
      setState(() {});
    }
  }

  /// Offset where each line starts (for the gutter), for the current text.
  String? _startsText;
  List<int> _starts = const [0];
  List<int> _lineStarts() {
    final text = _controller.text;
    if (!identical(text, _startsText)) {
      final starts = <int>[0];
      for (var i = text.indexOf('\n'); i != -1; i = text.indexOf('\n', i + 1)) {
        starts.add(i + 1);
      }
      _starts = starts;
      _startsText = text;
    }
    return _starts;
  }

  Widget _buildTextField(ThemeData theme) {
    return Padding(
      key: _editorKey,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TextField(
        controller: _controller,
        scrollController: _textScrollController,
        scrollPhysics: const BouncingScrollPhysics(),
        maxLines: null,
        expands: true,
        readOnly: _readOnly,
        textAlignVertical: TextAlignVertical.top,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: _fontSize,
          height: 1.45,
        ),
        decoration: const InputDecoration(
          border: InputBorder.none,
          contentPadding: EdgeInsets.only(top: 12, bottom: 48),
        ),
      ),
    );
  }
}

/// Line numbers next to the editor, each at the top row of its line as the
/// editor laid it out (a wrapped line takes several rows, a CJK row can be taller).
class _GutterPainter extends CustomPainter {
  _GutterPainter({
    required this.editable,
    required this.gutter,
    required this.lineStarts,
    required this.style,
    required this.textScaler,
    super.repaint,
  });

  final RenderEditable? Function() editable;
  final RenderBox? Function() gutter;
  // (Read when painting: typing repaints without a rebuild)
  final List<int> Function() lineStarts;
  final TextStyle style;
  final TextScaler textScaler;

  @override
  void paint(Canvas canvas, Size size) {
    final ed = editable();
    final box = gutter();
    if (ed == null || box == null || !ed.attached || !ed.hasSize || !box.attached) return;
    final starts = lineStarts();
    // Not laid out with this text yet (plainText is cached by the painter)
    if (ed.plainText.length < starts.last) return;
    final dy = ed.localToGlobal(Offset.zero).dy - box.localToGlobal(Offset.zero).dy;
    double center(int line) => ed.getLocalRectForCaret(TextPosition(offset: starts[line])).center.dy + dy;
    final row = ed.preferredLineHeight;

    // First line whose row can be on screen (centers grow with the line number)
    var lo = 0, hi = starts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (center(mid) < -row) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    for (var i = lo; i < starts.length; i++) {
      final c = center(i);
      if (c - row > size.height) break;
      final tp = TextPainter(
        text: TextSpan(text: '${i + 1}', style: style),
        textAlign: TextAlign.right,
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 1,
      )..layout(minWidth: size.width, maxWidth: size.width);
      tp.paint(canvas, Offset(0, c - tp.height / 2));
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(_GutterPainter old) => true;
}
