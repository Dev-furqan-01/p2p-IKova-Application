import 'package:material_ui/material_ui.dart';

/// Alabaster & Ink — minimal editorial palette.
/// 1px hairlines, generous breathing room, no heavy shadows.
abstract final class AppColors {
  // Light
  static const Color lightCanvas = Color(0xFFFAF9F6);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightSubtle = Color(0xFFF2F0EB);
  static const Color lightInk = Color(0xFF141413);
  static const Color lightInkSecondary = Color(0xFF6E6D68);
  static const Color lightAccent = Color(0xFF254EDB);
  static const Color lightAccentSoft = Color(0xFFEAEEFB);
  static const Color lightOnline = Color(0xFF16A34A);
  static const Color lightHairline = Color(0xFFEAE8E2);
  static const Color lightHairlineStrong = Color(0xFFDCD9D1);
  static const Color lightDanger = Color(0xFFDC2626);

  // Dark
  static const Color darkCanvas = Color(0xFF0C0D10);
  static const Color darkCard = Color(0xFF14161B);
  static const Color darkSubtle = Color(0xFF1C1F26);
  static const Color darkInk = Color(0xFFF4F2EC);
  static const Color darkInkSecondary = Color(0xFF9296A3);
  static const Color darkAccent = Color(0xFF4F75FF);
  static const Color darkAccentSoft = Color(0xFF1B2440);
  static const Color darkOnline = Color(0xFF22C55E);
  static const Color darkHairline = Color(0xFF242832);
  static const Color darkHairlineStrong = Color(0xFF2E3340);
  static const Color darkDanger = Color(0xFFF87171);
}

/// Runtime palette resolved from [Brightness].
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.canvas,
    required this.card,
    required this.subtle,
    required this.ink,
    required this.inkSecondary,
    required this.accent,
    required this.accentSoft,
    required this.online,
    required this.hairline,
    required this.hairlineStrong,
    required this.danger,
    required this.isDark,
  });

  final Color canvas;
  final Color card;
  final Color subtle;
  final Color ink;
  final Color inkSecondary;
  final Color accent;
  final Color accentSoft;
  final Color online;
  final Color hairline;
  final Color hairlineStrong;
  final Color danger;
  final bool isDark;

  static const light = Palette(
    canvas: AppColors.lightCanvas,
    card: AppColors.lightCard,
    subtle: AppColors.lightSubtle,
    ink: AppColors.lightInk,
    inkSecondary: AppColors.lightInkSecondary,
    accent: AppColors.lightAccent,
    accentSoft: AppColors.lightAccentSoft,
    online: AppColors.lightOnline,
    hairline: AppColors.lightHairline,
    hairlineStrong: AppColors.lightHairlineStrong,
    danger: AppColors.lightDanger,
    isDark: false,
  );

  static const dark = Palette(
    canvas: AppColors.darkCanvas,
    card: AppColors.darkCard,
    subtle: AppColors.darkSubtle,
    ink: AppColors.darkInk,
    inkSecondary: AppColors.darkInkSecondary,
    accent: AppColors.darkAccent,
    accentSoft: AppColors.darkAccentSoft,
    online: AppColors.darkOnline,
    hairline: AppColors.darkHairline,
    hairlineStrong: AppColors.darkHairlineStrong,
    danger: AppColors.darkDanger,
    isDark: true,
  );

  static Palette of(BuildContext context) =>
      Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(ThemeExtension<Palette>? other, double t) => this;
}
