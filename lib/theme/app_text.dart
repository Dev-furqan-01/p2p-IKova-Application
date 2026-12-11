import 'package:material_ui/material_ui.dart';

import 'app_colors.dart';

/// Typography for the Alabaster & Ink system.
/// Uses platform font stack (Roboto/Inter-like) with optional monospace
/// for tabular figures (timestamps, key IDs, storage sizes).
abstract final class AppText {
  static TextStyle display(BuildContext context) {
    final p = Palette.of(context);
    return TextStyle(
      fontSize: 30,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.6,
      height: 1.15,
      color: p.ink,
    );
  }

  static TextStyle title(BuildContext context) {
    final p = Palette.of(context);
    return TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
      height: 1.25,
      color: p.ink,
    );
  }

  static TextStyle headline(BuildContext context) {
    final p = Palette.of(context);
    return TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      height: 1.3,
      color: p.ink,
    );
  }

  static TextStyle body(BuildContext context) {
    final p = Palette.of(context);
    return TextStyle(
      fontSize: 14.5,
      fontWeight: FontWeight.w400,
      height: 1.4,
      color: p.ink,
    );
  }

  static TextStyle bodySecondary(BuildContext context) {
    final p = Palette.of(context);
    return TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w400,
      height: 1.4,
      color: p.inkSecondary,
    );
  }

  static TextStyle caption(BuildContext context) {
    final p = Palette.of(context);
    return TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      height: 1.3,
      color: p.inkSecondary,
      letterSpacing: 0.2,
    );
  }

  /// Tabular mono for timestamps, key IDs, sizes.
  static TextStyle mono(
    BuildContext context, {
    double size = 11,
    FontWeight weight = FontWeight.w500,
    Color? color,
  }) {
    final p = Palette.of(context);
    return TextStyle(
      fontFamily: 'monospace',
      fontFeatures: const [FontFeature.tabularFigures()],
      fontSize: size,
      fontWeight: weight,
      height: 1.3,
      color: color ?? p.inkSecondary,
      letterSpacing: 0.1,
    );
  }
}
