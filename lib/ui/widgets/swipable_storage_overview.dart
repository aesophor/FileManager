import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/file_manager_provider.dart';
import '../../core/utils.dart';
import 'collapsible_section.dart';
import '../screens/storage_analyzer/storage_analyzer_screen.dart';
import '../../services/remote/remote_paths.dart';
import 'storage_card_colors.dart';
import 'unmount_dialog.dart';
import '../../services/remote/remote_client.dart';
import '../screens/network_connection_wizard_screen.dart';
import '../../models/network_connection_model.dart';
import '../../services/network_connections_service.dart';

/// Home sections drawn by [SwipableStorageOverview]: drives, folders picked
/// with Android's folder picker (SAF), network storage.
enum StorageSection { local, remote }

class SwipableStorageOverview extends StatefulWidget {
  final Function(String) onBrowseVolume;

  /// Opens the folder view at a file of [volumePath] (Storage Analysis's
  /// "Show in folder").
  final void Function(String volumePath, String filePath)? onShowFile;

  /// Which section to draw: the local volumes or the saved network connections
  /// (Home orders them separately). Both when null.
  final StorageSection? section;

  const SwipableStorageOverview({super.key, required this.onBrowseVolume, this.onShowFile, this.section});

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
      padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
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
    // Rebuild when network connections are added or removed.
    return ValueListenableBuilder<int>(
      valueListenable: NetworkConnectionsService.revision,
      builder: (context, _, __) => _buildCards(context),
    );
  }

  Widget _buildCards(BuildContext context) {
    final provider = context.watch<FileManagerProvider>();
    // Folders picked with Android's folder picker whose files are on this
    // phone, after the drives (not a whole drive picked as a folder: that
    // drive has its card)
    final folders = provider.folderVolumes.where((v) => !provider.isDriveFolder(v)).toList();
    final volumes = provider.storageVolumes;
    // Saved network storage (SMB / FTP / SFTP / WebDAV) after the local volumes.
    final connections = NetworkConnectionsService.getConnections().where((c) => c.isRemoteStorage).toList();

    final showLocal = widget.section != StorageSection.remote;
    final showRemote = widget.section == null || widget.section == StorageSection.remote;
    // Show shimmering skeleton loading card while spaces are being calculated
    if (showLocal && (volumes.isEmpty || provider.totalStorageBytes == 0)) {
      return _buildSkeletonCard(context, isMultiVolume: volumes.length > 1);
    }

    // Lay cards out side by side (two per row) instead of a swipeable carousel.
    // Same card size in every section (half width once there is more than one card).
    final bool compact = provider.storageVolumes.length + folders.length + connections.length > 1;
    List<Widget> rowsOf(List<Widget Function(bool compact)> cards) {
      final rows = <Widget>[];
      for (var i = 0; i < cards.length; i += 2) {
        final pair = cards.sublist(i, i + 2 > cards.length ? cards.length : i + 2);
        rows.add(Padding(
          padding: EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var j = 0; j < pair.length; j++) ...[
                  if (j > 0) const SizedBox(width: 12),
                  Expanded(child: pair[j](compact)),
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
      return rows;
    }

    final remoteCollapsed = provider.isHomeSectionCollapsed('remote');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showLocal) ...rowsOf([for (final vol in [...volumes, ...folders]) (c) => _buildVolumeCard(context, provider, vol, c)]),
        // Saved network connections get their own section
        // Shown even with no connections yet: its title has the add button
        if (showRemote) ...[
          Padding(
            // Same style as the "Local Storage" title (home_screen.dart)
            padding: EdgeInsets.fromLTRB(16.0, showLocal ? 12.0 : 4.0, 4.0, 2.0),
            child: Row(
              children: [
                CollapsibleSectionTitle(
                  title: 'Remote Storage',
                  collapsed: remoteCollapsed,
                  onTap: () => provider.toggleHomeSectionCollapsed('remote'),
                ),
                const Spacer(),
                // Same Connect to Server button as the storage switcher's. 20px
                // tall, under the title's 22px arrow, so the row is exactly as tall
                // as "Local Storage"'s and the gap to the cards matches
                IconButton(
                  icon: const Icon(Icons.add_link_rounded, size: 20),
                  tooltip: 'Connect to Server',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 44, height: 20),
                  style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const NetworkConnectionWizardScreen()),
                  ),
                ),
              ],
            ),
          ),
          CollapsibleSectionBody(
            collapsed: remoteCollapsed,
            child: Column(
              children: rowsOf([for (final conn in connections) (c) => _buildNetworkCard(context, conn, c)]),
            ),
          ),
        ],
      ],
    );
  }

  /// Card for a saved network connection: no capacity (not queried), just
  /// the name and address. Tap opens it like the drawer entry does.
  Widget _buildNetworkCard(BuildContext context, NetworkConnectionModel conn, bool compact) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final IconData iconData = switch (conn.type) {
      'LAN/SMB' => Icons.dns_rounded,
      'FTP' => Icons.swap_horizontal_circle_rounded,
      'SFTP' => Icons.vpn_lock_rounded,
      'WebDav' => Icons.web_rounded,
      'GDrive' => Icons.add_to_drive_rounded,
      'saf' => Icons.cloud_outlined,
      _ => Icons.wifi,
    };
    final scheme = switch (conn.type) {
      'LAN/SMB' => 'smb',
        'FTP' => conn.protocol == 'ftpes' || conn.protocol == 'ftps' ? 'ftps' : 'ftp',
      'SFTP' => 'sftp',
      'WebDav' => conn.protocol == 'https' ? 'https' : 'http',
      'GDrive' => 'gdrive',
      _ => conn.type.toLowerCase(),
    };
    final root = conn.rootPath == '/' ? '' : conn.rootPath;
    // (A cloud app's folder: no address of its own)
    final address = conn.type == 'saf' ? conn.hostLabel : '$scheme://${conn.host}$root';
    final typeLabel = conn.type == 'LAN/SMB' ? 'SMB' : (conn.type == 'WebDav' ? 'WebDAV' : conn.type == 'GDrive' ? 'Google Drive' : conn.type);

    // Settings > Appearance > Storage Card Colors (built-in purple by default)
    final cardStyle = StorageCardStyle.forKind('remote', context.read<FileManagerProvider>(), Theme.of(context));
    final gradientColors = cardStyle.gradient;
    final accentColor = cardStyle.accent;
    final iconBgColor = isDark ? accentColor.withOpacity(0.15) : Colors.white.withOpacity(0.25);
    final iconBorderColor = isDark ? accentColor.withOpacity(0.3) : Colors.white.withOpacity(0.4);

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: gradientColors, begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: isDark ? Colors.black.withOpacity(0.2) : Colors.black.withOpacity(0.06),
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
          // Browse it in the normal folder view, like a storage volume
          onTap: () => widget.onBrowseVolume(RemotePaths.rootFor(conn)),
          onLongPress: () => confirmUnmount(context, conn),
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
                            conn.displayName,
                            style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold, letterSpacing: 0.2),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            address,
                            style: TextStyle(color: Colors.white.withOpacity(0.8), fontSize: compact ? 10.5 : 11.5, fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: compact ? 14.0 : 12.0),
                // Volume usage like the local cards when the server reports it;
                // otherwise (FTP, share list, offline, still asking) type · user
                FutureBuilder<RemoteSpace?>(
                  future: context.read<FileManagerProvider>().remoteSpace(conn),
                  builder: (context, snap) {
                    final space = snap.data;
                    if (space == null || space.total <= 0) {
                      return Row(
                        children: [
                          Icon(Icons.lan_outlined, size: 14, color: Colors.white.withOpacity(0.82)),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              // Google Drive: the account (username holds the OAuth client id)
                              conn.type == 'saf'
                                  ? conn.hostLabel
                                  : conn.type == 'GDrive'
                                  ? '$typeLabel · ${conn.host}'
                                  : conn.username.isEmpty ? '$typeLabel · Guest' : '$typeLabel · ${conn.username}',
                              style: TextStyle(color: Colors.white.withOpacity(0.82), fontWeight: FontWeight.w500, fontSize: 12.5),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: space.used / space.total,
                            backgroundColor: isDark ? Colors.white.withOpacity(0.12) : Colors.white.withOpacity(0.3),
                            valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                            minHeight: 8,
                          ),
                        ),
                        const SizedBox(height: 8.0),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '${FileUtils.formatBytes(space.used, compact ? 1 : 2)} used',
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12.5),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  compact
                                      ? FileUtils.formatBytes(space.total, 1)
                                      : '${FileUtils.formatBytes(space.total, 2)} total',
                                  style: TextStyle(color: Colors.white.withOpacity(0.82), fontWeight: FontWeight.w500, fontSize: 12.5),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVolumeCard(BuildContext context, FileManagerProvider provider, StorageVolume vol, bool compact) {
    final theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;


    int totalBytes;
    int usedBytes;

    // Real numbers only (0 until measured), never made-up capacities
    if (vol.isInternal) {
      totalBytes = provider.totalStorageBytes;
      usedBytes = provider.usedStorageBytes;
    } else {
      totalBytes = vol.totalBytes;
      usedBytes = vol.usedBytes;
    }

    final double usedPercentage = totalBytes > 0 ? (usedBytes / totalBytes) : 0.0;

    // Format with 2 decimals to display precise storage e.g. 64.82 GB used / 128.00 GB total
    final String totalStorageStr = FileUtils.formatBytes(totalBytes, compact ? 1 : 2);
    final String usedStorageStr = FileUtils.formatBytes(usedBytes, compact ? 1 : 2);

    // Gradients & Colors tailored by storage type
    List<Color> gradientColors;
    IconData iconData;
    Color accentColor;

    // Colors: Settings > Appearance > Storage Card Colors, else the built-in look
    final folder = vol.safConn;
    // A picked folder takes the colors of the storage it's on
    // (Another app's storage, e.g. Termux: in the internal storage)
    final home = folder == null
        ? vol
        : RemotePaths.isRemote(vol.path)
            ? provider.storageVolumes.where((s) => s.isInternal).firstOrNull
            : provider.storageVolumes
                .where((s) => vol.path == s.path || vol.path.startsWith('${s.path}/'))
                .firstOrNull;
    final kind = home == null
        ? 'sd'
        : home.isInternal ? 'internal' : (home.isUsb ? 'usb' : 'sd');
    // No usage known (another app's storage)
    final noUsage = folder != null && totalBytes <= 0;
    final cardStyle = StorageCardStyle.forKind(kind, provider, theme);
    gradientColors = cardStyle.gradient;
    accentColor = cardStyle.accent;
    iconData = folder != null
        ? Icons.folder_outlined
        : vol.isInternal
        ? Icons.phone_android_outlined // same glyph as Files by Google
        : (vol.isUsb ? Icons.usb_rounded : Icons.sd_card_outlined);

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
            // Long press: Storage Analysis of this volume (internal, SD, USB);
            // a picked folder: Unmount, like the remote cards
            onLongPress: folder != null ? () => confirmUnmount(context, folder) : () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => StorageAnalyzerScreen(
                    initialVolumePath: vol.path,
                    onShowInFolder: widget.onShowFile == null ? null : (file) => widget.onShowFile!(vol.path, file),
                  ),
                ),
              );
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
                              // (Another app's storage: where its files really are, when
                              // the app says; else its address, as the address bar shows it)
                              RemotePaths.isRemote(vol.path) ? (vol.safConn?.safRealPath ?? RemotePaths.display(vol.path)) : vol.path,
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
                  if (noUsage)
                    Row(
                      children: [
                        Icon(Icons.folder_open_rounded, size: 14, color: Colors.white.withOpacity(0.82)),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            RemotePaths.isRemote(vol.path) ? 'Folder from an app' : 'Folder',
                            style: TextStyle(color: Colors.white.withOpacity(0.82), fontWeight: FontWeight.w500, fontSize: 12.5),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    )
                  else ...[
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
                  // used / total on one line; half-width cards drop the word "total",
                  // and each value scales down rather than overflowing
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$usedStorageStr used',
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
