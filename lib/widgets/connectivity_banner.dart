import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/services/chat_controller.dart';
import '../core/services/connectivity_service.dart';
import '../theme/app_text.dart';

/// Top-of-app connectivity banner.
///
///   offline    → red, "No internet connection…" (persistent)
///   restoring  → blue, "Internet connection restored. Reconnecting…"
///                (while any P2P session is still re-dialing)
///   online     → green, "You're back online!" (auto-hides after 3 s)
///
/// Internet state and P2P peer state are tracked separately: the blue
/// phase lasts only until every peer session settles (connected, idle,
/// or permanently failed).
class ConnectivityBanner extends StatefulWidget {
  const ConnectivityBanner({super.key});

  @override
  State<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends State<ConnectivityBanner> {
  final _conn = ConnectivityService.instance;
  final _cc = ChatController.instance;

  /// none | offline | restoring | online
  String _mode = 'none';
  bool _wasOffline = false;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _conn.addListener(_update);
    _cc.addListener(_update);
    _update();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _conn.removeListener(_update);
    _cc.removeListener(_update);
    super.dispose();
  }

  void _update() {
    if (!mounted) return;
    String next;
    if (_conn.isOffline) {
      _wasOffline = true;
      _hideTimer?.cancel();
      next = 'offline';
    } else if (_conn.isOnline && _wasOffline) {
      // Internet just came back — stay blue until P2P settles, then
      // flash green for 3 s.
      next = _cc.p2pBusy ? 'restoring' : 'online';
      if (next == 'online') {
        _wasOffline = false;
        _hideTimer?.cancel();
        _hideTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _mode = 'none');
        });
      }
    } else {
      next = 'none';
    }
    if (next != _mode) setState(() => _mode = next);
  }

  @override
  Widget build(BuildContext context) {
    if (_mode == 'none') return const SizedBox.shrink();

    final (bg, fg, icon, text) = switch (_mode) {
      'offline' => (
        const Color(0xFFDC2626),
        Colors.white,
        Icons.wifi_off_rounded,
        'No internet connection. Please check your network.',
      ),
      'restoring' => (
        const Color(0xFF2563EB),
        Colors.white,
        Icons.sync_rounded,
        'Internet connection restored. Reconnecting...',
      ),
      _ => (
        const Color(0xFF16A34A),
        Colors.white,
        Icons.wifi_rounded,
        "You're back online!",
      ),
    };

    return SafeArea(
      bottom: false,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        width: double.infinity,
        color: bg,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                style: AppText.body(context)
                    .copyWith(color: fg, fontSize: 12.5),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
