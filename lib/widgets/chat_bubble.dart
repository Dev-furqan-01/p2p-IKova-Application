import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../core/services/chat_controller.dart';
import '../models/peer.dart';
import '../screens/media_viewer_screen.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Grouped chat bubble with tail-less rounded corners (18–20px radius),
/// timestamp + delivery ticks for outgoing messages.
class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.message,
    this.showAvatar = false,
    this.peerColor,
    this.peerUid,
  });

  final ChatMessage message;
  final bool showAvatar;
  final Color? peerColor;

  /// Conversation peer — needed for tap-to-download on media that was
  /// declined by the auto-download preference.
  final String? peerUid;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final isMine = message.isMine;

    final bubbleColor = isMine ? p.accent : p.subtle;
    final textColor = isMine ? Colors.white : p.ink;
    final metaColor = isMine
        ? Colors.white.withValues(alpha: 0.75)
        : p.inkSecondary;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      child: Row(
        mainAxisAlignment: isMine
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMine && showAvatar)
            Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 2),
              child: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: peerColor ?? p.hairlineStrong,
                  shape: BoxShape.circle,
                ),
              ),
            )
          else if (!isMine)
            const SizedBox(width: 36),
          Flexible(
            child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.74,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: bubbleColor,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(18),
                  topRight: const Radius.circular(18),
                  bottomLeft: Radius.circular(isMine ? 18 : 6),
                  bottomRight: Radius.circular(isMine ? 6 : 18),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.type == MessageType.image ||
                      message.type == MessageType.video ||
                      message.type == MessageType.file ||
                      message.type == MessageType.voice)
                    _MediaBody(
                      message: message,
                      isMine: isMine,
                      textColor: textColor,
                      metaColor: metaColor,
                      peerUid: peerUid,
                    )
                  else
                    Text(
                      message.text,
                      style: AppText.body(context)
                          .copyWith(color: textColor, height: 1.35),
                    ),
                  // Failed / cancelled marker for media + text alike.
                  if (message.status == MessageStatus.failed ||
                      message.status == MessageStatus.cancelled) ...[
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          message.status == MessageStatus.failed
                              ? Icons.error_outline
                              : Icons.close,
                          size: 13,
                          color: isMine
                              ? Colors.white.withValues(alpha: 0.9)
                              : p.danger,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          message.status == MessageStatus.failed
                              ? 'Failed'
                              : 'Cancelled',
                          style: AppText.caption(context).copyWith(
                            color: isMine
                                ? Colors.white.withValues(alpha: 0.9)
                                : p.danger,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 3),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        message.timestamp,
                        style: AppText.mono(
                          context,
                          size: 10,
                          color: metaColor,
                        ),
                      ),
                      if (isMine) ...[
                        const SizedBox(width: 4),
                        _Ticks(status: message.status, color: metaColor),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (isMine) const SizedBox(width: 36) else const SizedBox.shrink(),
        ],
      ),
    );
  }
}

class _Ticks extends StatelessWidget {
  const _Ticks({required this.status, required this.color});

  final MessageStatus status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    IconData icon;
    switch (status) {
      case MessageStatus.sending:
        icon = Icons.schedule;
        break;
      case MessageStatus.sent:
        icon = Icons.done;
        break;
      case MessageStatus.delivered:
        icon = Icons.done_all;
        break;
      case MessageStatus.seen:
        icon = Icons.done_all;
        break;
      case MessageStatus.failed:
        icon = Icons.error_outline;
        break;
      case MessageStatus.cancelled:
        icon = Icons.close;
        break;
    }
    // Seen ticks must contrast with BOTH accents: light 0xFF254EDB and
    // dark 0xFF4F75FF — the old 0xFF4F75FF was identical to darkAccent
    // and rendered invisible on dark-mode bubbles.
    return Icon(
      icon,
      size: 13,
      color: status == MessageStatus.seen
          ? const Color(0xFF8FD3FF)
          : status == MessageStatus.failed || status == MessageStatus.cancelled
          ? Palette.of(context).danger
          : color.withValues(alpha: 0.8),
    );
  }
}

