import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/services/chat_controller.dart';
import '../core/services/connectivity_service.dart';
import '../core/services/settings_store.dart';
import '../core/webrtc/peer_session.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/avatar.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/composer.dart';
import '../widgets/hairline.dart';
import '../widgets/wallpaper_picker.dart';
import 'media_share_screen.dart';

/// Individual chat thread — real E2E messages over WebRTC DataChannel.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.peer});

  final Peer peer;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  static const _photoExts = [
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'heic',
    'heif',
    'bmp',
  ];
  static const _videoExts = ['mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp'];
  static const _audioExts = ['mp3', 'm4a', 'aac', 'ogg', 'wav', 'opus', 'flac'];

  final _scroll = ScrollController();
  final _cc = ChatController.instance;
  final _caption = TextEditingController();
  Timer? _typingIdle;

  /// Files picked but not yet sent — the preview strip above the
  /// composer (WhatsApp-style) replaces the old separate send screen.
  final List<_PendingMedia> _pending = [];
  bool _sendingMedia = false;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _cc.registerPeer(widget.peer);
    _cc.addListener(_onUpdate);
    ConnectivityService.instance.addListener(_onUpdate);
    SettingsStore.instance.addListener(_onUpdate);
    _cc.setChatOpen(widget.peer.id, true);
    unawaited(_cc.openChat(widget.peer));
  }

  void _onUpdate() {
    if (mounted) {
      setState(() {});
      _scrollToBottom();
    }
  }

  @override
  void dispose() {
    _typingIdle?.cancel();
    _caption.dispose();
    _cc.setChatOpen(widget.peer.id, false);
    _cc.removeListener(_onUpdate);
    ConnectivityService.instance.removeListener(_onUpdate);
    SettingsStore.instance.removeListener(_onUpdate);
    _scroll.dispose();
    super.dispose();
  }

  void _send(String text) {
    unawaited(() async {
      try {
        await _cc.sendText(widget.peer, text);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Queued locally — $e')));
        }
      }
    }());
    _scrollToBottom();
  }

  void _onComposerChanged(String v) {
    _cc.sendTyping(widget.peer.id, v.trim().isNotEmpty);
    _typingIdle?.cancel();
    if (v.trim().isNotEmpty) {
      _typingIdle = Timer(const Duration(seconds: 3), () {
        _cc.sendTyping(widget.peer.id, false);
      });
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  String get _linkLabel {
    // Internet state is separate from P2P state — show it first.
    if (ConnectivityService.instance.isOffline) return 'No Internet';
    switch (_cc.linkStateFor(widget.peer.id)) {
      case PeerLinkState.connected:
        return _cc.connectionPathFor(widget.peer.id) == 'relay'
            ? 'Connected through relay · encrypted'
            : 'Direct P2P · encrypted';
      case PeerLinkState.ringing:
      case PeerLinkState.connecting:
      case PeerLinkState.reconnecting:
        return 'Connecting…';
      case PeerLinkState.failed:
        return 'Cannot connect — queued';
      default:
        return _cc.isPeerOnline(widget.peer.id)
            ? 'Active now'
            : 'Offline — messages will queue';
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final peer = widget.peer;
    final messages = _cc.messagesFor(peer.id);
    final typing = _cc.isTyping(peer.id);
    final link = _cc.linkStateFor(peer.id);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // Chat header
            Container(
              decoration: BoxDecoration(
                color: p.canvas,
                border: Border(bottom: BorderSide(color: p.hairline)),
              ),
              padding: const EdgeInsets.fromLTRB(4, 6, 8, 8),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_back, color: p.ink, size: 22),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: GestureDetector(
                      onTap: _showPeerInfo,
                      child: Row(
                        children: [
                          PeerAvatar(peer: peer, size: 36, showVerified: false),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        peer.name,
                                        style: AppText.headline(context)
                                            .copyWith(fontSize: 15),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (peer.isVerified) ...[
                                      const SizedBox(width: 4),
                                      Icon(
                                        Icons.verified,
                                        size: 14,
                                        color: p.accent,
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  _linkLabel,
                                  style: AppText.caption(context).copyWith(
                                    color: link == PeerLinkState.connected
                                        ? p.online
                                        : p.inkSecondary,
                                    fontSize: 11,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.more_vert,
                      color: p.inkSecondary,
                      size: 20,
                    ),
                    onPressed: () => _showChatActions(context),
                  ),
                ],
              ),
            ),
            // Live P2P link status strip — reflects the real DataChannel
            // state, not just presence.
            Builder(
              builder: (context) {
                final (label, color) = switch (link) {
                  PeerLinkState.connected => (
                    _cc.connectionPathFor(peer.id) == 'relay'
                        ? 'P2P connected via relay · end-to-end encrypted'
                        : 'P2P connected · end-to-end encrypted',
                    p.online,
                  ),
                  PeerLinkState.ringing ||
                  PeerLinkState.connecting ||
                  PeerLinkState.reconnecting => (
                    'Establishing P2P connection…',
                    p.accent,
                  ),
                  PeerLinkState.failed => (
                    'P2P unavailable — messages will queue',
                    p.danger,
                  ),
                  _ =>
                    ConnectivityService.instance.isOffline
                        ? ('No internet — messages will queue', p.inkSecondary)
                        : _cc.isPeerOnline(peer.id)
                        ? ('P2P standby — peer online', p.inkSecondary)
                        : (
                            'Peer offline — messages will queue',
                            p.inkSecondary,
                          ),
                };
                return Container(
                  width: double.infinity,
                  color: p.subtle,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 5,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Icon(Icons.lock_outline, size: 11, color: color),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          label,
                          style: AppText.caption(context)
                              .copyWith(color: color, fontSize: 10.5),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            // Timeline — sits on the user's chosen wallpaper color.
            Expanded(
              child: Container(
                color: SettingsStore.instance.wallpaperColor == null
                    ? null
                    : Color(SettingsStore.instance.wallpaperColor!),
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  itemCount:
                      messages.length +
                      (typing ? 1 : 0) +
                      (_cc.hasEarlier(peer.id) ? 1 : 0),
                  itemBuilder: (context, i) {
                    var idx = i;
                    if (_cc.hasEarlier(peer.id)) {
                      if (idx == 0) return _loadEarlierButton();
                      idx--;
                    }
                    if (idx == messages.length) {
                      return TypingIndicator(name: peer.name);
                    }
                    final m = messages[idx];
                    final prev = idx > 0 ? messages[idx - 1] : null;
                    final next = idx < messages.length - 1
                        ? messages[idx + 1]
                        : null;
                    final sameSenderPrev =
                        prev != null && prev.isMine == m.isMine;
                    final sameSenderNext =
                        next != null && next.isMine == m.isMine;
                    return GestureDetector(
                      onLongPress: () => _confirmDeleteMessage(m),
                      child: ChatBubble(
                        message: m,
                        showAvatar:
                            !m.isMine && !sameSenderPrev && !sameSenderNext,
                        peerColor: peer.avatarColor,
                        peerUid: peer.id,
                      ),
                    );
                  },
                ),
              ),
            ),
            // Pending-media preview strip — thumbnails + caption + send,
            // all inside the chat screen (no separate composer route).
            if (_pending.isNotEmpty) _pendingPanel(p),
            // Composer
            Composer(
              onSend: _send,
              onChanged: _onComposerChanged,
              isRecording: false,
              onAttachment: _showAttachSheet,
              onCamera: _openCameraRoll,
            ),
          ],
        ),
      ),
    );
  }

  /// Long-press a bubble → delete it for this user only.
  void _confirmDeleteMessage(ChatMessage m) {
    final p = Palette.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.delete_outline, color: p.danger),
              title: const Text('Delete message'),
              subtitle: const Text('Removed on your device only'),
              onTap: () {
                Navigator.pop(ctx);
                unawaited(_cc.deleteMessage(widget.peer.id, m.id));
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Pagination affordance — pulls the next-older Firestore page into
  /// local history. Hidden automatically when history is exhausted.
  Widget _loadEarlierButton() {
    final p = Palette.of(context);
    return Center(
      child: TextButton.icon(
        onPressed: () => unawaited(_cc.loadEarlier(widget.peer.id)),
        icon: Icon(Icons.history, size: 16, color: p.inkSecondary),
        label: Text('Load earlier messages', style: AppText.caption(context)),
      ),
    );
  }

  /// Attachment menu — separate photo / video / document pickers.
  void _showAttachSheet() {
    final p = Palette.of(context);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Send media', style: AppText.headline(context)),
            ),
            _attachTile(
              ctx,
              p,
              Icons.photo_library_outlined,
              'Photos',
              'JPG, PNG, GIF, WebP — multiple selection',
              MediaPickKind.photos,
            ),
            _attachTile(
              ctx,
              p,
              Icons.videocam_outlined,
              'Videos',
              'MP4, MOV, WebM and more',
              MediaPickKind.videos,
            ),
            _attachTile(
              ctx,
              p,
              Icons.audiotrack_outlined,
              'Audio',
              'MP3, M4A, OGG, WAV and more',
              MediaPickKind.audio,
            ),
            _attachTile(
              ctx,
              p,
              Icons.insert_drive_file_outlined,
              'Documents',
              'Any file type',
              MediaPickKind.files,
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _attachTile(
    BuildContext ctx,
    Palette p,
    IconData icon,
    String title,
    String subtitle,
    MediaPickKind kind,
  ) {
    return ListTile(
      leading: Icon(icon, color: p.ink),
      title: Text(title),
      subtitle: Text(subtitle, style: AppText.caption(context)),
      onTap: () {
        Navigator.pop(ctx);
        unawaited(_pickMedia(kind));
      },
    );
  }

  /// Peer info sheet — opened by tapping the chat header.
  void _showPeerInfo() {
    final p = Palette.of(context);
    final peer = widget.peer;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            PeerAvatar(peer: peer, size: 72),
            const SizedBox(height: 10),
            Text(
              peer.name,
              style: AppText.headline(ctx).copyWith(fontSize: 17),
            ),
            Text(peer.handle, style: AppText.bodySecondary(ctx)),
            if (peer.keyId != null) ...[
              const SizedBox(height: 6),
              Text('Key ID: ${peer.keyId}', style: AppText.mono(ctx, size: 11)),
            ],
            const SizedBox(height: 8),
            ListTile(
              leading: Icon(Icons.verified_user_outlined, color: p.accent),
              title: const Text('Verify fingerprint'),
              subtitle: const Text('Compare safety numbers in person'),
              onTap: () {
                Navigator.pop(ctx);
                _showFingerprint();
              },
            ),
            ListTile(
              leading: Icon(Icons.block_outlined, color: p.danger),
              title: const Text('Block peer'),
              subtitle: const Text(
                'Stops all messages and calls from this peer',
              ),
              onTap: () {
                Navigator.pop(ctx);
                SettingsStore.instance.blockPeer(
                  peer.id,
                  name: peer.name,
                  handle: peer.handle,
                );
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text('${peer.name} blocked')));
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Safety-number dialog — shows the peer's published key ID in
  /// grouped form for out-of-band comparison.
  void _showFingerprint() {
    final p = Palette.of(context);
    final keyId = widget.peer.keyId ?? 'unavailable';
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Safety number', style: AppText.headline(ctx)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.peer.name,
              style: AppText.body(ctx).copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: p.subtle,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                keyId,
                style: AppText.mono(ctx, size: 15, weight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Verify this matches the fingerprint shown on '
              '${widget.peer.name}\'s device. If it differs, someone '
              'may be intercepting your chat.',
              style: AppText.caption(ctx),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Camera button → photo picker (no dedicated camera capture plugin).
  void _openCameraRoll() {
    unawaited(_pickMedia(MediaPickKind.photos));
  }

  // ------------------------------------------------------------------
  // In-chat media composer — pick → preview strip → send, no route.
  // ------------------------------------------------------------------

  List<String>? _pickExts(MediaPickKind kind) => switch (kind) {
    MediaPickKind.photos => _photoExts,
    MediaPickKind.videos => _videoExts,
    MediaPickKind.audio => _audioExts,
    MediaPickKind.files => null,
  };

  String _mimeFor(String name) {
    final ext = name.split('.').last.toLowerCase();
    return switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'heic' || 'heif' => 'image/heic',
      'bmp' => 'image/bmp',
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mkv' => 'video/x-matroska',
      '3gp' => 'video/3gpp',
      'mp3' => 'audio/mpeg',
      'm4a' => 'audio/mp4',
      'aac' => 'audio/aac',
      'ogg' => 'audio/ogg',
      'wav' => 'audio/wav',
      'opus' => 'audio/opus',
      'flac' => 'audio/flac',
      _ => 'application/octet-stream',
    };
  }

  bool _isVideoName(String name) {
    final ext = name.split('.').last.toLowerCase();
    return _videoExts.contains(ext) || ext == 'mov';
  }

  bool _isImageName(String name) {
    final ext = name.split('.').last.toLowerCase();
    return _photoExts.contains(ext);
  }

  /// Open the system picker and append valid files to the preview
  /// strip. Bad files are rejected up front with a snackbar.
  Future<void> _pickMedia(MediaPickKind kind) async {
    if (_picking || _sendingMedia) return;
    setState(() => _picking = true);
    try {
      final type = switch (kind) {
        MediaPickKind.files => FileType.any,
        _ => FileType.custom,
      };
      final picked = await FilePicker.pickFiles(
        type: type,
        allowedExtensions: _pickExts(kind),
      );
      if (picked.isEmpty) return;
      var added = 0;
      for (final f in picked) {
        final path = f.path;
        if (path == null) continue;
        final int size;
        try {
          size = await f.xFile.length();
        } catch (_) {
          continue;
        }
        try {
          ChatController.validateMediaFile(f.name, size);
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('$e')));
          }
          continue;
        }
        _pending.add(
          _PendingMedia(
            path: path,
            name: f.name,
            size: size,
            mime: _mimeFor(f.name),
          ),
        );
        added++;
      }
      if (added > 0 && mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Pick failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  /// Send every pending file sequentially; the caption rides on the
  /// first file only (one caption per batch, like WhatsApp albums).
  /// Per-file progress already renders on the bubbles via _transfers.
  Future<void> _sendPending() async {
    if (_pending.isEmpty || _sendingMedia) return;
    setState(() => _sendingMedia = true);
    final files = List.of(_pending);
    final caption = _caption.text.trim();
    var i = 0;
    for (final f in files) {
      try {
        await _cc.sendMedia(
          widget.peer,
          filePath: f.path,
          name: f.name,
          mime: f.mime,
          caption: i == 0 && caption.isNotEmpty ? caption : null,
        );
      } catch (_) {
        // sendMedia already marked the bubble failed — keep going so
        // one bad file doesn't block the rest of the batch.
      }
      i++;
    }
    if (!mounted) return;
    setState(() {
      _pending.clear();
      _sendingMedia = false;
      _caption.clear();
    });
    _scrollToBottom();
  }

  /// Preview strip above the composer: thumbnails, caption field,
  /// file count, clear + send.
  Widget _pendingPanel(Palette p) {
    return Container(
      decoration: BoxDecoration(
        color: p.card,
        border: Border(top: BorderSide(color: p.hairline)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 72,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _pending.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) => _thumb(p, _pending[i], i),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _caption,
            maxLines: 2,
            minLines: 1,
            decoration: const InputDecoration(
              hintText: 'Add a caption…',
              isDense: true,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                '${_pending.length} file${_pending.length == 1 ? '' : 's'}',
                style: AppText.caption(context),
              ),
              const Spacer(),
              if (!_sendingMedia)
                TextButton(
                  onPressed: () => setState(() {
                    _pending.clear();
                    _caption.clear();
                  }),
                  child: Text(
                    'Clear',
                    style: AppText.caption(context).copyWith(color: p.danger),
                  ),
                ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _sendingMedia ? null : _sendPending,
                icon: _sendingMedia
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.send_rounded, size: 16),
                label: Text(_sendingMedia ? 'Sending…' : 'Send'),
                style: FilledButton.styleFrom(
                  backgroundColor: p.accent,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _thumb(Palette p, _PendingMedia f, int index) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: p.subtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.hairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: _isImageName(f.name)
              ? Image.file(File(f.path), fit: BoxFit.cover)
              : Center(
                  child: Icon(
                    _isVideoName(f.name)
                        ? Icons.videocam_outlined
                        : f.mime.startsWith('audio/')
                        ? Icons.audiotrack_outlined
                        : Icons.insert_drive_file_outlined,
                    color: p.inkSecondary,
                    size: 26,
                  ),
                ),
        ),
        if (!_sendingMedia)
          Positioned(
            top: -5,
            right: -5,
            child: GestureDetector(
              onTap: () => setState(() => _pending.removeAt(index)),
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(color: p.ink, shape: BoxShape.circle),
                child: const Icon(Icons.close, size: 13, color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }

  /// Chat settings sheet — mute/archive/wallpaper/fingerprint/delete.
  Future<void> _showChatActions(BuildContext context) async {
    await _cc.loadConvMeta(widget.peer.id);
    if (!context.mounted) return;
    final p = Palette.of(context);
    final muted = _cc.isMuted(widget.peer.id);
    final pinned = _cc.isPinned(widget.peer.id);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Chat settings', style: AppText.headline(context)),
              ),
              ListTile(
                leading: Icon(Icons.push_pin_outlined, color: p.ink),
                title: Text(pinned ? 'Unpin chat' : 'Pin chat'),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_cc.togglePin(widget.peer.id));
                },
              ),
              ListTile(
                leading: Icon(Icons.palette_outlined, color: p.ink),
                title: const Text('Chat wallpaper'),
                onTap: () {
                  Navigator.pop(ctx);
                  WallpaperPicker.show(context);
                },
              ),
              ListTile(
                leading: Icon(Icons.qr_code_2, color: p.ink),
                title: const Text('Verify peer fingerprint'),
                subtitle: Text(
                  widget.peer.keyId ?? 'No key ID',
                  style: AppText.mono(context, size: 11),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _showFingerprint();
                },
              ),
              ListTile(
                leading: Icon(
                  muted
                      ? Icons.notifications_active_outlined
                      : Icons.notifications_off_outlined,
                  color: p.ink,
                ),
                title: Text(
                  muted ? 'Unmute notifications' : 'Mute notifications',
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_cc.toggleMute(widget.peer.id));
                },
              ),
              ListTile(
                leading: Icon(Icons.archive_outlined, color: p.ink),
                title: const Text('Archive chat'),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_cc.toggleArchive(widget.peer.id));
                  Navigator.of(context).pop();
                },
              ),
              ListTile(
                leading: Icon(Icons.delete_forever_outlined, color: p.danger),
                title: const Text('Delete chat'),
                subtitle: const Text(
                  'Clears history on your device — peer keeps theirs',
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_cc.deleteConversation(widget.peer.id));
                  Navigator.of(context).pop();
                },
              ),
              const SizedBox(height: 8),
              Hairline(),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// A picked file waiting in the composer preview strip.
class _PendingMedia {
  _PendingMedia({
    required this.path,
    required this.name,
    required this.size,
    required this.mime,
  });

  final String path;
  final String name;
  final int size;
  final String mime;
}
