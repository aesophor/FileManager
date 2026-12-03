import 'dart:math';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../../core/utils.dart';
import '../../../providers/file_manager_provider.dart';
import '../../../services/app_manager_service.dart';
import '../../../services/recents_service.dart';
import '../media_category_screen.dart';
import 'app_manager_screen.dart';

/// What fills a storage volume: categories from the MediaStore index (one query,
/// about a second, instead of walking every file), app sizes from Android's
/// storage stats (internal storage, needs Usage access), and the largest files.
class StorageAnalyzerScreen extends StatefulWidget {
  final String? initialVolumePath;

  /// Opens the folder view at a file (Home: make its volume the root, highlight
  /// the file, switch to the folder tab).
  final void Function(String filePath)? onShowInFolder;

  const StorageAnalyzerScreen({super.key, this.initialVolumePath, this.onShowInFolder});

  @override
  State<StorageAnalyzerScreen> createState() => _StorageAnalyzerScreenState();
}

class _Category {
  final String title;
  final int size;
  final Color color;
  final IconData icon;
  final VoidCallback? onTap;
  final String? note;
  const _Category(this.title, this.size, this.color, this.icon, {this.onTap, this.note});
}

class _StorageAnalyzerScreenState extends State<StorageAnalyzerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _radialController =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  bool _scanning = true;
  StorageBreakdown? _data;

  /// Sent to the Usage access settings: rescan when the user comes back.
  bool _awaitingUsageAccess = false;

  String get _volumePath => widget.initialVolumePath ?? '/storage/emulated/0';
  bool get _isInternal => _volumePath.startsWith('/storage/emulated/');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scan();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _radialController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingUsageAccess) {
      _awaitingUsageAccess = false;
      _scan();
    }
  }

  Future<void> _scan() async {
    // From initState it's already true (setState isn't allowed there)
    if (!_scanning) setState(() => _scanning = true);
    final data = await RecentsService.storageBreakdown(_volumePath);
    if (!mounted) return;
    setState(() {
      _data = data;
      _scanning = false;
    });
    _radialController.forward(from: 0);
  }

  String _volumeName(FileManagerProvider provider) {
    for (final v in provider.storageVolumes) {
      if (v.path == _volumePath) return v.name;
    }
    return _isInternal ? 'Internal Storage' : p.basename(_volumePath);
  }

  void _openCategory(MediaType type) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => MediaCategoryScreen(mediaType: type)));
  }

  List<_Category> _categories(StorageBreakdown d) {
    return [
      if (_isInternal)
        _Category(
          'Apps',
          d.apps ?? 0,
          const Color(0xFFEC4899),
          Icons.android,
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AppManagerScreen())),
          note: d.apps == null ? 'Allow Usage access to measure' : null,
        ),
      _Category('Images', d.images, const Color(0xFF8B5CF6), Icons.image_outlined,
          onTap: () => _openCategory(MediaType.images)),
      _Category('Videos', d.videos, const Color(0xFFEF4444), Icons.movie_outlined,
          onTap: () => _openCategory(MediaType.videos)),
      _Category('Audio', d.audio, const Color(0xFFF97316), Icons.music_note,
          onTap: () => _openCategory(MediaType.audios)),
      _Category('Documents', d.documents, const Color(0xFF3B82F6), Icons.description_outlined,
          onTap: () => _openCategory(MediaType.documents)),
      _Category('Archives', d.archives, const Color(0xFFEAB308), Icons.archive_outlined,
          onTap: () => _openCategory(MediaType.archives)),
      _Category('APKs', d.apks, const Color(0xFF22C55E), Icons.android_outlined,
          onTap: () => _openCategory(MediaType.apks)),
      _Category('Other files', d.otherFiles, const Color(0xFF14B8A6), Icons.insert_drive_file_outlined),
      _Category(
        _isInternal ? 'System & other' : 'Other',
        d.systemAndOther,
        const Color(0xFF64748B),
        Icons.settings_suggest_outlined,
        note: _isInternal
            ? 'Android, hidden and unindexed files${d.apps == null ? ', app data' : ''}'
            : 'Hidden and unindexed files, file system overhead',
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final provider = context.watch<FileManagerProvider>();
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: theme.colorScheme.surface,
        leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Storage Analysis', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
            Text(
              _volumeName(provider),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
            ),
          ],
        ),
        actions: [
          IconButton(icon: const Icon(Icons.refresh_rounded), onPressed: _scanning ? null : _scan, tooltip: 'Rescan'),
        ],
      ),
      body: _scanning
          ? const Center(child: CircularProgressIndicator())
          : _data == null
              ? _buildUnavailable(theme)
              : _buildResults(theme, _data!),
    );
  }

  Widget _buildUnavailable(ThemeData theme) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.storage_rounded, size: 48, color: theme.colorScheme.onSurface.withValues(alpha: 0.4)),
              const SizedBox(height: 12),
              const Text("Couldn't read this storage's index.", textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _scan, child: const Text('Try again')),
            ],
          ),
        ),
      );

  Widget _buildResults(ThemeData theme, StorageBreakdown d) {
    final isDark = theme.brightness == Brightness.dark;
    final cats = _categories(d);
    final usedPct = d.total > 0 ? d.used / d.total * 100 : 0.0;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // Overview: chart + total / used / free
        Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: theme.dividerColor.withValues(alpha: 0.08)),
          ),
          child: Row(
            children: [
              AnimatedBuilder(
                animation: _radialController,
                builder: (context, _) => SizedBox(
                  width: 104,
                  height: 104,
                  child: CustomPaint(
                    painter: StorageRadialPainter(
                      segments: [for (final c in cats) (c.size, c.color)],
                      total: d.total,
                      progress: Curves.easeOutCubic.transform(_radialController.value),
                      isDark: isDark,
                    ),
                    child: Center(
                      child: Text(
                        '${usedPct.toStringAsFixed(0)}%',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Total', style: TextStyle(color: muted, fontSize: 12.5)),
                    Text(
                      FileUtils.formatBytes(d.total, 1),
                      style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    _legendDot(const Color(0xFFEF4444), '${FileUtils.formatBytes(d.used, 1)} used'),
                    const SizedBox(height: 4),
                    _legendDot(const Color(0xFF10B981), '${FileUtils.formatBytes(d.free, 1)} free'),
                    const SizedBox(height: 4),
                    Text('${d.fileCount} indexed files', style: TextStyle(color: muted, fontSize: 11.5)),
                  ],
                ),
              ),
            ],
          ),
        ),

        // App sizes need Usage access
        if (_isInternal && d.apps == null)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Allow Usage access to include app sizes', style: TextStyle(fontSize: 13)),
                ),
                TextButton(
                  onPressed: () async {
                    _awaitingUsageAccess = true;
                    await AppManagerService.requestUsageStatsPermission();
                  },
                  child: const Text('Allow'),
                ),
              ],
            ),
          ),

        _sectionTitle(theme, 'Breakdown'),
        for (final c in cats)
          if (c.size > 0 || c.note != null) _buildCategoryCard(theme, c, d.total),

        if (d.largest.isNotEmpty) ...[
          _sectionTitle(theme, 'Largest files'),
          for (final f in d.largest) _buildLargestTile(theme, f),
        ],
      ],
    );
  }

  Widget _legendDot(Color color, String text) => Row(
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );

  Widget _sectionTitle(ThemeData theme, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
        child: Text(text, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      );

  Widget _buildCategoryCard(ThemeData theme, _Category c, int total) {
    final proportion = total > 0 ? c.size / total : 0.0;
    final muted = theme.textTheme.bodySmall?.color?.withValues(alpha: 0.5);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.06)),
      ),
      child: InkWell(
        onTap: c.onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(c.icon, color: c.color, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(c.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                        ),
                        Text(
                          c.size > 0 ? FileUtils.formatBytes(c.size, 1) : '—',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: proportion,
                        backgroundColor: c.color.withValues(alpha: 0.1),
                        valueColor: AlwaysStoppedAnimation<Color>(c.color),
                        minHeight: 5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      c.note ?? '${(proportion * 100).toStringAsFixed(1)}% of total',
                      style: TextStyle(color: muted, fontSize: 11),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (c.onTap != null) ...[
                const SizedBox(width: 8),
                Icon(Icons.chevron_right, size: 16, color: muted),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLargestTile(ThemeData theme, ({String path, int size, DateTime modified}) f) {
    final name = p.basename(f.path);
    final folder = p.dirname(f.path).replaceFirst(_volumePath, '').replaceFirst(RegExp('^/'), '');
    final lower = f.path.toLowerCase();
    final icon = FileUtils.isImage(lower)
        ? Icons.image_outlined
        : FileUtils.isVideo(lower)
            ? Icons.movie_outlined
            : FileUtils.isAudio(lower)
                ? Icons.music_note
                : FileUtils.isArchive(lower)
                    ? Icons.archive_outlined
                    : Icons.insert_drive_file_outlined;
    return InkWell(
      onTap: () => context.read<FileManagerProvider>().openFile(context, f.path),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 8, 6),
        child: Row(
          children: [
            Icon(icon, size: 22, color: theme.colorScheme.onSurface.withValues(alpha: 0.7)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                  Text(
                    folder.isEmpty ? '/' : folder,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface.withValues(alpha: 0.5)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(FileUtils.formatBytes(f.size, 1), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            if (widget.onShowInFolder != null)
              IconButton(
                tooltip: 'Show in folder',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.folder_open_outlined, size: 20, color: theme.colorScheme.primary),
                onPressed: () {
                  Navigator.popUntil(context, (route) => route.isFirst);
                  widget.onShowInFolder!(f.path);
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Ring chart: one arc per (bytes, color) segment, as a share of [total].
class StorageRadialPainter extends CustomPainter {
  final List<(int, Color)> segments;
  final int total;
  final double progress;
  final bool isDark;

  StorageRadialPainter({required this.segments, required this.total, required this.progress, required this.isDark});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = min(size.width, size.height) / 2 - 8;
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.05)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 12,
    );
    if (total <= 0) return;
    var start = -pi / 2;
    for (final (bytes, color) in segments) {
      if (bytes <= 0) continue;
      final sweep = bytes / total * 2 * pi * progress;
      canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 12
          ..strokeCap = StrokeCap.butt,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant StorageRadialPainter old) =>
      old.progress != progress || old.total != total || old.segments != segments;
}
