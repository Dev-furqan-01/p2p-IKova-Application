import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/services/app_lock.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import 'app_logo.dart';

/// Full-screen PIN gate shown over the app while [AppLock.locked].
/// 4-digit PIN, SHA-256 verified against Keystore-backed storage.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String _pin = '';
  bool _wrong = false;
  String? _lockoutMsg;

  /// Hidden input that brings up the soft keyboard — digits typed on
  /// it feed the same [_pin] state as the on-screen numpad.
  final _kbd = TextEditingController();
  final _kbdFocus = FocusNode();

  static const _maxLen = 4;

  @override
  void dispose() {
    _kbd.dispose();
    _kbdFocus.dispose();
    super.dispose();
  }

  /// Keep the hidden field's text in sync with [_pin] so keyboard and
  /// numpad never disagree (and backspace on the keyboard works).
  void _syncKbd() {
    _kbd.value = TextEditingValue(
      text: _pin,
      selection: TextSelection.collapsed(offset: _pin.length),
    );
  }

  void _press(String d) {
    if (_pin.length >= _maxLen) return;
    setState(() {
      _pin += d;
      _wrong = false;
      _lockoutMsg = null;
    });
    _syncKbd();
    if (_pin.length >= 4) _try();
  }

  void _backspace() {
    setState(() {
      if (_pin.isNotEmpty) _pin = _pin.substring(0, _pin.length - 1);
    });
    _syncKbd();
  }

  /// Soft-keyboard input — the field only accepts digits; we diff the
  /// new text against [_pin] to support typing AND backspace.
  void _onKbdInput(String v) {
    final digits = v.replaceAll(RegExp(r'[^0-9]'), '');
    setState(() {
      if (digits.length > _pin.length) {
        for (
          var i = _pin.length;
          i < digits.length && _pin.length < _maxLen;
          i++
        ) {
          _pin += digits[i];
        }
      } else {
        _pin = digits.length > _maxLen
            ? digits.substring(0, _maxLen)
            : digits;
      }
      _wrong = false;
      _lockoutMsg = null;
    });
    _syncKbd();
    if (_pin.length >= _maxLen) _try();
  }

  Future<void> _try() async {
    // Surface an active brute-force lockout instead of a generic error.
    final left = AppLock.instance.lockoutRemaining;
    if (left != null) {
      if (mounted) {
        setState(() {
          _pin = '';
          _lockoutMsg = 'Too many attempts — try again in ${left.inSeconds}s';
        });
        _syncKbd();
      }
      return;
    }
    final ok = await AppLock.instance.verify(_pin);
    if (!ok && mounted) {
      setState(() {
        _pin = '';
        _wrong = true;
        final l = AppLock.instance.lockoutRemaining;
        _lockoutMsg = l == null
            ? null
            : 'Too many attempts — try again in ${l.inSeconds}s';
      });
      _syncKbd();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: p.canvas,
      body: SafeArea(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const AppLogo(size: 44),
            const SizedBox(height: 18),
            Text('iKova is locked', style: AppText.title(context)),
            const SizedBox(height: 6),
            Text(
              'Enter your PIN to continue',
              style: AppText.bodySecondary(context),
            ),
            const SizedBox(height: 28),
            // PIN dots — tapping refocuses the hidden field so the
            // soft keyboard opens; the field itself is invisible.
            GestureDetector(
              onTap: () => _kbdFocus.requestFocus(),
              child: SizedBox(
                width: 200,
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(_maxLen, (i) {
                      final filled = i < _pin.length;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        margin: const EdgeInsets.symmetric(horizontal: 5),
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _wrong
                              ? p.danger
                              : filled
                              ? p.accent
                              : p.hairlineStrong,
                        ),
                      );
                    }),
                  ),
                  Positioned.fill(
                    child: Opacity(
                      opacity: 0,
                      child: ExcludeSemantics(
                        child: TextField(
                          controller: _kbd,
                          focusNode: _kbdFocus,
                          autofocus: true,
                          showCursor: false,
                          enableInteractiveSelection: false,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                          ),
                          onChanged: _onKbdInput,
                        ),
                      ),
                    ),
                  ),
                  ],
                ),
              ),
            ),
            if (_wrong) ...[
              const SizedBox(height: 10),
              Text(
                'Wrong PIN — try again',
                style: AppText.caption(context).copyWith(color: p.danger),
              ),
            ],
            if (_lockoutMsg != null) ...[
              const SizedBox(height: 10),
              Text(
                _lockoutMsg!,
                style: AppText.caption(context).copyWith(color: p.danger),
              ),
            ],
            const SizedBox(height: 32),
            // Numpad
            for (final row in [
              ['1', '2', '3'],
              ['4', '5', '6'],
              ['7', '8', '9'],
              ['', '0', '⌫'],
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final k in row)
                      SizedBox(
                        width: 76,
                        child: k.isEmpty
                            ? const SizedBox(height: 60)
                            : _Key(
                                label: k,
                                palette: p,
                                onTap: () => k == '⌫' ? _backspace() : _press(k),
                              ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.label, required this.palette, required this.onTap});

  final String label;
  final Palette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.card,
      shape: CircleBorder(side: BorderSide(color: palette.hairline)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          height: 60,
          child: Center(
            child: Text(
              label,
              style: AppText.headline(context).copyWith(fontSize: 22),
            ),
          ),
        ),
      ),
    );
  }
}
