import 'package:material_ui/material_ui.dart';

import '../core/services/session_service.dart';
import '../core/webrtc/directory_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/app_logo.dart';
import '../widgets/avatar.dart';
import '../widgets/hairline.dart';
import 'chat_screen.dart';
import 'home_screen.dart';
import 'qr_scan_screen.dart';

/// Peer Identity onboarding: generate local key-pair, scan QR, or
/// log in with an existing Peer ID — no phone numbers or passwords.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _handleController = TextEditingController();
  bool _busy = false;
  double _progress = 0;
  String _status = '';

  static const _steps = [
    'Contacting secure auth…',
    'Generating X25519 + Kyber keys on-device…',
    'Publishing public key bundle…',
    'Going online…',
  ];

  @override
  void dispose() {
    _handleController.dispose();
    super.dispose();
  }

  void _showPeerInfo() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('What is Peer Identity?'),
        content: const Text(
          'Your identity is a key-pair (X25519 + Kyber) generated on '
          'this device and stored in the Android Keystore. There is no '
          'password and no central account — peers verify you by your '
          '@handle and safety number.\n\n'
          'Keys never leave this device. If you uninstall or reset the '
          'phone, this identity is gone permanently — there is no '
          'cloud recovery by design.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Real onboarding: anonymous auth → Signal keypair (Keystore) →
  /// publish PUBLIC bundle to Firestore → presence online → Home.
  /// Private keys never leave the device.
  Future<void> _onboard({Peer? openPeer}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _progress = 0;
      _status = _steps.first;
    });
    try {
      // Animate through the real async stages.
      final future = SessionService.instance.registerOrLogin();
      for (var i = 1; i < _steps.length; i++) {
        await Future.delayed(const Duration(milliseconds: 350));
        if (!mounted) return;
        setState(() {
          _progress = i / _steps.length;
          _status = _steps[i];
        });
      }
      await future;
      if (!mounted) return;
      Navigator.of(
        context,
      ).pushReplacement(MaterialPageRoute(builder: (_) => const HomeScreen()));
      if (openPeer != null) {
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => ChatScreen(peer: openPeer)));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _progress = 0;
        _status = '';
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Setup failed: $e')));
    }
  }

  /// Verify the entered handle/invite against the directory, then onboard
  /// and drop straight into that peer's chat. Empty input = new identity.
  Future<void> _enterWithPeerId() async {
    final raw = _handleController.text.trim();
    Peer? peer;
    if (raw.isNotEmpty) {
      final handle = DirectoryService.handleFromInput(raw);
      if (handle == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter a @handle or invite link')),
        );
        return;
      }
      // Entering your OWN handle resumes this device's identity — the
      // directory lookup excludes self, so check before querying.
      final mine = await DirectoryService.instance.myHandle();
      if (handle.trim().toLowerCase() == mine.toLowerCase()) {
        await _onboard();
        return;
      }
      try {
        peer = await DirectoryService.instance.lookupByHandle(handle);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Lookup failed: $e')));
        }
        return;
      }
      if (!mounted) return;
      if (peer == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No peer found with that handle')),
        );
        return;
      }
    }
    await _onboard(openPeer: peer);
  }

  Future<void> _scanQr() async {
    if (_busy) return;
    final result = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (result == null || !mounted) return;
    _handleController.text = result;
    await _enterWithPeerId();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 48),
              // Brand header
              Row(
                children: [
                  const AppLogo(size: 38),
                  const SizedBox(width: 12),
                  Text('iKova', style: AppText.title(context)),
                ],
              ),
              const SizedBox(height: 40),
              Text('Verify Your', style: AppText.display(context)),
              Text('Peer Identity', style: AppText.display(context)),
              const SizedBox(height: 12),
              Text(
                'Private peer-to-peer messaging. Your identity is a key-pair '
                'generated and stored on this device — no phone number, no '
                'password, no central account.',
                style: AppText.bodySecondary(context),
              ),
              const SizedBox(height: 32),

              // Identity card
              HairlineCard(
                radius: 16,
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Peer ID', style: AppText.headline(context)),
                    const SizedBox(height: 4),
                    Text(
                      'Existing identity? Enter your handle or Peer ID.',
                      style: AppText.caption(context),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _handleController,
                      autocorrect: false,
                      textCapitalization: TextCapitalization.none,
                      style: AppText.body(context)
                          .copyWith(fontFamily: 'monospace'),
                      decoration: const InputDecoration(
                        hintText: '@handle or peer key ID',
                      ),
                      onSubmitted: (_) => _enterWithPeerId(),
                    ),
                    const SizedBox(height: 14),
                    SecondaryButton(
                      label: 'Scan Identity QR',
                      icon: Icons.qr_code_scanner,
                      onPressed: _busy ? null : _scanQr,
                    ),
                    const SizedBox(height: 14),
                    PrimaryButton(
                      label: _busy
                          ? 'Setting up secure identity…'
                          : 'Register with Peer ID',
                      icon: Icons.key_rounded,
                      onPressed: _busy ? null : _enterWithPeerId,
                    ),
                    if (_busy) ...[
                      const SizedBox(height: 16),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _progress,
                          minHeight: 4,
                          backgroundColor: p.subtle,
                          valueColor: AlwaysStoppedAnimation(p.accent),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _status,
                        style: AppText.mono(context, size: 11),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  QuietLink('What is Peer Identity?', onTap: _showPeerInfo),
                  QuietLink('Generate new identity', onTap: _onboard),
                ],
              ),
              const SizedBox(height: 24),
              // Recovery hint
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, size: 16, color: p.inkSecondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Your identity keys live only on this device. '
                      'Uninstalling or resetting the phone permanently '
                      'loses this identity — there is no cloud recovery.',
                      style: AppText.caption(context),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
