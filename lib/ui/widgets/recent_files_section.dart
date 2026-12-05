import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/utils.dart';
import '../../providers/file_manager_provider.dart';
import '../../providers/media_provider.dart';
import '../../models/file_item_model.dart';
import '../screens/all_recent_files_screen.dart';
import '../../services/open_with_service.dart';
import 'collapsible_section.dart';
import 'file_action_dialogs.dart';
import 'file_item.dart';
import 'nfile_icon.dart';
import 'selection_action_bar.dart';

class RecentFilesSection extends StatelessWidget {
  /// Card width; the preview is a square of this size.
  static const double _cardWidth = 124;

  /// File-type icon / APK icon size inside the preview (when there's no thumbnail)
  static const double _iconSize = 56;

  final Function(int)? onNavigateTab;
  const RecentFilesSection({super.key, this.onNavigateTab});

  String _getRelativeTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays == 1) return 'Yesterday';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    final months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${time.day} ${months[time.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final mediaProvider = context.watch<MediaProvider>();
    final provider = context.watch<FileManagerProvider>();

    if (!provider.showRecentFiles) return const SizedBox.shrink();

    final isLoading = mediaProvider.isLoading && mediaProvider.recentFiles.isEmpty;
    final displayFiles = mediaProvider.recentFiles.where((e) => !e.isDirectory).take(12).toList();

    // If media has loaded and there are no files, hide the section entirely
    if (!isLoading && displayFiles.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final collapsed = provider.isHomeSectionCollapsed('recents');

    return Padding(
      // Collapsed: 4 + Home's 8px spacer, the same 12px gap a folded Categories
      // leaves before the next title
      padding: EdgeInsets.only(top: 16.0, bottom: collapsed ? 4.0 : 16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CollapsibleSectionTitle(
                  title: 'Recents',
                  collapsed: collapsed,
                  onTap: () => provider.toggleHomeSectionCollapsed('recents'),
                ),
                InkWell(
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => AllRecentFilesScreen(onNavigateTab: onNavigateTab)),
                    );
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
                    child: Text(
                      'View All',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          CollapsibleSectionBody(
            collapsed: collapsed,
            child: Column(
              children: [
                // 6 + the cards' 4px margin: same 10px title gap as the other Home sections
                const SizedBox(height: 6),
                SizedBox(
                  // Square preview (card width) + name / details + margins
                  height: _cardWidth + 56,
                  child: isLoading
                      ? _buildShimmer(isDark, theme)
                      : ListView.builder(
                          physics: const BouncingScrollPhysics(),
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: displayFiles.length,
                          itemBuilder: (context, index) {
                            return _buildFileCard(context, displayFiles[index], isDark, theme, provider, displayFiles);
                          },
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Long-press menu, opened just below the card.
  Future<void> _showCardMenu(BuildContext cardContext, FileItemModel file, FileManagerProvider provider) async {
    final box = cardContext.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(cardContext).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    // Menu starts at the card's bottom-right corner so it doesn't hide the card
    // (it's moved up / left only as far as needed to stay on screen)
    final corner = box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay);
    final rect = corner & Size.zero;
    PopupMenuItem<String> item(String value, Widget icon, String label, {Color? color}) => PopupMenuItem(
          value: value,
          child: Row(children: [
            icon,
            const SizedBox(width: 12),
            Text(label, style: TextStyle(fontWeight: FontWeight.w500, color: color)),
          ]),
        );
    final action = await showMenu<String>(
      context: cardContext,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 8,
      items: [
        item('show_in_location', const NfileIcon(Icons.folder_open, size: 20), 'Open enclosing folder'),
        item('open_with', const Icon(Icons.open_in_new, size: 20), 'Open with'),
        item('info', const NfileIcon(Icons.info_outline, size: 20), 'Info'),
        item('delete', const NfileIcon(Icons.delete_outline, size: 20, color: Colors.redAccent), 'Delete',
            color: Colors.redAccent),
      ],
    );
    if (action == null || !cardContext.mounted) return;
    switch (action) {
      case 'show_in_location':
        provider.showFileInLocation(file.path);
        onNavigateTab?.call(1);
      case 'open_with':
        await OpenWithService.open(cardContext, file.path, ask: true);
      case 'info':
        await showDialog(
          context: cardContext,
          builder: (_) => PropertiesModalDialog(selectedPaths: [file.path], provider: provider),
        );
      case 'delete':
        final media = cardContext.read<MediaProvider>();
        final messenger = ScaffoldMessenger.of(cardContext);
        final confirm = await FileActionDialogs.showConfirmDialog(
          cardContext,
          title: 'Delete File',
          content: FileActionDialogs.deleteMessage([file.path]),
        );
        if (!confirm) return;
        await provider.deleteFile(file.path);
        // Gone from the card row right away; MediaStore catches up on its own
        if (FileSystemEntity.typeSync(file.path) == FileSystemEntityType.notFound) {
          media.forgetRecent(file.path);
        } else {
          messenger.showSnackBar(SnackBar(content: Text("Couldn't delete ${file.name}")));
        }
    }
  }

  Widget _buildShimmer(bool isDark, ThemeData theme) {
    final baseColor = isDark ? const Color(0xFF1E1E2A) : const Color(0xFFE8E8EE);
    final highlightColor = isDark ? const Color(0xFF2A2A3A) : const Color(0xFFF5F5FA);
    return ListView.builder(
      physics: const NeverScrollableScrollPhysics(),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      itemCount: 5,
      itemBuilder: (context, index) {
        return _ShimmerCard(baseColor: baseColor, highlightColor: highlightColor);
      },
    );
  }

  Widget _buildFileCard(
    BuildContext context,
    FileItemModel file,
    bool isDark,
    ThemeData theme,
    FileManagerProvider provider,
    List<FileItemModel> shown,
  ) {
    final isFolder = file.isDirectory;
    final iconColor = isFolder ? theme.colorScheme.primary : FileUtils.getColorForFile(file.name, context);

    // Builder: the menu anchors to this card, not the list
    return Builder(builder: (context) => Container(
      width: _cardWidth,
      margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF13131A) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: isDark ? Colors.black.withAlpha(51) : Colors.black.withAlpha(10),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
        border: Border.all(
          color: isDark ? Colors.white.withAlpha(13) : Colors.grey.withAlpha(26),
          width: 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: () {
            if (isFolder) {
              provider.loadDirectory(file.path);
            } else {
              // Viewer swipes newest → oldest, like the cards (left → right)
              if (FileUtils.isImage(file.path)) {
                provider.setNextImageSiblings([for (final f in shown) if (FileUtils.isImage(f.path)) f.path]);
              }
              provider.openFile(context, file.path);
            }
          },
          onLongPress: () => _showCardMenu(context, file, provider),
          borderRadius: BorderRadius.circular(20),
          splashColor: iconColor.withAlpha(25),
          highlightColor: iconColor.withAlpha(13),
          // Large preview filling the top of the card, name and details below
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Square preview, as wide as the card
              AspectRatio(
                aspectRatio: 1,
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(19)),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(
                        color: iconColor.withAlpha(30),
                        alignment: Alignment.center,
                        child: MediaThumbnail(
                          file: file,
                          // File-type icons and APK icons at the same size
                          iconScale: _iconSize / 28,
                          apkIconSize: _iconSize,
                          isSelected: false,
                          iconColor: iconColor,
                          cacheWidth: 400,
                        ),
                      ),
                      // Where the file lives: internal storage or an SD card / USB drive
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.black.withAlpha(90),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            file.path.startsWith('/storage/emulated/')
                                ? Icons.phone_android_outlined
                                : Icons.sd_card_outlined,
                            size: 12,
                            color: Colors.white.withAlpha(220),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold, fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          isFolder ? 'Folder' : FileUtils.formatBytes(file.size, 1),
                          style: theme.textTheme.bodySmall?.copyWith(fontSize: 10, color: theme.textTheme.bodySmall?.color?.withAlpha(153)),
                        ),
                        Text(
                          _getRelativeTime(file.modified),
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 10,
                            color: theme.colorScheme.primary.withAlpha(204),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ));
  }
}

/// Animated shimmer skeleton card shown while media is loading for the first time
class _ShimmerCard extends StatefulWidget {
  final Color baseColor;
  final Color highlightColor;
  const _ShimmerCard({required this.baseColor, required this.highlightColor});

  @override
  State<_ShimmerCard> createState() => _ShimmerCardState();
}

class _ShimmerCardState extends State<_ShimmerCard> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();
    _animation = Tween<double>(begin: -1, end: 2).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, _) {
        return Container(
          width: RecentFilesSection._cardWidth,
          margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              stops: [
                (_animation.value - 0.3).clamp(0.0, 1.0),
                _animation.value.clamp(0.0, 1.0),
                (_animation.value + 0.3).clamp(0.0, 1.0),
              ],
              colors: [widget.baseColor, widget.highlightColor, widget.baseColor],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40, height: 40,
                      decoration: BoxDecoration(color: widget.baseColor.withAlpha(120), borderRadius: BorderRadius.circular(12)),
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(height: 11, width: 100, decoration: BoxDecoration(color: widget.baseColor.withAlpha(120), borderRadius: BorderRadius.circular(6))),
                    const SizedBox(height: 6),
                    Container(height: 9, width: 60, decoration: BoxDecoration(color: widget.baseColor.withAlpha(80), borderRadius: BorderRadius.circular(6))),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