/// Animated "typing…" bubble shown at the bottom of an incoming thread.
class TypingIndicator extends StatefulWidget {
  const TypingIndicator({super.key, this.name});

  final String? name;

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: p.subtle,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(18),
                topRight: Radius.circular(18),
                bottomRight: Radius.circular(18),
                bottomLeft: Radius.circular(6),
              ),
            ),
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(3, (i) {
                    final t = (_c.value - i * 0.18).clamp(0.0, 1.0);
                    final bounce = (t < 0.5 ? t * 2 : 2 - t * 2).clamp(
                      0.0,
                      1.0,
                    );
                    return Container(
                      width: 6,
                      height: 6,
                      margin: const EdgeInsets.symmetric(horizontal: 2.5),
                      decoration: BoxDecoration(
                        color: p.inkSecondary.withValues(
                          alpha: 0.35 + bounce * 0.55,
                        ),
                        shape: BoxShape.circle,
                      ),
                    );
                  }),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Media payload inside a bubble: image thumbnail, video first-frame,
/// or document row — plus caption, transfer progress and cancel.
class _MediaBody extends StatelessWidget {
  const _MediaBody({
    required this.message,
    required this.isMine,
    required this.textColor,
    required this.metaColor,
    this.peerUid,
  });

  final ChatMessage message;
  final bool isMine;
  final Color textColor;
  final Color metaColor;
  final String? peerUid;

  String? get _caption {
    final t = message.text;
    final i = t.indexOf(' — ');
    return i >= 0 ? t.substring(i + 3) : null;
  }

