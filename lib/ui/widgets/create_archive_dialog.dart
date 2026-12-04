import 'package:flutter/material.dart';
import 'package:nfile/services/archive_names.dart';

class ArchiveCreationResult {
  final String archiveName;
  final String format;
  final int compressionLevel;
  final String? password;
  final int? splitSizeMB;
  final bool deleteSource;
  final bool separateArchives;

  ArchiveCreationResult({
    required this.archiveName,
    required this.format,
    required this.compressionLevel,
    this.password,
    this.splitSizeMB,
    required this.deleteSource,
    required this.separateArchives,
  });
}

class CreateArchiveDialog extends StatefulWidget {
  final String initialName;
  final bool isMultiSelection;

  const CreateArchiveDialog({
    super.key,
    required this.initialName,
    this.isMultiSelection = false,
  });

  static Future<ArchiveCreationResult?> show(BuildContext context, {required String initialName, bool isMultiSelection = false}) {
    return showDialog<ArchiveCreationResult>(
      context: context,
      builder: (_) => CreateArchiveDialog(initialName: initialName, isMultiSelection: isMultiSelection),
    );
  }

  @override
  State<CreateArchiveDialog> createState() => _CreateArchiveDialogState();
}

class _CreateArchiveDialogState extends State<CreateArchiveDialog> {
  late TextEditingController _nameController;
  late TextEditingController _passwordController;
  late TextEditingController _splitController;
  String _format = 'zip';
  int _compressionLevel = 6; // Standard
  bool _deleteSource = false;
  bool _separateArchives = false;
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
    _passwordController = TextEditingController();
    _splitController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _passwordController.dispose();
    _splitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    // Compact for the 720x720 screen: name, then format + level side by side;
    // password / split / delete-source / separate in "More options" (collapsed).
    InputDecoration deco(String label, {String? helper, Widget? suffix}) => InputDecoration(
          labelText: label,
          helperText: helper,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          suffixIcon: suffix,
        );
    final hasAdvanced = _passwordController.text.isNotEmpty ||
        _splitController.text.isNotEmpty ||
        _deleteSource ||
        _separateArchives;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: theme.colorScheme.surface,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.folder_zip_outlined, color: theme.colorScheme.primary, size: 22),
                  const SizedBox(width: 10),
                  Text(
                    'Create Archive',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Archive Name
              if (!_separateArchives) ...[
                TextField(
                  controller: _nameController,
                  decoration: deco('Archive Name'),
                ),
                const SizedBox(height: 12),
              ],

              // Format + Compression Level
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _format,
                      isDense: true,
                      decoration: deco('Format'),
                      items: const [
                        DropdownMenuItem(value: 'zip', child: Text('ZIP')),
                        DropdownMenuItem(value: '7z', child: Text('7Z')),
                        DropdownMenuItem(value: 'tar', child: Text('TAR')),
                        DropdownMenuItem(value: 'tar.gz', child: Text('TAR.GZ')),
                        DropdownMenuItem(value: 'tar.bz2', child: Text('TAR.BZ2')),
                        DropdownMenuItem(value: 'tar.lz4', child: Text('TAR.LZ4')),
                        DropdownMenuItem(value: 'tar.zst', child: Text('TAR.ZSTD')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setState(() {
                            _format = val;
                            if (_format != 'zip') {
                              _passwordController.clear();
                            }
                          });
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      value: _compressionLevel,
                      isDense: true,
                      decoration: deco('Compression'),
                      items: [
                        for (final level in const [0, 3, 6, 9])
                          DropdownMenuItem(value: level, child: Text(_getCompressionLabel(level))),
                      ],
                      onChanged: (val) {
                        if (val != null) setState(() => _compressionLevel = val);
                      },
                    ),
                  ),
                ],
              ),

              // Less common options
              Theme(
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  initiallyExpanded: hasAdvanced,
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 4),
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  title: Text('More options', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  children: [
                    // Password Protection (ZIP only)
                    if (_format == 'zip') ...[
                      TextField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        decoration: deco(
                          'Password (Optional)',
                          suffix: IconButton(
                            icon: Icon(_obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                            onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    // Split Size
                    TextField(
                      controller: _splitController,
                      keyboardType: TextInputType.number,
                      decoration: deco('Split Size in MB (Optional)', helper: 'Leave empty for a single archive'),
                    ),
                    CheckboxListTile(
                      value: _deleteSource,
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      title: const Text('Delete source files after completion'),
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      onChanged: (val) => setState(() => _deleteSource = val ?? false),
                    ),
                    if (widget.isMultiSelection)
                      CheckboxListTile(
                        value: _separateArchives,
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        title: const Text('Create separate archive for each file'),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: EdgeInsets.zero,
                        onChanged: (val) => setState(() => _separateArchives = val ?? false),
                      ),
                  ],
                ),
              ),

              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      // "backup.zip" -> "backup": the format adds the extension
                      final name = stripArchiveExtension(_nameController.text.trim());
                      if (!_separateArchives && name.isEmpty) {
                        return;
                      }
                      final int? split = int.tryParse(_splitController.text.trim());

                      Navigator.pop(
                        context,
                        ArchiveCreationResult(
                          archiveName: name.isEmpty ? 'archive' : name,
                          format: _format,
                          compressionLevel: _compressionLevel,
                          password: _passwordController.text.isNotEmpty ? _passwordController.text : null,
                          splitSizeMB: (split != null && split > 0) ? split : null,
                          deleteSource: _deleteSource,
                          separateArchives: _separateArchives,
                        ),
                      );
                    },
                    child: const Text('Create'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _getCompressionLabel(int level) {
    if (level == 0) return 'None (Store)';
    if (level == 3) return 'Fast';
    if (level == 6) return 'Standard';
    return 'Maximum';
  }
}
