import 'package:material_ui/material_ui.dart';

/// iKova brand mark — app logo asset with rounded clipping.
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 38});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: Image.asset(
        'assets/iKova_logo.jpg',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary,
            borderRadius: BorderRadius.circular(size * 0.28),
          ),
          child: Icon(
            Icons.fingerprint,
            color: Colors.white,
            size: size * 0.58,
          ),
        ),
      ),
    );
  }
}
