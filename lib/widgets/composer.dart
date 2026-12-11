import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Bottom message composer: + attachment, pill text field, camera, mic.
/// Voice button switches to a recording state when [isRecording].
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.onSend,
    this.onChanged,
    this.onAttachment,
    this.onCamera,
    this.isRecording = false,
  });

  final ValueChanged<String> onSend;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onAttachment;
  final VoidCallback? onCamera;
  final bool isRecording;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _controller = TextEditingController();
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final has = _controller.text.trim().isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _send() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    widget.onSend(text);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);

    if (widget.isRecording) {
      return _RecordingBar(palette: p);
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _RoundIcon(
              icon: Icons.add,
              color: p.inkSecondary,
              onTap: widget.onAttachment,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 140),
                decoration: BoxDecoration(
                  color: p.card,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: p.hairline),
                ),
                child: TextField(
                  controller: _controller,
                  minLines: 1,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  style: AppText.body(context),
                  decoration: InputDecoration(
                    hintText: 'Message',
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                  onSubmitted: (_) => _send(),
                  onChanged: widget.onChanged,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (_hasText)
              _RoundIcon(
                icon: Icons.send_rounded,
                color: Colors.white,
                background: p.accent,
                onTap: _send,
              )
            else
              _RoundIcon(
                icon: Icons.photo_camera_outlined,
                color: p.inkSecondary,
                onTap: widget.onCamera,
              ),
          ],
        ),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({
    required this.icon,
    required this.color,
    required this.onTap,
    this.background,
  });

  final IconData icon;
  final Color color;
  final VoidCallback? onTap;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background ?? Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(icon, color: color, size: 22),
        ),
      ),
    );
  }
}

/// Slide-to-cancel recording bar shown while holding the mic.
class _RecordingBar extends StatelessWidget {
  const _RecordingBar({required this.palette});

  final Palette palette;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: palette.card,
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: palette.hairlineStrong),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: palette.danger,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Recording… 0:07',
                      style: AppText.mono(
                        context,
                        size: 13,
                        color: palette.ink,
                      ),
                    ),
                    const Spacer(),
                    Text('Slide to cancel', style: AppText.caption(context)),
                    const SizedBox(width: 10),
                    Icon(
                      Icons.chevron_left,
                      color: palette.inkSecondary,
                      size: 20,
                    ),
                    const SizedBox(width: 6),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: palette.accent,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.send_rounded,
                color: Colors.white,
                size: 22,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
