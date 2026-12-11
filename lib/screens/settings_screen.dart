import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/crypto/signal_crypto_service.dart';
import '../core/services/settings_store.dart';
import '../core/storage/chat_database.dart';
import '../core/storage/media_store.dart';
import '../core/webrtc/directory_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/avatar.dart';
import '../widgets/hairline.dart';
import '../widgets/rows.dart';
import '../widgets/wallpaper_picker.dart';
import 'privacy_security_screen.dart';
import 'profile_screen.dart';
import 'storage_screen.dart';

/// Settings — profile summary + grouped inset cards.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _darkMode = false;
  String _handle = '';
  String _name = '';
  String _uid = '';
  String _storageUsed = '';

  @override
  void initState() {
    super.initState();
    _darkMode = SettingsStore.instance.themeMode == 'dark';
    SettingsStore.instance.addListener(_onStore);
    _loadIdentity();
    _loadStorage();
  }

  /// Real on-device footprint: SQLite file + media directory bytes —
  /// the same figures Storage Management reports.
  Future<void> _loadStorage() async {
    var bytes = 0;
    try {
      final db = await ChatDatabase.instance.db;
      // WAL mode keeps recent writes in -wal/-shm sidecars.
      for (final suffix in const ['', '-wal', '-shm']) {
        try {
          bytes += await File('${db.path}$suffix').length();
        } catch (_) {}
      }
      final root = Directory(await MediaStore.instance.rootPath());
      if (await root.exists()) {
        await for (final e in root.list(recursive: true)) {
          if (e is File) bytes += await e.length();
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _storageUsed = _fmtBytes(bytes));
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) {
      return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Future<void> _loadIdentity() async {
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
        });
      }
    } catch (_) {}
  }

  void _onStore() {
    if (mounted) {
      setState(() => _darkMode = SettingsStore.instance.themeMode == 'dark');
    }
  }

  @override
  void dispose() {
    SettingsStore.instance.removeListener(_onStore);
    super.dispose();
  }

  void _infoDialog(String title, String body) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _showDevices() {
    final p = Palette.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Linked devices', style: AppText.headline(ctx)),
            ),
            ListTile(
              leading: Icon(Icons.phone_iphone, color: p.accent),
              title: const Text('This device'),
              subtitle: const Text('Android · iKova 1.0.0 · active now'),
              trailing: Icon(Icons.check, color: p.online, size: 18),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Multi-device linking is not available yet — your '
                'identity and keys live on this device only.',
                style: AppText.caption(ctx),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final me = Peer(
      id: _uid.isEmpty ? 'me' : _uid,
      name: _name.isNotEmpty
          ? _name
          : (_handle.isEmpty ? 'Peer' : 'Peer ${_handle.substring(1)}'),
      handle: _handle.isEmpty ? '@—' : _handle,
      status: PeerStatus.online,
      avatarColor: const Color(0xFF254EDB),
      isVerified: true,
    );

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Text('Settings', style: AppText.title(context)),
            ),
            // Profile summary card → profile screen
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ProfileScreen()),
                ),
                child: HairlineCard(
                  child: Row(
                    children: [
                      PeerAvatar(peer: me, size: 52),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              me.name,
                              style: AppText.headline(context)
                                  .copyWith(fontSize: 15),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              me.handle,
                              style: AppText.bodySecondary(context)
                                  .copyWith(fontSize: 12.5),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.qr_code_2, size: 22, color: p.inkSecondary),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),

            const SectionLabel('Account'),
            GroupedCard(
              children: [
                SettingsRow(
                  icon: Icons.lock_outline,
                  title: 'Privacy & Security',
                  subtitle: 'Last seen, app lock, blocked contacts',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const PrivacySecurityScreen(),
                    ),
                  ),
                ),
                SettingsRow(
                  icon: Icons.devices_outlined,
                  title: 'Linked Devices',
                  subtitle: 'This device only',
                  trailing: _StatusBadge('1', p),
                  showChevron: true,
                  onTap: _showDevices,
                ),
              ],
            ),
            const SizedBox(height: 20),

            const SectionLabel('Chats'),
            GroupedCard(
              children: [
                SettingsRow(
                  icon: Icons.brightness_6_outlined,
                  title: 'Theme',
                  trailing: _ThemeToggle(
                    value: _darkMode,
                    onChanged: (v) {
                      setState(() => _darkMode = v);
                      SettingsStore.instance.setThemeMode(v ? 'dark' : 'light');
                    },
                  ),
                  showChevron: false,
                ),
                SettingsRow(
                  icon: Icons.wallpaper_outlined,
                  title: 'Chat Wallpapers',
                  subtitle: 'Per-chat background color',
                  showChevron: true,
                  onTap: () => WallpaperPicker.show(context),
                ),
                SettingsRow(
                  icon: Icons.history,
                  title: 'Chat History',
                  subtitle: 'Stored locally, end-to-end encrypted',
                  trailing: _StatusBadge('Local', p),
                  showChevron: true,
                  onTap: () => _infoDialog(
                    'Chat History',
                    'All messages and media are stored only on this '
                        'device in the local database — there is no cloud '
                        'backup by design. Deleting a chat removes the local '
                        'copy permanently.',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            const SectionLabel('Data'),
            GroupedCard(
              children: [
                SettingsRow(
                  icon: Icons.sd_storage_outlined,
                  title: 'Storage Management',
                  subtitle: _storageUsed.isEmpty
                      ? 'Calculating…'
                      : '$_storageUsed used',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const StorageScreen()),
                  ),
                ),
                SettingsRow(
                  icon: Icons.network_cell_outlined,
                  title: 'Wi-Fi Only Sync',
                  subtitle: 'Pause background sync on cellular',
                  trailing: _PrefSwitch(
                    value: SettingsStore.instance.wifiOnlySync,
                    onChanged: (v) => SettingsStore.instance.setWifiOnlySync(v),
                  ),
                  showChevron: false,
                ),
                SettingsRow(
                  icon: Icons.photo_outlined,
                  title: 'Auto-download Photos',
                  trailing: _PrefSwitch(
                    value: SettingsStore.instance.autoDownloadPhotos,
                    onChanged: (v) =>
                        SettingsStore.instance.setAutoDownloadPhotos(v),
                  ),
                  showChevron: false,
                ),
                SettingsRow(
                  icon: Icons.videocam_outlined,
                  title: 'Auto-download Videos',
                  trailing: _PrefSwitch(
                    value: SettingsStore.instance.autoDownloadVideos,
                    onChanged: (v) =>
                        SettingsStore.instance.setAutoDownloadVideos(v),
                  ),
                  showChevron: false,
                ),
                SettingsRow(
                  icon: Icons.insert_drive_file_outlined,
                  title: 'Auto-download Documents',
                  trailing: _PrefSwitch(
                    value: SettingsStore.instance.autoDownloadDocs,
                    onChanged: (v) =>
                        SettingsStore.instance.setAutoDownloadDocs(v),
                  ),
                  showChevron: false,
                ),
              ],
            ),
            const SizedBox(height: 20),

            const SectionLabel('About'),
            GroupedCard(
              children: [
                SettingsRow(
                  icon: Icons.info_outline,
                  title: 'App Version',
                  subtitle: 'Signal X25519 + Kyber · E2EE',
                  trailing: _VersionBadge(),
                  showChevron: true,
                  onTap: () => _infoDialog(
                    'iKova 1.0.0',
                    'Private peer-to-peer messaging. Text travels via '
                        'Firestore as Signal ciphertext; media travels over '
                        'the WebRTC DataChannel. Keys never leave your device.',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.text, this.palette);

  final String text;
  final Palette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: palette.subtle,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.hairline),
      ),
      child: Text(text, style: AppText.caption(context)),
    );
  }
}

/// Compact toggle used by persisted preference rows.
class _PrefSwitch extends StatelessWidget {
  const _PrefSwitch({required this.value, required this.onChanged});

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

class _ThemeToggle extends StatelessWidget {
  const _ThemeToggle({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GestureDetector(
      onTap: () => onChanged(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 44,
        height: 26,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: value ? p.accent : p.hairlineStrong,
          borderRadius: BorderRadius.circular(13),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 180),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 20,
            height: 20,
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

class _VersionBadge extends StatelessWidget {
  const _VersionBadge();

  @override
  Widget build(BuildContext context) {
    return Text('1.0.0', style: AppText.mono(context, size: 12));
  }
}
