import 'package:flutter/material.dart';
import '../ui/widgets/context_menu.dart';

class AppTheme {
  static final _buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  static const Color seedColor = Color(0xFF369FE7);
  
  static ThemeData getAppTheme({
    required bool light,
    bool pitchBlack = false,
    Color? seed,
    ColorScheme? customScheme,
    String fontFamily = 'default',
  }) {
    final rawColor = seed ?? seedColor;
    final brightness = light ? Brightness.light : Brightness.dark;

    ColorScheme colorScheme;
    if (customScheme != null) {
      colorScheme = customScheme.copyWith(brightness: brightness);
    } else {
      final baseScheme = ColorScheme.fromSeed(
        seedColor: rawColor,
        brightness: brightness,
        contrastLevel: 0.05,
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      );
      colorScheme = baseScheme.copyWith(
        primary: rawColor,
      );
    }

    final effectivePrimary = colorScheme.primary;
    final mainColorMultiplier = pitchBlack ? 0.1 : 0.8;
    final pitchGrey = pitchBlack ? const Color.fromARGB(255, 20, 20, 20) : const Color.fromARGB(255, 35, 35, 35);
    final pitchBlackColor = pitchBlack ? const Color.fromARGB(255, 0, 0, 0) : null;

    int getColorAlpha(int a) => (a * mainColorMultiplier).round();
    Color getMainColorWithAlpha(int a) => effectivePrimary.withAlpha(getColorAlpha(a));

    final cardColor = Color.alphaBlend(
      getMainColorWithAlpha(35),
      light ? const Color.fromARGB(255, 255, 255, 255) : pitchGrey,
    );

    // System default font unless the user imported their own font file
    final String? effectiveFontFamily = fontFamily == 'custom' ? 'CustomFont' : null;

    return ThemeData(
      brightness: brightness,
      useMaterial3: true,
      colorScheme: colorScheme,
      fontFamily: effectiveFontFamily,
      fontFamilyFallback: const ['sans-serif', 'Roboto'],
      scaffoldBackgroundColor: pitchBlackColor ?? (light ? Color.alphaBlend(effectivePrimary.withAlpha(10), Colors.white) : null),
      splashColor: Colors.transparent,
      highlightColor: light ? Colors.black.withAlpha(20) : Colors.white.withAlpha(pitchBlackColor == null ? 10 : 25),
      disabledColor: light ? const Color.fromARGB(200, 160, 160, 160) : const Color.fromARGB(200, 60, 60, 60),
      applyElevationOverlayColor: false,
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: pitchBlackColor ?? (light ? Color.alphaBlend(effectivePrimary.withAlpha(25), Colors.white) : null),
        actionsIconTheme: IconThemeData(
          color: light ? const Color.fromARGB(200, 40, 40, 40) : const Color.fromARGB(200, 233, 233, 233),
        ),
        iconTheme: IconThemeData(
          color: light ? const Color.fromARGB(200, 40, 40, 40) : const Color.fromARGB(200, 233, 233, 233),
        ),
        titleTextStyle: TextStyle(
          color: light ? Colors.black.withAlpha(160) : Colors.white.withAlpha(210),
          fontSize: 20,
          fontWeight: FontWeight.w600,
          fontFamily: effectiveFontFamily,
        ),
      ),
      secondaryHeaderColor: light ? const Color.fromARGB(200, 240, 240, 240) : const Color.fromARGB(222, 10, 10, 10),
      iconTheme: IconThemeData(
        color: light ? const Color.fromARGB(200, 40, 40, 40) : const Color.fromARGB(200, 233, 233, 233),
      ),
      shadowColor: light ? const Color.fromARGB(180, 100, 100, 100) : const Color.fromARGB(222, 10, 10, 10),
      dividerTheme: const DividerThemeData(
        thickness: 4,
        indent: 0.0,
        endIndent: 0.0,
      ),
      cardColor: cardColor,
      cardTheme: CardThemeData(
        elevation: 12.0,
        color: Color.alphaBlend(
          getMainColorWithAlpha(45),
          light ? const Color.fromARGB(255, 255, 255, 255) : pitchGrey,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14.0 * 1.5),
        ),
      ),
      dialogTheme: DialogThemeData(
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24.0 * 1.5)),
        backgroundColor: light
            ? Color.alphaBlend(getMainColorWithAlpha(60), Colors.white)
            : Color.alphaBlend(getMainColorWithAlpha(20), pitchBlackColor ?? const Color.fromARGB(255, 12, 12, 12)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        surfaceTintColor: Colors.transparent,
        // Same look for every menu, also ones that don't set it themselves
        elevation: ContextMenu.elevation,
        shape: ContextMenu.shape,
        position: ContextMenu.position,
        color: light ? Color.alphaBlend(cardColor.withAlpha(180), Colors.white) : Color.alphaBlend(cardColor.withAlpha(180), Colors.black),
      ),
      // Swipe toasts away sideways, not down
      snackBarTheme: const SnackBarThemeData(dismissDirection: DismissDirection.horizontal),
      // Most buttons set 12px corners by hand; make that the default so the
      // rest don't fall back to Material 3's pill shape
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: _buttonShape)),
      elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(shape: _buttonShape)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: _buttonShape)),
      // Text buttons (Cancel, Skip, ...) too: their press highlight was a pill
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: _buttonShape)),
    );
  }

  static ThemeData get lightTheme => getAppTheme(light: true);
  static ThemeData get darkTheme => getAppTheme(light: false);
}
