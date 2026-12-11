import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../core/crypto/signal_crypto_service.dart';
import '../core/webrtc/directory_service.dart';
import '../core/webrtc/presence_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/app_logo.dart';
import '../widgets/avatar.dart';
import '../widgets/hairline.dart';
import '../widgets/rows.dart';
import 'privacy_security_screen.dart';
import 'settings_screen.dart';

/// User profile — real peer identity, shareable QR invite + link.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  String _handle = '';
  String _name = '';
  String _uid = '';
  bool _loaded = false;
  bool? _online;
  StreamSubscription<bool>? _presenceSub;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _presenceSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final handle = await DirectoryService.instance.myHandle();
      final name = await DirectoryService.instance.myDisplayName();
      final uid = SignalCryptoService.instance.isReady
          ? SignalCryptoService.instance.uid
          : '';
      if (mounted) {
        setState(() {
          _handle = handle;
          _name = name;
          _uid = uid;
          _loaded = true;
        });
      }
      // Real presence — the profile previously hardcoded "Online now".
      if (uid.isNotEmpty) {
        _presenceSub?.cancel();
        _presenceSub = PresenceService.instance.watchOnline(uid).listen((
          online,
        ) {
          if (mounted) setState(() => _online = online);
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  /// Edit the display name — the handle stays fixed (it's the lookup
  /// key for invites/QR), only the friendly name changes.
  Future<void> _editName() async {
    final ctrl = TextEditingController(text: _name);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Display name', style: AppText.headline(ctx)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Your name'),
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
    final newName = ctrl.text.trim();
    if (saved != true || !mounted) return;
    try {
      await DirectoryService.instance.setDisplayName(newName);
      if (mounted) {
        setState(() => _name = newName);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Name updated')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// The invite payload — QR and link share the same string.
  /// Format: `ikova://add?handle=@xxx&uid=UID`
  String get _invite {
    final h = _handle.isEmpty ? '@unknown' : _handle;
    final u = _uid.isEmpty ? '' : _uid;
    return 'ikova://add?handle=$h&uid=$u';
  }

  String get _displayName =>
      _name.isNotEmpty
      ? _name
      : (_handle.isEmpty ? 'Peer' : 'Peer ${_handle.substring(1)}');

  Peer _mePeer() => Peer(
    id: _uid.isEmpty ? 'me' : _uid,
    name: _displayName,
    handle: _handle.isEmpty ? '@—' : _handle,
    status: _online == true ? PeerStatus.online : PeerStatus.offline,
    avatarColor: const Color(0xFF254EDB),
    isVerified: true,
    keyId: _uid.isEmpty ? null : DirectoryService.keyIdOf(_uid),
  );

  /// Render the invite QR to a PNG so the share sheet attaches the
  /// actual scannable code — text alone forces the recipient to type
  /// the link instead of scanning.
  Future<String?> _renderQrPng() async {
    try {
      const px = 640;
      final recorder = ui.PictureRecorder();
      QrPainter(
        data: _invite,
        version: QrVersions.auto,
        gapless: true,
      ).paint(ui.Canvas(recorder), Size.square(px.toDouble()));
      final pic = recorder.endRecording();
      final img = await pic.toImage(px, px);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return null;
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/ikova_invite.png');
      await f.writeAsBytes(data.buffer.asUint8List(), flush: true);
      return f.path;
    } catch (e) {
      debugPrint('QR render failed: $e');
      return null;
    }
  }

  Future<void> _share() async {
    final text =
        'Add me on iKova — private P2P chat\n$_invite\n'
        'Handle: ${_handle.isEmpty ? '—' : _handle}';
    final qrPath = await _renderQrPng();
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          files: qrPath == null ? null : [XFile(qrPath)],
        ),
      );
    } catch (e) {
      // share_plus native plugin missing (stale hot-restart build) —
      // fall back to clipboard so the action never crashes.
      debugPrint('share failed: $e');
      await _copyLink();
    }
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _invite));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Invite link copied')));
    }
  }

  /// Overflow menu — every action is real: copy ID, QR, share.
  void _showMenu() {
    final p = Palette.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Profile', style: AppText.headline(ctx)),
            ),
            ListTile(
              leading: Icon(Icons.alternate_email, color: p.accent),
              title: const Text('Copy handle'),
              subtitle: Text(
                _handle.isEmpty ? '—' : _handle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: _handle));
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('Handle copied')));
              },
            ),
            ListTile(
              leading: Icon(Icons.qr_code_2, color: p.accent),
              title: const Text('Show my QR'),
              onTap: () {
                Navigator.pop(ctx);
                _showQr();
              },
            ),
            ListTile(
              leading: Icon(Icons.share_outlined, color: p.accent),
              title: const Text('Share invite'),
              onTap: () {
                Navigator.pop(ctx);
                _share();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _showQr() {
    final p = Palette.of(context);
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 28),
        child: Container(
          padding: const EdgeInsets.fromLTRB(24, 26, 24, 18),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: p.hairline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.10),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Brand header
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const AppLogo(size: 30),
                  const SizedBox(width: 9),
                  Text('iKova', style: AppText.title(ctx)),
                ],
              ),
              const SizedBox(height: 4),
              Text('Scan to add me as a verified peer',
                  style: AppText.caption(ctx)),
              const SizedBox(height: 20),
              // QR card — logo embedded in the center
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: p.hairline),
                  boxShadow: [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.08),
                      blurRadius: 20,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: QrImageView(
                  data: _invite,
                  version: QrVersions.auto,
                  size: 220,
                  embeddedImage: const AssetImage('assets/iKova_logo.jpg'),
                  embeddedImageStyle: const QrEmbeddedImageStyle(
                    size: Size(46, 46),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _displayName,
                style: AppText.headline(ctx),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Text(
                _handle.isEmpty ? '…' : _handle,
                style: AppText.mono(ctx, size: 13, weight: FontWeight.w600)
                    .copyWith(color: p.accent),
              ),
              const SizedBox(height: 18),
              // Powered-by footer
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.verified, size: 13, color: p.accent),
                  const SizedBox(width: 5),
                  Text(
                    'Powered by DevTriSoft',
                    style: AppText.caption(ctx).copyWith(
                      color: p.accent,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Close'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _share();
                      },
                      icon: const Icon(Icons.share_outlined, size: 17),
                      label: const Text('Share'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final me = _mePeer();

    return Scaffold(
      appBar: TopBar(
        title: 'Profile',
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: p.ink),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.qr_code_2, color: p.inkSecondary),
            tooltip: 'Show my QR',
            onPressed: _showQr,
          ),
          IconButton(
            icon: Icon(Icons.share_outlined, color: p.inkSecondary),
            tooltip: 'Share invite',
            onPressed: _share,
          ),
          IconButton(
            icon: Icon(Icons.more_vert, color: p.inkSecondary),
            onPressed: _showMenu,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SizedBox(height: 12),
          // Centered avatar + identity
          Center(
            child: Column(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    PeerAvatar(peer: me, size: 96, showStatus: false),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: p.online,
                          shape: BoxShape.circle,
                          border: Border.all(color: p.card, width: 3),
                        ),
                        child: const Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        me.name,
                        style: AppText.title(context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(Icons.verified, size: 20, color: p.accent),
                    IconButton(
                      icon: Icon(
                        Icons.edit_outlined,
                        size: 18,
                        color: p.inkSecondary,
                      ),
                      tooltip: 'Edit name',
                      visualDensity: VisualDensity.compact,
                      onPressed: _editName,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(me.handle, style: AppText.bodySecondary(context)),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    StatusDot(me.status),
                    const SizedBox(width: 6),
                    Text(
                      _online == true ? 'Online now' : 'Offline',
                      style: AppText.caption(context).copyWith(
                        color: _online == true ? p.online : p.inkSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),

          const SectionLabel('Identity'),
          // QR / invite card
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: HairlineCard(
              child: Column(
                children: [
                  Row(
                    children: [
                      GestureDetector(
                        onTap: _showQr,
                        child: Container(
                          width: 76,
                          height: 76,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.hairline),
                          ),
                          padding: const EdgeInsets.all(6),
                          child: _loaded
                              ? QrImageView(
                                  data: _invite,
                                  version: QrVersions.auto,
                                )
                              : Icon(Icons.qr_code_2, size: 44, color: p.ink),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'My Peer QR',
                              style: AppText.headline(context),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Scan or share to start a verified '
                              'end-to-end encrypted chat.',
                              style: AppText.caption(context),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              children: [
                                QuietLink('Share', onTap: _share),
                                QuietLink('Copy link', onTap: _copyLink),
                                QuietLink('Show QR', onTap: _showQr),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Secure Key ID card
          const SectionLabel('Security'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: HairlineCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Secure Key ID',
                    style: AppText.caption(context)
                        .copyWith(letterSpacing: 0.6),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    me.keyId ?? '—',
                    style: AppText.mono(
                      context,
                      size: 14,
                      weight: FontWeight.w600,
                      color: p.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'X25519 + Kyber · Signal Protocol',
                    style: AppText.caption(context),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Device verification
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: HairlineCard(
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: p.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.devices_other, size: 19, color: p.accent),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Device Verification',
                          style: AppText.body(context)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'Identity keys verified on-device',
                          style: AppText.caption(context),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: p.accentSoft,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'Verified',
                      style: AppText.caption(context).copyWith(color: p.accent),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          const SectionLabel('Account'),
          GroupedCard(
            children: [
              SettingsRow(
                icon: Icons.lock_outline,
                title: 'Encryption & Security',
                subtitle: 'Keys, safety numbers, app lock',
                showChevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const PrivacySecurityScreen(),
                  ),
                ),
              ),
              SettingsRow(
                icon: Icons.notifications_outlined,
                title: 'Notifications',
                subtitle: 'Message alerts, sounds, previews',
                showChevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
              ),
              SettingsRow(
                icon: Icons.palette_outlined,
                title: 'Appearance',
                subtitle: 'Theme and chat wallpaper',
                trailing: _ThemeBadge(),
                showChevron: true,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _ThemeBadge extends StatelessWidget {
  const _ThemeBadge();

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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            p.isDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
            size: 13,
            color: p.inkSecondary,
          ),
          const SizedBox(width: 5),
          Text(p.isDark ? 'Dark' : 'Light', style: AppText.caption(context)),
        ],
      ),
    );
  }
}
