import 'package:material_ui/material_ui.dart';

import '../core/services/app_lock.dart';
import '../core/services/session_service.dart';
import '../core/services/settings_store.dart';
import '../core/webrtc/presence_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/hairline.dart';
import '../widgets/rows.dart';
import 'blocked_contacts_screen.dart';

/// Privacy & Security — grouped Privacy and Security cards with toggles.
/// Every control persists to [SettingsStore] (local-only) and the ones
/// with real effects (presence, read receipts, app lock, blocked list)
/// are wired into the live services.
class PrivacySecurityScreen extends StatefulWidget {
  const PrivacySecurityScreen({super.key});

  @override
  State<PrivacySecurityScreen> createState() => _PrivacySecurityScreenState();
}

class _PrivacySecurityScreenState extends State<PrivacySecurityScreen> {
  late String _lastSeen;
  late bool _securityNotifs;
  late bool _appLock;
  late bool _readReceipts;

  @override
  void initState() {
    super.initState();
    final s = SettingsStore.instance;
    _lastSeen = s.lastSeenPrivacy;
    _securityNotifs = s.securityNotifications;
    _appLock = AppLock.instance.enabled;
    _readReceipts = s.readReceipts;
    SettingsStore.instance.addListener(_onStore);
    AppLock.instance.addListener(_onStore);
  }

  void _onStore() {
    if (mounted) {
      setState(() {
        _appLock = AppLock.instance.enabled;
        _readReceipts = SettingsStore.instance.readReceipts;
        _securityNotifs = SettingsStore.instance.securityNotifications;
      });
    }
  }

  @override
  void dispose() {
    SettingsStore.instance.removeListener(_onStore);
    AppLock.instance.removeListener(_onStore);
    super.dispose();
  }

  /// Apply a Last Seen choice — 'nobody' hides presence entirely.
  Future<void> _applyLastSeen(String v) async {
    setState(() => _lastSeen = v);
    await SettingsStore.instance.setLastSeenPrivacy(v);
    final uid = SessionService.instance.uid;
    if (uid != null) {
      await PresenceService.instance.setHidden(uid, v == 'nobody');
    }
  }

