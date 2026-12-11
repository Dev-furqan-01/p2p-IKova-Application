import 'package:material_ui/material_ui.dart';

import '../core/services/settings_store.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Chat wallpaper picker — a small set of solid colors stored as an
/// argb int in [SettingsStore]. "Default" restores the theme canvas.
class WallpaperPicker {
  WallpaperPicker._();

  /// Preset wallpapers (argb). Kept subtle — chat bubbles carry the
  /// contrast, the wallpaper is a soft backdrop.
  static const presets = <int>[
    0xFFF4F1EA, // alabaster (default-ish)
    0xFFE9EDF7, // mist blue
    0xFFEAF3EC, // sage
    0xFFF7ECEC, // blush
    0xFFEEE9F6, // lavender
    0xFFE8F0F2, // pale cyan
    0xFFF5EFE2, // sand
    0xFFEDEDED, // graphite light
  ];

  static void show(BuildContext context) {
    final p = Palette.of(context);
    final current = SettingsStore.instance.wallpaperColor;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Chat wallpaper', style: AppText.headline(ctx)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: GridView.count(
                crossAxisCount: 4,
                // Cells must fit swatch (56) + gap + caption (~78px);
                // square cells overflow by ~5px.
                childAspectRatio: 0.85,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                children: [
                  _Swatch(
                    color: null,
                    label: 'Default',
                    palette: p,
                    selected: current == null,
                    onTap: () {
                      SettingsStore.instance.setWallpaperColor(null);
                      Navigator.pop(ctx);
                    },
                  ),
                  for (final argb in presets)
                    _Swatch(
                      color: Color(argb),
                      palette: p,
                      selected: current == argb,
                      onTap: () {
                        SettingsStore.instance.setWallpaperColor(argb);
                        Navigator.pop(ctx);
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.palette,
    required this.selected,
    required this.onTap,
    this.label,
  });

  final Color? color;
  final String? label;
  final Palette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: color ?? palette.canvas,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? palette.accent : palette.hairline,
                width: selected ? 2.5 : 1,
              ),
            ),
            child: color == null
                ? Icon(
                    Icons.format_color_reset,
                    size: 20,
                    color: palette.inkSecondary,
                  )
                : null,
          ),
          if (label != null) ...[
            const SizedBox(height: 4),
            Text(label!, style: AppText.caption(context)),
          ],
        ],
      ),
    );
  }
}
