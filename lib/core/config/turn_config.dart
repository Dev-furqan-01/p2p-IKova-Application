/// ICE server configuration for WebRTC.
///
/// STUN is required for NAT traversal. TURN is the relay fallback for
/// symmetric NATs / restrictive firewalls — without it those networks
/// can NEVER connect (the 60 s connect timeout just burns retries).
///
/// TURN credentials are NEVER hardcoded. Inject at build/run time:
///
///   flutter run \
///     --dart-define=TURN_URLS=turn:turn.example.com:3478?transport=udp,turn:turn.example.com:3478?transport=tcp,turns:turn.example.com:5349?transport=tcp \
///     --dart-define=TURN_USER=youruser \
///     --dart-define=TURN_PASS=yourpass
///
/// TURN_URLS is a comma-separated list of full TURN URIs — include the
/// transport you want per entry:
///   turn:host:3478?transport=udp   → UDP
///   turn:host:3478?transport=tcp   → TCP
///   turns:host:5349?transport=tcp  → TLS over TCP
/// TURN_URL (singular) is still accepted for a single URI.
///
/// Builds without TURN config degrade gracefully: STUN-only, exactly
/// as before — no crash, just no relay path.
class TurnConfig {
  const TurnConfig._();

  static const String _turnUrls = String.fromEnvironment('TURN_URLS');
  static const String _turnUrl = String.fromEnvironment('TURN_URL');
  static const String _turnUser = String.fromEnvironment('TURN_USER');
  static const String _turnPass = String.fromEnvironment('TURN_PASS');

  /// All configured TURN URIs (comma-separated, trimmed, empties dropped).
  static List<String> get turnUris {
    final raw = _turnUrls.isNotEmpty ? _turnUrls : _turnUrl;
    return raw
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  /// True when at least one TURN URI + credentials are configured.
  static bool get hasTurn => turnUris.isNotEmpty;

  /// ICE servers in preference order: STUN first, TURN last (relay).
  /// flutter_webrtc's ICE stack automatically prefers the cheapest pair
  /// (host > srflx > relay), so listing TURN doesn't slow direct paths.
  static List<Map<String, dynamic>> get iceServers => [
    {
      'urls': ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'],
    },
    if (hasTurn)
      {'urls': turnUris, 'username': _turnUser, 'credential': _turnPass},
  ];

  /// How long to wait for a peer connection before failing.
  static const Duration connectTimeout = Duration(seconds: 60);

  /// ICE gathering timeout — don't wait forever for candidates.
  static const Duration iceGatheringTimeout = Duration(seconds: 15);
}
