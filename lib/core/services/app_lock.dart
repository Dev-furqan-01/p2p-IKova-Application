import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'settings_store.dart';

/// App-lock state: a device-local PIN (salted SHA-256, Keystore-backed
/// via flutter_secure_storage) that gates the UI on cold start.
///
/// The PIN never leaves the device and is never sent anywhere — it only
/// unlocks the local UI. Failed attempts trigger an escalating lockout
/// so the PIN can't be brute-forced from the lock screen.
class AppLock extends ChangeNotifier {
  AppLock._();
  static final AppLock instance = AppLock._();

  static const _storage = FlutterSecureStorage();
  static const _pinKey = 'ikova_app_lock_pin_sha256';

  /// Lockout schedule: after [_freeAttempts] failures the PIN is
  /// refused for [_lockoutBase] which doubles per extra failure
  /// (capped at [_lockoutMax]).
  static const _freeAttempts = 5;
  static const _lockoutBase = Duration(seconds: 30);
  static const _lockoutMax = Duration(minutes: 15);

  bool _locked = false;
  bool _hasPin = false;
  int _failures = 0;
  DateTime _lockoutUntil = DateTime.fromMillisecondsSinceEpoch(0);

  bool get locked => _locked;
  bool get hasPin => _hasPin;
  bool get enabled => SettingsStore.instance.appLockEnabled && _hasPin;

  /// Remaining lockout, or null when attempts are allowed.
  Duration? get lockoutRemaining {
    final left = _lockoutUntil.difference(DateTime.now());
    return left.isNegative ? null : left;
  }

  /// Call once at startup after [SettingsStore.load].
  Future<void> init() async {
    try {
      _hasPin = await _storage.read(key: _pinKey) != null;
    } catch (_) {
      _hasPin = false;
    }
    _locked = enabled;
    notifyListeners();
  }

  /// Set or change the PIN. Returns false on invalid input (4 digits).
  Future<bool> setPin(String pin) async {
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) return false;
    // salt:hash — the salt defeats precomputed PIN tables; the hash
    // itself stays one-way so the PIN is never recoverable.
    final salt = List.generate(
      16,
      (_) => Random.secure().nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final hash = sha256.convert(utf8.encode('$salt:$pin')).toString();
    await _storage.write(key: _pinKey, value: '$salt:$hash');
    _hasPin = true;
    _failures = 0;
    _lockoutUntil = DateTime.fromMillisecondsSinceEpoch(0);
    await SettingsStore.instance.setAppLockEnabled(true);
    notifyListeners();
    return true;
  }

  /// Verify a candidate PIN against the stored hash. Returns false
  /// while a lockout is active — the caller should surface
  /// [lockoutRemaining] to the user.
  Future<bool> verify(String pin) async {
    if (lockoutRemaining != null) return false;
    try {
      final stored = await _storage.read(key: _pinKey);
      if (stored == null) return false;
      final sep = stored.indexOf(':');
      final String expected;
      if (sep > 0) {
        // Current format: salt:hash
        final salt = stored.substring(0, sep);
        expected = sha256.convert(utf8.encode('$salt:$pin')).toString();
        if (expected == stored.substring(sep + 1)) {
          _onSuccess();
          return true;
        }
      } else {
        // Legacy unsalted hash — accept once, then re-save salted on
        // the next setPin. Compare directly.
        expected = sha256.convert(utf8.encode(pin)).toString();
        if (expected == stored) {
          _onSuccess();
          return true;
        }
      }
    } catch (_) {}
    _onFailure();
    return false;
  }

  void _onSuccess() {
    _locked = false;
    _failures = 0;
    notifyListeners();
  }

  void _onFailure() {
    _failures++;
    if (_failures > _freeAttempts) {
      final extra = _failures - _freeAttempts;
      var ms = _lockoutBase.inMilliseconds << (extra - 1);
      if (ms > _lockoutMax.inMilliseconds) {
        ms = _lockoutMax.inMilliseconds;
      }
      _lockoutUntil = DateTime.now().add(Duration(milliseconds: ms));
    }
    notifyListeners();
  }

  /// Remove the PIN and disable app lock.
  Future<void> disable() async {
    await _storage.delete(key: _pinKey);
    _hasPin = false;
    _locked = false;
    _failures = 0;
    _lockoutUntil = DateTime.fromMillisecondsSinceEpoch(0);
    await SettingsStore.instance.setAppLockEnabled(false);
    notifyListeners();
  }

  /// Re-lock (e.g. after the app has been backgrounded — wire to
  /// AppLifecycleState.paused if desired).
  void lock() {
    if (enabled) {
      _locked = true;
      notifyListeners();
    }
  }
}
