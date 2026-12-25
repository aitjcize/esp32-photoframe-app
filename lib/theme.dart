import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';

/// The app's look: a plain wall, so that the only strong color on a screen is
/// the photos'. The walnut of the app's icon marks what can be tapped.
ThemeData appTheme(Brightness brightness) {
  final light = brightness == Brightness.light;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF7A4E2B),
        brightness: brightness,
      ).copyWith(
        primary: light ? const Color(0xFF7A4A28) : const Color(0xFFE2B48C),
        onPrimary: light ? Colors.white : const Color(0xFF3A2110),
        surface: light ? const Color(0xFFF1F2F1) : const Color(0xFF161817),
        onSurface: light ? const Color(0xFF1B1E1D) : const Color(0xFFE7E9E8),
        onSurfaceVariant: light
            ? const Color(0xFF5E6462)
            : const Color(0xFFA5ACA9),
        surfaceContainerLowest: light ? Colors.white : const Color(0xFF1E2120),
        surfaceContainerLow: light ? Colors.white : const Color(0xFF1E2120),
        surfaceContainer: light ? Colors.white : const Color(0xFF1E2120),
        surfaceContainerHigh: light
            ? const Color(0xFFFAFBFA)
            : const Color(0xFF272B29),
        surfaceContainerHighest: light
            ? const Color(0xFFE2E5E3)
            : const Color(0xFF313634),
        secondaryContainer: light
            ? const Color(0xFFE6DDD5)
            : const Color(0xFF4A3A2D),
        onSecondaryContainer: light
            ? const Color(0xFF3F2713)
            : const Color(0xFFF1DECD),
        outline: light ? const Color(0xFF8B928F) : const Color(0xFF7C8481),
        outlineVariant: light
            ? const Color(0xFFD7DBD9)
            : const Color(0xFF363B39),
        surfaceTint: Colors.transparent,
      );
  final base = ThemeData(colorScheme: scheme);
  // Material tracks small text out, which looks foreign next to iOS's own
  TextStyle? tight(TextStyle? s, {FontWeight? weight, double? size}) =>
      s?.copyWith(letterSpacing: 0, fontWeight: weight, fontSize: size);
  final t = base.textTheme;
  final text = t.copyWith(
    headlineMedium: tight(t.headlineMedium, weight: FontWeight.w700, size: 30),
    titleLarge: tight(t.titleLarge, weight: FontWeight.w600, size: 20),
    titleMedium: tight(t.titleMedium, weight: FontWeight.w600),
    titleSmall: tight(t.titleSmall, weight: FontWeight.w600),
    bodyLarge: tight(t.bodyLarge),
    bodyMedium: tight(t.bodyMedium),
    bodySmall: tight(t.bodySmall),
    labelLarge: tight(t.labelLarge, weight: FontWeight.w600),
    labelMedium: tight(t.labelMedium),
    labelSmall: tight(t.labelSmall),
  );
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
  );
  return base.copyWith(
    textTheme: text,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 64,
      backgroundColor: scheme.surfaceContainerLowest,
      elevation: 0,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      showDragHandle: true,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 46),
        shape: buttonShape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 46),
        shape: buttonShape,
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      elevation: 2,
      highlightElevation: 2,
    ),
    chipTheme: ChipThemeData(
      showCheckmark: false,
      backgroundColor: scheme.surfaceContainerLowest,
      side: BorderSide(color: scheme.outlineVariant),
      shape: const StadiumBorder(),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      },
    ),
  );
}
