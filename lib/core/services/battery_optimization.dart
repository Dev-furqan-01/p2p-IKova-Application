import 'package:flutter/services.dart';

/// Battery-optimization exemption — lets Android keep the app alive in
/// the background so Firestore listeners and P2P sessions keep working.
/// On aggressive OEMs (Xiaomi, Infinix, Oppo, Vivo) users may also need
/// to enable "Autostart" manually; we can't do that programmatically.
class BatteryOptimization {
  BatteryOptimization._();
  static final BatteryOptimization instance = BatteryOptimization._();

  static const _ch = MethodChannel('ikova/battery');

  /// True when the system is NOT allowed to doze-kill this app.
  Future<bool> isExempt() async {
    try {
      return await _ch.invokeMethod<bool>('isIgnoring') ?? false;
    } catch (_) {
      return false; // non-Android / plugin missing → treat as not exempt
    }
  }

  /// Opens the system "ignore battery optimizations" dialog for iKova.
  /// Returns true if the dialog was shown.
  Future<bool> requestExemption() async {
    try {
      return await _ch.invokeMethod<bool>('request') ?? false;
    } catch (_) {
      return false;
    }
  }
}
