import 'package:flutter/material.dart';

import '../../providers/file_manager_provider.dart';
import '../../core/catppuccin.dart';

/// Gradient + accent for a Home storage card built from one base color.
class StorageCardStyle {
  final List<Color> gradient;
  final Color accent;
  const StorageCardStyle(this.gradient, this.accent);

  /// Dark mode: a deep two-tone of the color with a light accent (bar / icon);
  /// light mode: the color itself with white accents (same scheme as the
  /// built-in SD / USB / remote cards). Catppuccin colors get their own look.
  factory StorageCardStyle.from(Color base, bool isDark) {
    final cat = Catppuccin.byMocha(base);
    if (cat != null) {
      if (isDark) {
        // Mocha base / mantle tinted with the accent; the accent itself for bar / icon
        return StorageCardStyle([
          Color.alphaBlend(cat.mocha.withValues(alpha: 0.26), Catppuccin.mochaBase),
          Color.alphaBlend(cat.mocha.withValues(alpha: 0.10), Catppuccin.mochaMantle),
        ], cat.mocha);
      }
      final hsl = HSLColor.fromColor(cat.latte);
      return StorageCardStyle(
        [cat.latte, hsl.withLightness((hsl.lightness - 0.07).clamp(0.0, 1.0)).toColor()],
        Colors.white,
      );
    }
    final hsl = HSLColor.fromColor(base);
    HSLColor at(double l) => hsl.withLightness(l.clamp(0.0, 1.0));
    if (isDark) {
      return StorageCardStyle(
        [at(0.30).toColor(), at(0.17).toColor()],
        at(0.74).toColor(),
      );
    }
    final mid = hsl.lightness.clamp(0.38, 0.55);
    return StorageCardStyle([at(mid).toColor(), at(mid - 0.06).toColor()], Colors.white);
  }

  /// The built-in look of each card kind ('internal' follows the accent color).
  factory StorageCardStyle.builtIn(String kind, ThemeData theme, bool isDark) {
    final primary = theme.colorScheme.primary;
    return switch (kind) {
      'internal' => StorageCardStyle(
          isDark
              ? [
                  Color.alphaBlend(primary.withValues(alpha: 0.15), const Color(0xFF181818)),
                  Color.alphaBlend(primary.withValues(alpha: 0.05), const Color(0xFF0C0C0C)),
                ]
              : [primary, primary.withValues(alpha: 0.82)],
          isDark ? primary : Colors.white,
        ),
      'sd' => StorageCardStyle(
          isDark ? const [Color(0xFF312E81), Color(0xFF1E1B4B)] : const [Color(0xFF4F46E5), Color(0xFF4338CA)],
          isDark ? const Color(0xFF818CF8) : Colors.white,
        ),
      'usb' => StorageCardStyle(
          isDark ? const [Color(0xFF115E59), Color(0xFF0F4C46)] : const [Color(0xFF0D9488), Color(0xFF0F766E)],
          isDark ? const Color(0xFF2DD4BF) : Colors.white,
        ),
      _ => StorageCardStyle(
          isDark ? const [Color(0xFF4C1D95), Color(0xFF2E1065)] : const [Color(0xFF7C3AED), Color(0xFF6D28D9)],
          isDark ? const Color(0xFFC4B5FD) : Colors.white,
        ),
    };
  }

  /// The card's style: the color picked in Settings, else the built-in look.
  factory StorageCardStyle.forKind(String kind, FileManagerProvider provider, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final custom = provider.cardColor(kind);
    return custom != null ? StorageCardStyle.from(custom, isDark) : StorageCardStyle.builtIn(kind, theme, isDark);
  }
}

/// Settings > Appearance & Themes > Storage Card Colors.
class StorageCardColorsSheet extends StatelessWidget {
  final FileManagerProvider provider;
  const StorageCardColorsSheet({super.key, required this.provider});

  static Future<void> show(BuildContext context, FileManagerProvider provider) {
    final theme = Theme.of(context);
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StorageCardColorsSheet(provider: provider),
    );
  }

  static const _labels = {
    'internal': ('Internal Storage', Icons.phone_android_outlined),
    'sd': ('SD Card', Icons.sd_card_outlined),
    'usb': ('USB Drive', Icons.usb_rounded),
    'remote': ('Remote Storage', Icons.dns_rounded),
  };

  /// What "Default" looks like for each kind (internal follows the accent color).
  static Color defaultColor(String kind, ThemeData theme) => switch (kind) {
        'internal' => theme.colorScheme.primary,
        'sd' => const Color(0xFF4F46E5),
        'usb' => const Color(0xFF0D9488),
        _ => const Color(0xFF7C3AED),
      };


  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Storage Card Colors', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(
                'Colors of the storage cards on Home',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
              ),
              for (final kind in FileManagerProvider.cardKinds) ...[
                const SizedBox(height: 18),
                _kindRow(context, kind, isDark),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _kindRow(BuildContext context, String kind, bool isDark) {
    final theme = Theme.of(context);
    final (label, icon) = _labels[kind]!;
    final custom = provider.cardColor(kind);
    final style = StorageCardStyle.forKind(kind, provider, theme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Preview of the card's colors
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: style.gradient, begin: Alignment.topLeft, end: Alignment.bottomRight),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(icon, size: 20, color: style.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
              ),
              Text(custom == null ? 'Default' : 'Custom', style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 12)),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              _swatch(
                context,
                color: defaultColor(kind, theme),
                selected: custom == null,
                tooltip: 'Default',
                isDefault: true,
                onTap: () => provider.setCardColor(kind, null),
              ),
              // Catppuccin: stored as the Mocha color, shown as Mocha / Latte
              for (final c in Catppuccin.all)
                _swatch(
                  context,
                  color: isDark ? c.mocha : c.latte,
                  selected: custom?.toARGB32() == c.mocha.toARGB32(),
                  tooltip: c.name,
                  onTap: () => provider.setCardColor(kind, c.mocha),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _swatch(
    BuildContext context, {
    required Color color,
    required bool selected,
    required String? tooltip,
    required VoidCallback onTap,
    bool isDefault = false,
  }) {
    final theme = Theme.of(context);
    final dot = GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? theme.colorScheme.onSurface : Colors.transparent,
            width: 2.5,
          ),
        ),
        child: isDefault
            ? const Icon(Icons.restart_alt_rounded, size: 16, color: Colors.white)
            : (selected
                ? Icon(Icons.check, size: 16, color: isDefault || theme.brightness == Brightness.light ? Colors.white : Catppuccin.mochaBase)
                : null),
      ),
    );
    return tooltip == null ? dot : Tooltip(message: tooltip, child: dot);
  }
}
