import 'package:flutter/material.dart';

/// Catppuccin accent colors: Mocha (dark mode) and Latte (light mode) pairs.
class Catppuccin {
  final String name;
  final Color mocha;
  final Color latte;
  const Catppuccin(this.name, this.mocha, this.latte);

  static const mochaBase = Color(0xFF1E1E2E);
  static const mochaMantle = Color(0xFF181825);

  static const all = <Catppuccin>[
    Catppuccin('Rosewater', Color(0xFFF5E0DC), Color(0xFFDC8A78)),
    Catppuccin('Flamingo', Color(0xFFF2CDCD), Color(0xFFDD7878)),
    Catppuccin('Pink', Color(0xFFF5C2E7), Color(0xFFEA76CB)),
    Catppuccin('Mauve', Color(0xFFCBA6F7), Color(0xFF8839EF)),
    Catppuccin('Red', Color(0xFFF38BA8), Color(0xFFD20F39)),
    Catppuccin('Maroon', Color(0xFFEBA0AC), Color(0xFFE64553)),
    Catppuccin('Peach', Color(0xFFFAB387), Color(0xFFFE640B)),
    Catppuccin('Yellow', Color(0xFFF9E2AF), Color(0xFFDF8E1D)),
    Catppuccin('Green', Color(0xFFA6E3A1), Color(0xFF40A02B)),
    Catppuccin('Teal', Color(0xFF94E2D5), Color(0xFF179299)),
    Catppuccin('Sky', Color(0xFF89DCEB), Color(0xFF04A5E5)),
    Catppuccin('Sapphire', Color(0xFF74C7EC), Color(0xFF209FB5)),
    Catppuccin('Blue', Color(0xFF89B4FA), Color(0xFF1E66F5)),
    Catppuccin('Lavender', Color(0xFFB4BEFE), Color(0xFF7287FD)),
  ];

  /// Accent Color option key, e.g. 'cat_mauve'.
  String get key => 'cat_${name.toLowerCase()}';

  static Catppuccin? byKey(String key) {
    for (final e in all) {
      if (e.key == key) return e;
    }
    // Accent keys from before the Catppuccin palette: nearest Catppuccin color
    const legacy = {
      'blue': 'cat_blue', 'sapphire': 'cat_sapphire', 'orange': 'cat_peach', 'peach': 'cat_peach',
      'purple': 'cat_mauve', 'green': 'cat_green', 'forest': 'cat_green', 'red': 'cat_red',
      'gold': 'cat_yellow', 'pink': 'cat_pink',
    };
    final mapped = legacy[key];
    return mapped == null ? null : byKey(mapped);
  }

  /// The palette entry whose Mocha color is [c] (the stored value), if any.
  static Catppuccin? byMocha(Color c) {
    for (final e in all) {
      if (e.mocha.toARGB32() == c.toARGB32()) return e;
    }
    return null;
  }
}
