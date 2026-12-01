import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/file_manager_provider.dart';
import '../../core/utils.dart';
import '../screens/storage_analyzer/storage_analyzer_screen.dart';

class SwipableStorageOverview extends StatefulWidget {
  final Function(String) onBrowseVolume;

  const SwipableStorageOverview({super.key, required this.onBrowseVolume});

  @override
  State<SwipableStorageOverview> createState() => _SwipableStorageOverviewState();
}

class _SwipableStorageOverviewState extends State<SwipableStorageOverview> {
  Widget _buildSkeletonCard(BuildContext context, {required bool isMultiVolume}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final borderCol = isDark ? Colors.white.withOpacity(0.05) : theme.colorScheme.primary.withOpacity(0.08);
    final double cardHeight = isMultiVolume ? 160.0 : 144.0;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: isMultiVolume ? 8.0 : 4.0),
      child: Container(
        height: cardHeight,
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF0F172A) : Colors.white,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: borderCol, width: 1),
          boxShadow: [
            BoxShadow(
              color: isDark ? Colors.black.withOpacity(0.15) : Colors.black.withOpacity(0.04),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  ShimmerPlaceholder(width: 50, height: 50, borderRadius: 16),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ShimmerPlaceholder(width: 140, height: 16, borderRadius: 4),
                        SizedBox(height: 8),
                        ShimmerPlaceholder(width: 100, height: 12, borderRadius: 4),
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: isMultiVolume ? 16 : 12),
              const ShimmerPlaceholder(width: double.infinity, height: 8, borderRadius: 8),
              SizedBox(height: isMultiVolume ? 10 : 8),
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ShimmerPlaceholder(width: 90, height: 14, borderRadius: 4),
                  ShimmerPlaceholder(width: 80, height: 14, borderRadius: 4),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<FileManagerProvider>();
    final volumes = provider.storageVolumes;

    // Show shimmering skeleton loading card while spaces are being calculated
    if (volumes.isEmpty || provider.totalStorageBytes == 0) {
      return _buildSkeletonCard(context, isMultiVolume: volumes.length > 1);
    }

    // Lay volumes out side by side (two per row) instead of a swipeable carousel
    final bool compact = volumes.length > 1;
    final rows = <Widget>[];
    for (var i = 0; i < volumes.length; i += 2) {
      final pair = volumes.sublist(i, i + 2 > volumes.length ? volumes.length : i + 2);
      rows.add(Padding(
        padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: compact ? 8.0 : 4.0),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var j = 0; j < pair.length; j++) ...[
                if (j > 0) const SizedBox(width: 12),
                Expanded(child: _buildVolumeCard(context, provider, pair[j], compact)),
              ],
              if (compact && pair.length == 1) ...[
                const SizedBox(width: 12),
                const Expanded(child: SizedBox()),
              ],
            ],
          ),
        ),
      ));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }

  Widget _buildVolumeCard(BuildContext context, FileManagerProvider provider, StorageVolume vol, bool compact) {
    final theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;


    int totalBytes;
    int usedBytes;

    if (vol.isInternal) {
      // Use marketing-rounded capacity (e.g. 128 GB) and adjusted used bytes
      totalBytes = provider.totalStorageBytes > 0 
          ? provider.totalStorageBytes 
          : 128 * 1024 * 1024 * 1024;
      
      usedBytes = provider.usedStorageBytes > 0 
          ? provider.usedStorageBytes 
          : 84 * 1024 * 1024 * 1024;
    } else {
      // Use raw capacity for external storage (SD Card / USB)
      totalBytes = vol.totalBytes > 0 
          ? vol.totalBytes 
          : 32 * 1024 * 1024 * 1024;
      
      usedBytes = vol.usedBytes > 0 
          ? vol.usedBytes 
          : 0;
    }

    final int freeBytes = totalBytes - usedBytes;
    final double usedPercentage = totalBytes > 0 ? (usedBytes / totalBytes) : 0.0;

    // Format with 2 decimals to display precise storage e.g. 6.22 GB free / 128.00 GB total
    final String totalStorageStr = FileUtils.formatBytes(totalBytes, compact ? 1 : 2);
    final String freeStorageStr = FileUtils.formatBytes(freeBytes, compact ? 1 : 2);

    // Gradients & Colors tailored by storage type
    List<Color> gradientColors;
    IconData iconData;
    Color accentColor;

    if (vol.isInternal) {
      gradientColors = isDark
          ? [
              Color.alphaBlend(theme.colorScheme.primary.withOpacity(0.15), const Color(0xFF181818)),
              Color.alphaBlend(theme.colorScheme.primary.withOpacity(0.05), const Color(0xFF0C0C0C)),
            ]
          : [theme.colorScheme.primary, theme.colorScheme.primary.withOpacity(0.82)];
      iconData = Icons.phone_android_outlined; // same glyph as Files by Google
      accentColor = isDark ? theme.colorScheme.primary : Colors.white;
    } else if (!vol.isUsb) {
      gradientColors = isDark
          ? const [Color(0xFF312E81), Color(0xFF1E1B4B)]
          : const [Color(0xFF4F46E5), Color(0xFF4338CA)];
      iconData = Icons.sd_card_outlined; // same glyph as Files by Google
      accentColor = isDark ? const Color(0xFF818CF8) : Colors.white;
    } else {
      gradientColors = isDark
          ? const [Color(0xFF115E59), Color(0xFF0F4C46)]
          : const [Color(0xFF0D9488), Color(0xFF0F766E)];
      iconData = Icons.usb_rounded;
      accentColor = isDark ? const Color(0xFF2DD4BF) : Colors.white;
    }

    final iconBgColor = isDark ? accentColor.withOpacity(0.15) : Colors.white.withOpacity(0.25);
    final iconBorderColor = isDark ? accentColor.withOpacity(0.3) : Colors.white.withOpacity(0.4);
    final shadowColor = isDark ? Colors.black.withOpacity(0.2) : Colors.black.withOpacity(0.06);
    final progressBgColor = isDark ? Colors.white.withOpacity(0.12) : Colors.white.withOpacity(0.3);

    return Padding(
      padding: EdgeInsets.zero,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: gradientColors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: shadowColor,
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
          border: Border.all(color: Colors.white.withOpacity(0.08), width: 1),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(24),
          child: InkWell(
            onTap: () => widget.onBrowseVolume(vol.path),
            onLongPress: () {
              if (vol.isInternal) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => StorageAnalyzerScreen(
                      initialVolumePath: vol.path,
                    ),
                  ),
                );
              }
            },
            borderRadius: BorderRadius.circular(24),
            splashColor: Colors.white.withOpacity(0.15),
            highlightColor: Colors.white.withOpacity(0.08),
            child: Padding(
              padding: EdgeInsets.all(compact ? 14.0 : 16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: EdgeInsets.all(compact ? 8 : 12),
                        decoration: BoxDecoration(
                          color: iconBgColor,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: iconBorderColor, width: 1),
                        ),
                        child: Icon(iconData, color: accentColor, size: compact ? 22 : 26),
                      ),
                      SizedBox(width: compact ? 10 : 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              vol.name,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.2,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            // Mount path, e.g. /storage/emulated/0 or /storage/F929-FA97
                            Text(
                              vol.path,
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.8),
                                fontSize: compact ? 10.5 : 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: compact ? 14.0 : 12.0),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: usedPercentage,
                      backgroundColor: progressBgColor,
                      valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                      minHeight: 8,
                    ),
                  ),
                  const SizedBox(height: 8.0),
                  // free / total on one line; half-width cards drop the word "total",
                  // and each value scales down rather than overflowing
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$freeStorageStr free',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12.5),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            compact ? totalStorageStr : '$totalStorageStr total',
                            style: TextStyle(color: Colors.white.withOpacity(0.82), fontWeight: FontWeight.w500, fontSize: 12.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ShimmerPlaceholder extends StatefulWidget {
  final double width;
  final double height;
  final double borderRadius;

  const ShimmerPlaceholder({
    super.key,
    required this.width,
    required this.height,
    this.borderRadius = 8,
  });

  @override
  State<ShimmerPlaceholder> createState() => _ShimmerPlaceholderState();
}

class _ShimmerPlaceholderState extends State<ShimmerPlaceholder> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Opacity(
          opacity: 0.35 + (_controller.value * 0.35),
          child: Container(
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              color: isDark ? Colors.white.withOpacity(0.12) : Colors.black.withOpacity(0.08),
              borderRadius: BorderRadius.circular(widget.borderRadius),
            ),
          ),
        );
      },
    );
  }
}
