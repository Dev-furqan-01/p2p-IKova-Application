import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Bundled default avatars — one is picked at random per peer each
/// time the app launches.
const _avatarAssets = [
  'assets/profile-icons/avatar-design.png',
  'assets/profile-icons/boy.png',
  'assets/profile-icons/girl.png',
  'assets/profile-icons/girl (1).png',
  'assets/profile-icons/human.png',
  'assets/profile-icons/male.png',
  'assets/profile-icons/man.png',
  'assets/profile-icons/man (1).png',
  'assets/profile-icons/woman.png',
  'assets/profile-icons/woman (1).png',
];

/// Per-session avatar picks — random on every app launch, but stable
/// within a session so rebuilds don't reshuffle the image.
final _avatarRandom = Random();
final _avatarPicks = <String, int>{};

int _avatarIndexFor(String id) => _avatarPicks.putIfAbsent(
  id,
  () => _avatarRandom.nextInt(_avatarAssets.length),
);

/// Circular avatar with a profile image (or initials fallback),
/// optional online dot and verified badge.
class PeerAvatar extends StatelessWidget {
  const PeerAvatar({
    super.key,
    required this.peer,
    this.size = 48,
    this.showStatus = true,
    this.showVerified = true,
  });

  final Peer peer;
  final double size;
  final bool showStatus;
  final bool showVerified;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final initials = peer.name
        .split(' ')
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w[0])
        .join()
        .toUpperCase();

    final dotSize = size * 0.28;
    final badgeSize = size * 0.36;

    Widget initialsCircle() => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: peer.avatarColor,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        initials,
        style: TextStyle(
          color: Colors.white,
          fontSize: size * 0.36,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
      ),
    );

    // Random pick per peer, re-rolled on every app launch.
    final avatarAsset = _avatarAssets[_avatarIndexFor(peer.id)];

    return SizedBox(
      width: size + (showStatus ? 6 : 0),
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          ClipOval(
            child: Image.asset(
              avatarAsset,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => initialsCircle(),
            ),
          ),
          if (showStatus && peer.status != PeerStatus.offline)
            Positioned(
              right: showVerified ? badgeSize * 0.45 : 0,
              bottom: 0,
              child: Container(
                width: dotSize,
                height: dotSize,
                decoration: BoxDecoration(
                  color: peer.status == PeerStatus.online
                      ? p.online
                      : p.inkSecondary,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.card, width: 2),
                ),
              ),
            ),
          if (showVerified && peer.isVerified)
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: badgeSize,
                height: badgeSize,
                decoration: BoxDecoration(
                  color: p.accent,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.card, width: 2),
                ),
                child: Icon(
                  Icons.verified,
                  size: badgeSize * 0.62,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Small status dot used in compact contexts (chat header, contact rows).
class StatusDot extends StatelessWidget {
  const StatusDot(this.status, {super.key, this.size = 8});

  final PeerStatus status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: status == PeerStatus.online
            ? p.online
            : status == PeerStatus.away
            ? p.inkSecondary
            : p.hairlineStrong,
        shape: BoxShape.circle,
      ),
    );
  }
}

/// Primary cobalt button with generous radius.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = true,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final child = FilledButton.icon(
      onPressed: onPressed,
      icon: icon != null ? Icon(icon, size: 18) : const SizedBox.shrink(),
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: p.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: p.hairlineStrong,
        disabledForegroundColor: p.inkSecondary,
        minimumSize: const Size.fromHeight(50),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
    return expand ? SizedBox(width: double.infinity, child: child) : child;
  }
}

/// Outlined secondary button (hairline border, subtle fill).
class SecondaryButton extends StatelessWidget {
  const SecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: icon != null ? Icon(icon, size: 18) : const SizedBox.shrink(),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: p.ink,
          backgroundColor: p.card,
          side: BorderSide(color: p.hairlineStrong),
          minimumSize: const Size.fromHeight(48),
          textStyle: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
    );
  }
}

/// Quiet text link button.
class QuietLink extends StatelessWidget {
  const QuietLink(this.label, {super.key, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        child: Text(
          label,
          style: AppText.body(context).copyWith(
            color: p.accent,
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
        ),
      ),
    );
  }
}
