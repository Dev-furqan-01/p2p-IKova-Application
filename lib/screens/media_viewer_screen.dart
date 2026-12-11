import 'dart:io';

import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../models/peer.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Full-screen media viewer: zoomable images, playable videos, and a
/// document detail view with save/share actions.
class MediaViewerScreen extends StatefulWidget {
  const MediaViewerScreen({super.key, required this.message});

  final ChatMessage message;

  @override
  State<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends State<MediaViewerScreen> {
  VideoPlayerController? _video;
  bool _saving = false;

  String? get _path => widget.message.mediaPath;
  bool get _isVideo => widget.message.type == MessageType.video;
  bool get _isImage => widget.message.type == MessageType.image;
  bool get _isAudio => widget.message.type == MessageType.voice;

  @override
  void initState() {
    super.initState();
    // video_player also decodes audio-only files — voice notes get the
    // same player UI (minus the video surface, which renders black).
    if ((_isVideo || _isAudio) && _path != null) {
      _video = VideoPlayerController.file(File(_path!))
        ..initialize()
            .then((_) {
              if (mounted) setState(() {});
              _video?.play();
            })
            .catchError((_) {});
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  String _sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _saveToGallery() async {
    final path = _path;
    if (path == null || _saving) return;
    setState(() => _saving = true);
    try {
      var hasAccess = await Gal.hasPermission(toAlbum: false);
      if (!hasAccess) {
        hasAccess = await Gal.requestPermission(toAlbum: false);
      }
      if (!hasAccess) {
        _toast('Gallery permission denied');
        return;
      }
      if (_isImage) {
        await Gal.putImage(path, album: 'iKova');
      } else if (_isVideo) {
        await Gal.putVideo(path, album: 'iKova');
      } else {
        _toast('Only images and videos can be saved to gallery');
        return;
      }
      _toast('Saved to gallery');
    } catch (e) {
      _toast('Save failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _share() async {
    final path = _path;
    if (path == null) return;
    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path)], text: widget.message.mediaName),
      );
    } catch (e) {
      _toast('Share failed: $e');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final path = _path;
    final name = widget.message.mediaName ?? 'file';
    final size = widget.message.mediaSize;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name,
              style: AppText.headline(context)
                  .copyWith(color: Colors.white, fontSize: 15),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (size != null)
              Text(
                _sizeLabel(size),
                style: AppText.mono(context, size: 10, color: Colors.white70),
              ),
          ],
        ),
        actions: [
          if (_isImage || _isVideo)
            IconButton(
              tooltip: 'Save to gallery',
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.download_outlined),
              onPressed: _saving ? null : _saveToGallery,
            ),
          IconButton(
            tooltip: 'Share',
            icon: const Icon(Icons.share_outlined),
            onPressed: _share,
          ),
        ],
      ),
      body: path == null || !File(path).existsSync()
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.broken_image_outlined,
                    size: 48,
                    color: Colors.white38,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Media file not available',
                    style: AppText.bodySecondary(context)
                        .copyWith(color: Colors.white70),
                  ),
                ],
              ),
            )
          : _isImage
          ? _imageView(path)
          : _isVideo || _isAudio
          ? _videoView()
          : _fileView(path, p),
    );
  }

  Widget _imageView(String path) {
    return InteractiveViewer(
      minScale: 0.5,
      maxScale: 5,
      child: Center(
        child: Image.file(
          File(path),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              const Icon(Icons.broken_image, size: 64, color: Colors.white38),
        ),
      ),
    );
  }

  Widget _videoView() {
    final c = _video;
    if (c == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: c,
      builder: (context, v, _) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_isAudio)
                Icon(Icons.audio_file_outlined, size: 72, color: Colors.white54)
              else
                AspectRatio(
                  aspectRatio: v.size.aspectRatio > 0
                      ? v.size.aspectRatio
                      : 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: VideoPlayer(c),
                  ),
                ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    VideoProgressIndicator(
                      c,
                      allowScrubbing: true,
                      colors: const VideoProgressColors(
                        playedColor: Colors.white,
                        bufferedColor: Colors.white38,
                        backgroundColor: Colors.white24,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Text(
                          _fmt(v.position),
                          style: AppText.mono(
                            context,
                            size: 11,
                            color: Colors.white70,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          iconSize: 36,
                          color: Colors.white,
                          icon: Icon(
                            v.isPlaying
                                ? Icons.pause_circle
                                : Icons.play_circle,
                          ),
                          onPressed: () => setState(
                            () => v.isPlaying ? c.pause() : c.play(),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _fmt(v.duration),
                          style: AppText.mono(
                            context,
                            size: 11,
                            color: Colors.white70,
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
      },
    );
  }

  Widget _fileView(String path, Palette p) {
    final name = widget.message.mediaName ?? 'file';
    final size = widget.message.mediaSize;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: Colors.white12,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(
                Icons.insert_drive_file_outlined,
                size: 44,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              name,
              style: AppText.headline(context).copyWith(color: Colors.white),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (size != null) ...[
              const SizedBox(height: 6),
              Text(
                _sizeLabel(size),
                style: AppText.mono(context, size: 12, color: Colors.white70),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _share,
              icon: const Icon(Icons.share_outlined, size: 18),
              label: const Text('Share file'),
              style: FilledButton.styleFrom(
                backgroundColor: p.accent,
                foregroundColor: Colors.white,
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
