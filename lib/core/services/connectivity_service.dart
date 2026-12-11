import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// Device internet connectivity — separate from P2P peer state.
///
/// Sources:
///  - connectivity_plus interface events (Wi-Fi ↔ mobile data switches)
///  - a real reachability probe (HTTP GET to a lightweight endpoint) so a
///    connected-but-dead network (captive portal, DNS failure) still
///    reports offline
///
/// Status only changes on real transitions — duplicate OS events and
/// probe flaps are deduplicated. UI listens via [addListener]; logic
/// can poll [isOnline] or [status].
enum NetStatus { unknown, online, offline }

class ConnectivityService extends ChangeNotifier {
  ConnectivityService._();
  static final ConnectivityService instance = ConnectivityService._();

  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  Timer? _probeTimer;
  Timer? _debounce;

  NetStatus _status = NetStatus.unknown;
  NetStatus get status => _status;
  bool get isOnline => _status == NetStatus.online;
  bool get isOffline => _status == NetStatus.offline;

  /// Probe target — Google 204 endpoint, ~0 bytes, reliable worldwide.
  static const _probeUrl = 'https://www.google.com/generate_204';
  static const _probeTimeout = Duration(seconds: 4);
  static const _probeInterval = Duration(seconds: 20);

  bool _started = false;

  /// Call once from main(). Idempotent.
  void start() {
    if (_started) return;
    _started = true;
    _sub = _connectivity.onConnectivityChanged.listen((_) => _scheduleVerify());
    // Periodic probe catches "interface up, internet dead" cases the
    // OS won't report (DNS failure, captive portal, upstream drop).
    _probeTimer = Timer.periodic(_probeInterval, (_) => _verify());
    unawaited(_verify());
  }

  /// Force an immediate probe — used on app resume.
  Future<void> verifyNow() => _verify();

  void _scheduleVerify() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _verify);
  }

  /// One reachability probe. Only notifies listeners on a real
  /// online↔offline transition.
  Future<void> _verify() async {
    final online = await _probe();
    final next = online ? NetStatus.online : NetStatus.offline;
    if (next == _status) return;
    _status = next;
    debugPrint('ConnectivityService: $_status');
    notifyListeners();
  }

  Future<bool> _probe() async {
    // Fast path: no interface at all → definitely offline.
    try {
      final results = await _connectivity.checkConnectivity();
      if (results.every((r) => r == ConnectivityResult.none)) {
        return false;
      }
    } catch (_) {
      // Plugin failure — fall through to the HTTP probe.
    }
    // Real check: can we actually reach the internet?
    try {
      final client = HttpClient()..connectionTimeout = _probeTimeout;
      final req = await client.getUrl(Uri.parse(_probeUrl));
      final res = await req.close().timeout(_probeTimeout);
      await res.drain<void>();
      client.close();
      // 204 = reachable; treat any HTTP response as "internet works"
      // (the goal is reachability, not the endpoint's semantics).
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _probeTimer?.cancel();
    _debounce?.cancel();
    super.dispose();
  }
}
