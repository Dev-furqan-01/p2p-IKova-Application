import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/services/settings_store.dart';
import '../core/storage/chat_database.dart';
import '../core/storage/chat_repository.dart';
import '../core/storage/media_store.dart';
import '../core/webrtc/directory_service.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/avatar.dart';
import '../widgets/hairline.dart';
import '../widgets/rows.dart';

/// Storage Management — real on-device usage: per-chat media footprint,
/// large-file review, orphaned-cache cleanup and auto-download prefs.
/// Nothing here touches the network; all figures come from the local
/// SQLite database and the app-private media directory.
class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  List<Map<String, dynamic>> _convs = const [];
  Map<String, int> _usage = const {};
  int _mediaCount = 0;
  int _mediaBytes = 0;
  int _dbBytes = 0;
  int _cacheBytes = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
    SettingsStore.instance.addListener(_onStore);
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    SettingsStore.instance.removeListener(_onStore);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final convs = await ChatRepository.instance.conversations();
      final usage = await ChatRepository.instance.mediaUsageByPeer();
      final media = await ChatRepository.instance.largeMedia(
        minBytes: 0,
        limit: 100000,
      );
      // SQLite file size + media-dir size (for the summary card).
      var dbBytes = 0;
      var mediaDirBytes = 0;
      try {
        final dbPath = await _dbFilePath();
        // WAL mode keeps recent writes in -wal/-shm sidecars.
        for (final suffix in const ['', '-wal', '-shm']) {
          try {
            dbBytes += await File('$dbPath$suffix').length();
          } catch (_) {}
        }
      } catch (_) {}
      try {
        final root = Directory(await MediaStore.instance.rootPath());
        if (await root.exists()) {
          await for (final e in root.list(recursive: true)) {
            if (e is File) {
              mediaDirBytes += await e.length();
            }
          }
        }
      } catch (_) {}
      if (mounted) {
        setState(() {
          _convs = convs;
          _usage = usage;
          _mediaCount = media.length;
          _mediaBytes = usage.values.fold(0, (a, b) => a + b);
          _dbBytes = dbBytes;
          _cacheBytes = mediaDirBytes;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<String> _dbFilePath() async {
    final db = await ChatDatabase.instance.db;
    return db.path;
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) {
      return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  /// Delete media files for one chat — messages stay, attachments go.
  Future<void> _clearChatMedia(Map<String, dynamic> conv) async {
    final uid = conv['peer_uid'] as String;
    final name = conv['peer_name'] as String? ?? 'peer';
    final paths = await ChatRepository.instance.mediaPathsForPeer(uid);
    if (paths.isEmpty) return;
    var freed = 0;
    for (final path in paths) {
      try {
        freed += await File(path).length();
        await File(path).delete();
      } catch (_) {}
    }
    await ChatRepository.instance.clearMediaForPeer(uid);
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cleared ${_fmtBytes(freed)} for $name')),
      );
    }
  }

  /// Review dialog: media over 5 MB with per-item delete.
  void _showLargeFiles() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _LargeFilesSheet(onChanged: _load),
    );
  }

  /// Delete orphaned files in the media dir (not referenced by any
  /// message row — leftovers from cancelled transfers etc.).
  Future<void> _clearCache() async {
    try {
      final referenced = await ChatRepository.instance.referencedMediaPaths();
      final root = Directory(await MediaStore.instance.rootPath());
      if (!await root.exists()) return;
      var freed = 0;
      var removed = 0;
      await for (final e in root.list(recursive: true)) {
        if (e is! File) continue;
        if (referenced.contains(e.path)) continue;
        try {
          freed += await e.length();
          await e.delete();
          removed++;
        } catch (_) {}
      }
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              removed == 0
                  ? 'Cache is already clean'
                  : 'Freed ${_fmtBytes(freed)} ($removed files)',
            ),
          ),
        );
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final store = SettingsStore.instance;

    // Conversations that actually use media, biggest first.
    final usageRows =
        _convs.where((c) => (_usage[c['peer_uid']] ?? 0) > 0).toList()..sort(
          (a, b) => (_usage[b['peer_uid']] ?? 0).compareTo(
            _usage[a['peer_uid']] ?? 0,
          ),
        );

    return Scaffold(
      appBar: TopBar(
        title: 'Storage Management',
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: p.ink),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (_loading) Container(height: 2, color: Palette.of(context).accent),
          const SizedBox(height: 8),

          // Summary card — real on-device figures.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: HairlineCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _fmtBytes(_mediaBytes),
                              style: AppText.title(context)
                                  .copyWith(fontSize: 24),
                            ),
                            Text(
                              '$_mediaCount media files · '
                              '${_fmtBytes(_dbBytes)} database',
                              style: AppText.caption(context),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text('Media files', style: AppText.caption(context)),
                          Text(
                            _fmtBytes(_cacheBytes),
                            style: AppText.mono(
                              context,
                              size: 13,
                              weight: FontWeight.w600,
                              color: p.ink,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      // Media share of app data — honest small bar.
                      value: (_mediaBytes / (_mediaBytes + _dbBytes + 1)).clamp(
                        0.0,
                        1.0,
                      ),
                      minHeight: 6,
                      backgroundColor: p.subtle,
                      valueColor: AlwaysStoppedAnimation(p.accent),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.lock_outline, size: 13, color: p.inkSecondary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'All data stays on this device — '
                          'media never touches a server.',
                          style: AppText.caption(context),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Review cards
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Expanded(
                  child: _ReviewCard(
                    icon: Icons.document_scanner_outlined,
                    title: 'Large Files',
                    subtitle: 'Over 5 MB',
                    palette: p,
                    onTap: _showLargeFiles,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _ReviewCard(
                    icon: Icons.perm_media_outlined,
                    title: 'All Media',
                    subtitle:
                        '$_mediaCount files · '
                        '${_fmtBytes(_mediaBytes)}',
                    palette: p,
                    onTap: _showLargeFiles,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          const SectionLabel('Per-Chat Storage'),
          if (usageRows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Center(
                child: Text(
                  'No media stored yet — photos, videos and '
                  'files you send or receive land here.',
                  style: AppText.bodySecondary(context),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            for (final conv in usageRows)
              _StorageRow(
                conv: conv,
                bytes: _usage[conv['peer_uid']] ?? 0,
                onClear: () => _clearChatMedia(conv),
              ),
          const SizedBox(height: 20),

          const SectionLabel('Network Usage'),
          GroupedCard(
            children: [
              SettingsRow(
                icon: Icons.wifi,
                title: 'Wi-Fi Only Sync',
                subtitle: 'Pause background sync on cellular',
                trailing: _MiniSwitchLocal(
                  value: store.wifiOnlySync,
                  onChanged: (v) => store.setWifiOnlySync(v),
                ),
                showChevron: false,
              ),
            ],
          ),
          const SizedBox(height: 20),

          const SectionLabel('Media Auto-Download'),
          GroupedCard(
            children: [
              SettingsRow(
                icon: Icons.photo_outlined,
                title: 'Photos',
                trailing: _MiniSwitchLocal(
                  value: store.autoDownloadPhotos,
                  onChanged: (v) => store.setAutoDownloadPhotos(v),
                ),
                showChevron: false,
              ),
              SettingsRow(
                icon: Icons.videocam_outlined,
                title: 'Videos',
                trailing: _MiniSwitchLocal(
                  value: store.autoDownloadVideos,
                  onChanged: (v) => store.setAutoDownloadVideos(v),
                ),
                showChevron: false,
              ),
              SettingsRow(
                icon: Icons.insert_drive_file_outlined,
                title: 'Documents',
                trailing: _MiniSwitchLocal(
                  value: store.autoDownloadDocs,
                  onChanged: (v) => store.setAutoDownloadDocs(v),
                ),
                showChevron: false,
              ),
            ],
          ),
          const SizedBox(height: 20),

          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: OutlinedButton.icon(
              onPressed: _clearCache,
              icon: Icon(
                Icons.cleaning_services_outlined,
                size: 18,
                color: p.inkSecondary,
              ),
              label: Text(
                'Clear media cache',
                style: AppText.body(context).copyWith(color: p.ink),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: p.hairlineStrong),
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Palette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: HairlineCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 22, color: palette.accent),
            const SizedBox(height: 10),
            Text(
              title,
              style: AppText.body(context)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: AppText.caption(context),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Text(
              'Review →',
              style: AppText.caption(context).copyWith(color: palette.accent),
            ),
          ],
        ),
      ),
    );
  }
}

class _StorageRow extends StatelessWidget {
  const _StorageRow({
    required this.conv,
    required this.bytes,
    required this.onClear,
  });

  final Map<String, dynamic> conv;
  final int bytes;
  final VoidCallback onClear;

  static String _fmt(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final uid = conv['peer_uid'] as String;
    final name = conv['peer_name'] as String? ?? 'Peer';
    final handle = conv['peer_handle'] as String? ?? '';
    final peer = Peer(
      id: uid,
      name: name,
      handle: handle.isEmpty ? '@$uid' : handle,
      status: PeerStatus.offline,
      avatarColor: DirectoryService.avatarColorFor(uid),
    );
    return InkWell(
      onTap: onClear,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: Row(
          children: [
            PeerAvatar(peer: peer, size: 40, showVerified: false),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: AppText.body(context)
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text('Tap to clear media', style: AppText.caption(context)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              _fmt(bytes),
              style: AppText.mono(context, size: 12, color: p.ink),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bottom sheet listing large media (>5 MB) with per-item delete.
class _LargeFilesSheet extends StatefulWidget {
  const _LargeFilesSheet({required this.onChanged});

  final VoidCallback onChanged;

  @override
  State<_LargeFilesSheet> createState() => _LargeFilesSheetState();
}

class _LargeFilesSheetState extends State<_LargeFilesSheet> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await ChatRepository.instance.largeMedia(
      minBytes: 5 * 1024 * 1024,
      limit: 100,
    );
    if (mounted) {
      setState(() {
        _items = rows;
        _loading = false;
      });
    }
  }

  Future<void> _delete(Map<String, dynamic> row) async {
    final id = row['id'] as String;
    final path = await ChatRepository.instance.clearMediaForMessage(id);
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
    await _load();
    widget.onChanged();
  }

  static String _fmt(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Large files', style: AppText.headline(context)),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _items.isEmpty
                  ? Center(
                      child: Text(
                        'No files over 5 MB',
                        style: AppText.bodySecondary(context),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _items.length,
                      itemBuilder: (_, i) {
                        final r = _items[i];
                        final size = r['media_size'] as int? ?? 0;
                        final name =
                            r['media_name'] as String? ??
                            r['body'] as String? ??
                            'file';
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            Icons.insert_drive_file_outlined,
                            color: p.inkSecondary,
                          ),
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            _fmt(size),
                            style: AppText.caption(context),
                          ),
                          trailing: IconButton(
                            icon: Icon(
                              Icons.delete_outline,
                              color: p.danger,
                              size: 20,
                            ),
                            tooltip: 'Delete media',
                            onPressed: () => _delete(r),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniSwitchLocal extends StatelessWidget {
  const _MiniSwitchLocal({required this.value, required this.onChanged});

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
