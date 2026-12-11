import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../core/services/chat_controller.dart';
import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../widgets/avatar.dart';

/// Which attachment category the picker should offer.
enum MediaPickKind { photos, videos, audio, files }

/// Media composer — pick real files (photos / videos / documents),
/// preview them, caption, and send as encrypted P2P chunks.
class MediaShareScreen extends StatefulWidget {
  const MediaShareScreen({
    super.key,
    required this.peer,
    this.kind = MediaPickKind.files,
  });

  final Peer peer;
  final MediaPickKind kind;

  @override
  State<MediaShareScreen> createState() => _MediaShareScreenState();
}

class _PickedFile {
  _PickedFile({required this.path, required this.name, required this.size});
  final String path;
  final String name;
  final int size;

  /// Filled in asynchronously by the video thumbnail probe.
  int? durationMs;
}

class _MediaShareScreenState extends State<MediaShareScreen> {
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

  final _caption = TextEditingController();
  final List<_PickedFile> _files = [];
  bool _picking = false;
  bool _sending = false;
  bool _cancelling = false;
  double _progress = 0;
  String _currentName = '';
  String? _activeTransferId;

  String get _title => switch (widget.kind) {
    MediaPickKind.photos => 'Send photos',
    MediaPickKind.videos => 'Send videos',
    MediaPickKind.audio => 'Send audio',
    MediaPickKind.files => 'Send media',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _pick());
  }

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  FileType get _pickType => switch (widget.kind) {
    MediaPickKind.photos => FileType.custom,
    MediaPickKind.videos => FileType.custom,
    MediaPickKind.audio => FileType.custom,
    MediaPickKind.files => FileType.any,
  };

  List<String>? get _pickExts => switch (widget.kind) {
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

  bool _isVideo(String name) {
    final ext = name.split('.').last.toLowerCase();
    return _videoExts.contains(ext) || ext == 'mov';
  }

  Future<void> _pick() async {
    if (_picking || _sending) return;
    setState(() => _picking = true);
    try {
      final picked = await FilePicker.pickFiles(
        type: _pickType,
        allowedExtensions: _pickExts,
      );
      if (picked.isEmpty) {
        // Nothing picked — leave screen if list is empty.
        if (_files.isEmpty && mounted) Navigator.pop(context);
        return;
      }
      for (final f in picked) {
        final path = f.path;
        if (path == null) continue;
        final int size;
        try {
          size = await f.xFile.length();
        } catch (_) {
          continue;
        }
        // Pre-validate so bad files are rejected before they enter the list.
        try {
          ChatController.validateMediaFile(f.name, size);
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('$e')));
          }
          continue;
        }
        _files.add(_PickedFile(path: path, name: f.name, size: size));
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Pick failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _removeAt(int i) => setState(() => _files.removeAt(i));

  void _onVideoDuration(String path, int ms) {
    for (final f in _files) {
      if (f.path == path) {
        f.durationMs = ms;
        break;
      }
    }
  }

  Future<void> _send() async {
    if (_files.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _cancelling = false;
      _progress = 0;
    });
    final cc = ChatController.instance;
    var done = 0;
    var failed = 0;
    var cancelled = 0;
    for (final f in List.of(_files)) {
      if (!mounted) return;
      setState(() => _currentName = f.name);
      try {
        ChatController.validateMediaFile(f.name, f.size);
        final mime = _mimeFor(f.name);
        final caption = _caption.text.trim().isEmpty
            ? null
            : _caption.text.trim();
        await cc.sendMedia(
          widget.peer,
          filePath: f.path,
          name: f.name,
          mime: mime,
          caption: caption,
          durationMs: f.durationMs,
          onTransferId: (tid) => _activeTransferId = tid,
          onProgress: (sent, total) {
            if (mounted) {
              setState(
                () => _progress =
                    (done + sent / (total == 0 ? 1 : total)) / _files.length,
              );
            }
          },
        );
      } on StateError catch (e) {
        if ('$e'.contains('cancelled')) {
          cancelled++;
        } else {
          failed++;
        }
      } catch (_) {
        failed++;
      }
      _activeTransferId = null;
      done++;
    }
    if (!mounted) return;
    Navigator.pop(context);
    final parts = <String>[
      if (done - failed - cancelled > 0) '${done - failed - cancelled} sent',
      if (failed > 0) '$failed failed',
      if (cancelled > 0) '$cancelled cancelled',
    ];
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(parts.isEmpty ? 'Nothing sent' : parts.join(' · ')),
      ),
    );
  }

  void _cancelActive() {
    final tid = _activeTransferId;
    if (tid != null) {
      ChatController.instance.cancelTransfer(tid);
      setState(() => _cancelling = true);
    }
  }

  String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  IconData _iconFor(String name) {
    if (_isVideo(name)) return Icons.videocam_outlined;
    final ext = name.split('.').last.toLowerCase();
    if (_photoExts.contains(ext)) return Icons.image_outlined;
    if (_audioExts.contains(ext)) return Icons.audiotrack_outlined;
    return Icons.insert_drive_file_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final peer = widget.peer;

    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        leading: IconButton(
          icon: Icon(Icons.close, color: p.ink),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '${_files.length} selected',
                  style: AppText.caption(context).copyWith(color: p.accent),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Recipient header
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            decoration: BoxDecoration(
              color: p.card,
              border: Border(bottom: BorderSide(color: p.hairline)),
            ),
            child: Row(
              children: [
                Text('To:', style: AppText.bodySecondary(context)),
                const SizedBox(width: 10),
                PeerAvatar(peer: peer, size: 30, showVerified: false),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    peer.name,
                    style: AppText.body(context)
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: p.accentSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.bolt, size: 12, color: p.accent),
                      const SizedBox(width: 4),
                      Text(
                        'Direct P2P',
                        style: AppText.caption(context)
                            .copyWith(color: p.accent, fontSize: 10),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_files.isEmpty && !_picking)
                  Padding(
                    padding: const EdgeInsets.all(48),
                    child: Center(
                      child: Column(
                        children: [
                          Icon(
                            Icons.photo_library_outlined,
                            size: 44,
                            color: p.inkSecondary,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'No files selected',
                            style: AppText.bodySecondary(context),
                          ),
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: _pick,
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Choose files'),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  for (var i = 0; i < _files.length; i++)
                    _FileRow(
                      file: _files[i],
                      icon: _iconFor(_files[i].name),
                      sizeLabel: _sizeLabel(_files[i].size),
                      isVideo: _isVideo(_files[i].name),
                      palette: p,
                      onRemove: () => _removeAt(i),
                      onVideoDuration: _onVideoDuration,
                    ),
                const SizedBox(height: 16),
                TextField(
                  controller: _caption,
                  maxLines: 3,
                  minLines: 1,
                  decoration: const InputDecoration(hintText: 'Add a caption…'),
                ),
                if (_sending) ...[
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _progress,
                      minHeight: 4,
                      backgroundColor: p.subtle,
                      valueColor: AlwaysStoppedAnimation(p.accent),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Sending $_currentName — '
                          '${(_progress * 100).toStringAsFixed(0)}%',
                          style: AppText.mono(context, size: 11),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (!_cancelling)
                        TextButton(
                          onPressed: _cancelActive,
                          child: Text(
                            'Cancel',
                            style: AppText.caption(context)
                                .copyWith(color: p.danger),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _QuickChip(
                      icon: Icons.photo_library_outlined,
                      label: 'Add more',
                      palette: p,
                      onTap: _pick,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(Icons.close, size: 17, color: p.inkSecondary),
                      label: Text(
                        'Cancel',
                        style: AppText.body(context)
                            .copyWith(color: p.inkSecondary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _files.isEmpty || _sending ? null : _send,
                      icon: _sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.send_rounded, size: 17),
                      label: Text(_sending ? 'Sending…' : 'Send'),
                      style: FilledButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: p.hairlineStrong,
                        minimumSize: const Size(0, 42),
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(21),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.file,
    required this.icon,
    required this.sizeLabel,
    required this.isVideo,
    required this.palette,
    required this.onRemove,
    required this.onVideoDuration,
  });

  final _PickedFile file;
  final IconData icon;
  final String sizeLabel;
  final bool isVideo;
  final Palette palette;
  final VoidCallback onRemove;
  final void Function(String path, int ms) onVideoDuration;

  bool get _isImage {
    final ext = file.name.split('.').last.toLowerCase();
    return [
      'jpg',
      'jpeg',
      'png',
      'gif',
      'webp',
      'heic',
      'heif',
      'bmp',
    ].contains(ext);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.hairline),
      ),
      child: Row(
        children: [
          // Preview thumbnail: real image, video first-frame, or icon.
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 56,
              height: 56,
              child: _isImage
                  ? Image.file(
                      File(file.path),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _thumbFallback(),
                    )
                  : isVideo
                  ? _VideoThumb(
                      path: file.path,
                      onDuration: (ms) => onVideoDuration(file.path, ms),
                    )
                  : _thumbFallback(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  file.name,
                  style: AppText.body(context)
                      .copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  isVideo && file.durationMs != null
                      ? '$sizeLabel · ${_fmtDuration(file.durationMs!)}'
                      : sizeLabel,
                  style: AppText.mono(context, size: 11),
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, size: 18, color: palette.inkSecondary),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }

  Widget _thumbFallback() {
    return Container(
      color: palette.subtle,
      child: Icon(icon, color: palette.ink, size: 24),
    );
  }

  static String _fmtDuration(int ms) {
    final s = ms ~/ 1000;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}

/// First-frame thumbnail + duration probe for a picked video.
class _VideoThumb extends StatefulWidget {
  const _VideoThumb({required this.path, required this.onDuration});

  final String path;
  final void Function(int ms) onDuration;

  @override
  State<_VideoThumb> createState() => _VideoThumbState();
}

class _VideoThumbState extends State<_VideoThumb> {
  VideoPlayerController? _c;

  @override
  void initState() {
    super.initState();
    _c = VideoPlayerController.file(File(widget.path))
      ..initialize()
          .then((_) {
            if (!mounted) return;
            setState(() {});
            final d = _c?.value.duration;
            if (d != null) widget.onDuration(d.inMilliseconds);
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
    if (c == null || !c.value.isInitialized) {
      return Container(
        color: Palette.of(context).subtle,
        child: const Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: c.value.size.width,
            height: c.value.size.height,
            child: VideoPlayer(c),
          ),
        ),
        Center(
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: const BoxDecoration(
              color: Colors.black54,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.play_arrow, color: Colors.white, size: 18),
          ),
        ),
      ],
    );
  }
}

class _QuickChip extends StatelessWidget {
  const _QuickChip({
    required this.icon,
    required this.label,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Palette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: palette.hairlineStrong),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: palette.ink),
            const SizedBox(width: 7),
            Text(label, style: AppText.body(context)),
          ],
        ),
      ),
    );
  }
}
