import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// 1px hairline divider respecting the design system.
class Hairline extends StatelessWidget {
  const Hairline({super.key, this.indent = 0, this.strong = false});

  final double indent;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      height: 1,
      margin: EdgeInsets.only(left: indent),
      color: strong ? p.hairlineStrong : p.hairline,
    );
  }
}

/// White/dark card with a 1px hairline border and 14px radius.
class HairlineCard extends StatelessWidget {
  const HairlineCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 14,
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? p.card,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: p.hairline),
      ),
      child: child,
    );
  }
}

/// Small uppercase section label used above grouped lists.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.padding});

  final String text;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Text(
        text.toUpperCase(),
        style: AppText.caption(context)
            .copyWith(letterSpacing: 0.9, fontWeight: FontWeight.w600),
      ),
    );
  }
}