  void _appLockSheet() {
    final lock = AppLock.instance;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('App Lock', style: AppText.headline(ctx)),
            ),
            if (!lock.hasPin)
              ListTile(
                leading: const Icon(Icons.pin_outlined),
                title: const Text('Set PIN'),
                subtitle: const Text('4 digits, stored hashed on-device'),
                onTap: () {
                  Navigator.pop(ctx);
                  _setPinFlow();
                },
              )
            else ...[
              ListTile(
                leading: const Icon(Icons.lock_reset),
                title: const Text('Change PIN'),
                onTap: () {
                  Navigator.pop(ctx);
                  _setPinFlow();
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.lock_open_outlined,
                  color: Palette.of(ctx).danger,
                ),
                title: const Text('Disable app lock'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _verifyThen(lock.disable);
                },
              ),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Two-step PIN entry for set/change/disable flows.
  Future<void> _setPinFlow() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set app-lock PIN'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 4,
          decoration: const InputDecoration(
            hintText: '4 digits',
            counterText: '',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (ok == true) {
      final saved = await AppLock.instance.setPin(ctrl.text.trim());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              saved ? 'App lock enabled' : 'PIN must be 4 digits',
            ),
          ),
        );
      }
    }
  }

  /// Require the current PIN before a sensitive change (disable).
  Future<void> _verifyThen(Future<void> Function() action) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm PIN'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 4,
          decoration: const InputDecoration(hintText: 'Current PIN'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (ok == true && await AppLock.instance.verify(ctrl.text.trim())) {
      // verify() unlocks — re-lock isn't needed since the app is open.
      await action();
    } else if (ok == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Wrong PIN')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final blockedCount = SettingsStore.instance.blockedPeers.length;

    return Scaffold(
      appBar: TopBar(
        title: 'Privacy & Security',
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: p.ink),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SizedBox(height: 8),
          const SectionLabel('Privacy'),
          GroupedCard(
            children: [
              SettingsRow(
                icon: Icons.visibility_outlined,
                title: 'Last Seen & Online',
                subtitle: 'Who can see when you\'re active',
                trailing: _ValueChip(_lastSeen),
                showChevron: false,
                onTap: () => _pick(
                  context,
                  'Last Seen & Online',
                  ['Everyone', 'My Contacts', 'Nobody'],
                  _lastSeen,
                  _applyLastSeen,
                ),
              ),
              SettingsRow(
                icon: Icons.photo_outlined,
                title: 'Profile Photo',
                subtitle: 'Coming soon',
                trailing: const _ValueChip('Soon'),
                showChevron: false,
              ),
              SettingsRow(
                icon: Icons.done_all,
                title: 'Read Receipts',
                subtitle: 'Send and receive seen indicators',
                trailing: _MiniSwitch(
                  value: _readReceipts,
                  onChanged: (v) {
                    setState(() => _readReceipts = v);
                    SettingsStore.instance.setReadReceipts(v);
                  },
                ),
                showChevron: false,
              ),
            ],
          ),
          const SizedBox(height: 20),

          const SectionLabel('Security'),
          GroupedCard(
            children: [
              SettingsRow(
                icon: Icons.shield_outlined,
                title: 'Show Security Notifications',
                subtitle: 'Alerts for new devices and key changes',
                trailing: _MiniSwitch(
                  value: _securityNotifs,
                  onChanged: (v) {
                    setState(() => _securityNotifs = v);
                    SettingsStore.instance.setSecurityNotifications(v);
                  },
                ),
                showChevron: false,
              ),
              SettingsRow(
                icon: Icons.pin_outlined,
                title: 'Two-step Verification',
                subtitle: 'Not available in this version',
                trailing: const _ValueChip('Off'),
                showChevron: true,
                onTap: () => showDialog(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Two-step Verification'),
                    content: const Text(
                      'Server-side two-step verification is not '
                      'available in this version. Your identity is a '
                      'device-bound key-pair — there is no password to '
                      'brute-force.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('OK'),
                      ),
                    ],
                  ),
                ),
              ),
              SettingsRow(
                icon: Icons.lock_outline,
                title: 'App Lock',
                subtitle: _appLock
                    ? 'PIN required on open'
                    : 'Biometric or PIN on open',
                trailing: _MiniSwitch(
                  value: _appLock,
                  onChanged: (v) {
                    if (v) {
                      _appLockSheet();
                    } else {
                      _verifyThen(AppLock.instance.disable);
                    }
                  },
                ),
                showChevron: false,
              ),
              SettingsRow(
                icon: Icons.block_outlined,
                title: 'Blocked Contacts',
                subtitle: blockedCount == 0
                    ? 'No peers blocked'
                    : '$blockedCount ${blockedCount == 1 ? 'peer' : 'peers'} blocked',
                showChevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const BlockedContactsScreen(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // Encryption explainer
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: HairlineCard(
              color: p.accentSoft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, color: p.accent, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Messages use the Signal protocol. Keys never '
                      'leave your device and cannot be recovered by '
                      'the app developer.',
                      style: AppText.caption(context)
                          .copyWith(color: p.accent, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  void _pick(
    BuildContext context,
    String title,
    List<String> options,
    String current,
    ValueChanged<String> onSelect,
  ) {
    final p = Palette.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(title, style: AppText.headline(ctx)),
            ),
            for (final o in options)
              ListTile(
                title: Text(o),
                trailing: o == current
                    ? Icon(Icons.check, color: p.accent)
                    : null,
                onTap: () {
                  onSelect(o);
                  Navigator.pop(ctx);
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}

class _ValueChip extends StatelessWidget {
  const _ValueChip(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: p.subtle,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.hairline),
      ),
      child: Text(text, style: AppText.caption(context)),
    );
  }
}

class _MiniSwitch extends StatelessWidget {
  const _MiniSwitch({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GestureDetector(
      onTap: () => onChanged(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 40,
        height: 24,
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          color: value ? p.accent : p.hairlineStrong,
          borderRadius: BorderRadius.circular(12),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 160),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 19,
            height: 19,
            decoration: const BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }
}