  String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final path = message.mediaPath;
    final transfer = message.transfer;
    final hasFile = path != null && File(path).existsSync();
    // Incoming media with metadata but no local file — auto-download
    // was off (or storage was cleared). Tap asks the sender to replay.
    final needsDownload =
        !isMine && path == null && message.mediaName != null && peerUid != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: needsDownload
              ? () => _requestDownload(context)
              : hasFile
              ? () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => MediaViewerScreen(message: message),
                  ),
                )
              : null,
          child: needsDownload
              ? _downloadTile(context, p)
              : switch (message.type) {
            MessageType.image =>
              hasFile
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.file(
                        File(path),
                        width: MediaQuery.sizeOf(context).width * 0.58,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => _placeholder(p),
                      ),
                    )
                  : _placeholder(p),
            MessageType.video => _VideoBubble(path: hasFile ? path : null),
            _ => _FileRow(
              name: message.mediaName ?? message.text,
              sizeLabel: message.mediaSize != null
                  ? _sizeLabel(message.mediaSize!)
                  : null,
              mime: message.mediaMime,
              palette: p,
              enabled: hasFile,
            ),
          },
        ),
        if (_caption != null) ...[
          const SizedBox(height: 6),
          Text(
            _caption!,
            style: AppText.body(context)
                .copyWith(color: textColor, height: 1.35),
          ),
        ],
        if (transfer != null) ...[
          const SizedBox(height: 6),
          _TransferBar(
            transfer: transfer,
            isMine: isMine,
            messageId: message.id,
            metaColor: metaColor,
          ),
        ],
      ],
    );
  }

  Widget _placeholder(Palette p) {
    return Container(
      width: 180,
      height: 140,
      decoration: BoxDecoration(
        color: p.subtle,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(Icons.broken_image_outlined, color: p.inkSecondary, size: 30),
    );
  }

  /// Placeholder for media that was never downloaded — name, size and
  /// a download affordance instead of a broken thumbnail.
  Widget _downloadTile(BuildContext context, Palette p) {
    final sizeLabel = message.mediaSize != null
        ? _sizeLabel(message.mediaSize!)
        : null;
    final subtitle = [?sizeLabel, 'Tap to download'].join(' · ');
    return Container(
      constraints: const BoxConstraints(minWidth: 200),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.download_outlined, size: 20, color: p.accent),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  message.mediaName ?? message.text,
                  style: AppText.body(context)
                      .copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(subtitle, style: AppText.caption(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _requestDownload(BuildContext context) async {
    final uid = peerUid;
    if (uid == null) return;
    final transferId = message.id.startsWith('media-')
        ? message.id.substring(6)
        : message.id;
    final ok = await ChatController.instance.requestMediaDownload(
      uid,
      transferId,
    );
    if (context.mounted && !ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Peer unreachable — try again')),
      );
    }
  }
}

/// Video bubble: first-frame thumbnail + play affordance + meta strip.
class _VideoBubble extends StatefulWidget {
  const _VideoBubble({required this.path});

  final String? path;

  @override
  State<_VideoBubble> createState() => _VideoBubbleState();
}

class _VideoBubbleState extends State<_VideoBubble> {
  VideoPlayerController? _c;

  @override
  void initState() {
    super.initState();
    final path = widget.path;
    if (path == null) return;
    _c = VideoPlayerController.file(File(path))
      ..initialize()
          .then((_) {
            if (mounted) setState(() {});
          })
          .catchError((_) {});
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final w = MediaQuery.sizeOf(context).width * 0.58;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: w,
        height: w * 0.62,
        color: Colors.black87,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (c != null && c.value.isInitialized)
              FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: c.value.size.width,
                  height: c.value.size.height,
                  child: VideoPlayer(c),
                ),
              )
            else
              Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white54,
                  ),
                ),
              ),
            Center(
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow,
                  color: Colors.white,
                  size: 26,
                ),
              ),
            ),
            Positioned(
              left: 8,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  c != null && c.value.isInitialized
                      ? _fmt(c.value.duration)
                      : '…',
                  style: AppText.mono(context, size: 10, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _fmt(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}

/// Document/file row inside a bubble.
class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.name,
    required this.sizeLabel,
    required this.mime,
    required this.palette,
    required this.enabled,
  });

  final String name;
  final String? sizeLabel;
  final String? mime;
  final Palette palette;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final ext = name.split('.').last.toLowerCase();
    final isImage = ['jpg', 'jpeg', 'png', 'gif', 'webp'].contains(ext);
    final isVideo = ['mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp'].contains(ext);
    final isAudio = [
      'mp3',
      'm4a',
      'aac',
      'ogg',
      'wav',
      'opus',
      'flac',
    ].contains(ext);
    final icon = isImage
        ? Icons.image_outlined
        : isVideo
        ? Icons.videocam_outlined
        : isAudio
        ? Icons.audio_file_outlined
        : Icons.insert_drive_file_outlined;
    return Opacity(
      opacity: enabled ? 1 : 0.6,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: palette.inkSecondary),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  style: AppText.body(context)
                      .copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (sizeLabel != null)
                  Text(sizeLabel!, style: AppText.mono(context, size: 10)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Progress bar + cancel for an in-flight transfer.
class _TransferBar extends StatelessWidget {
  const _TransferBar({
    required this.transfer,
    required this.isMine,
    required this.messageId,
    required this.metaColor,
  });

  final MediaTransferProgress transfer;
  final bool isMine;
  final String messageId;
  final Color metaColor;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final pct = (transfer.fraction * 100).toStringAsFixed(0);
    final label = switch (transfer.state) {
      'preparing' => 'Preparing…',
      'sending' => 'Sending $pct%',
      'receiving' => 'Receiving $pct%',
      _ => transfer.state,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          transfer.state == 'receiving'
              ? Icons.download_outlined
              : Icons.upload_outlined,
          size: 13,
          color: metaColor,
        ),
        const SizedBox(width: 5),
        Text(label, style: AppText.mono(context, size: 10, color: metaColor)),
        const SizedBox(width: 8),
        SizedBox(
          width: 90,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: transfer.fraction,
              minHeight: 4,
              backgroundColor: metaColor.withValues(alpha: 0.25),
              valueColor: AlwaysStoppedAnimation(p.accent),
            ),
          ),
        ),
        if (isMine &&
            (transfer.state == 'sending' || transfer.state == 'preparing')) ...[
          const SizedBox(width: 6),
          InkWell(
            onTap: () =>
                ChatController.instance.cancelTransfer(messageId.substring(6)),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(Icons.close, size: 14, color: metaColor),
            ),
          ),
        ],
      ],
    );
  }
}
