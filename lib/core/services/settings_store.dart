import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../storage/chat_database.dart';

/// Persistent user preferences backed by the local `settings` table.
///
/// Everything here is LOCAL-ONLY — prefs never leave the device, which
/// matches the app's no-cloud-backup privacy model. UI reads the
/// synchronous getters; writes go through the async setters which
/// persist and notify listeners so open screens rebuild.
class SettingsStore extends ChangeNotifier {
  SettingsStore._();
  static final SettingsStore instance = SettingsStore._();

  final _cache = <String, String>{};
  bool _loaded = false;

  static const _kTheme = 'theme_mode'; // system | light | dark
  static const _kWallpaper = 'chat_wallpaper'; // argb int as string
  static const _kReadReceipts = 'read_receipts';
  static const _kLastSeen = 'last_seen_privacy'; // everyone|contacts|nobody
  static const _kProfilePhoto = 'profile_photo_privacy';
  static const _kGroups = 'groups_privacy';
  static const _kSecurityNotifs = 'security_notifications';
  static const _kNotifyMessages = 'notify_messages';
  static const _kSounds = 'sounds_vibration';
  static const _kWifiOnly = 'wifi_only_sync';
  static const _kAutoPhotos = 'auto_download_photos';
  static const _kAutoVideos = 'auto_download_videos';
  static const _kAutoDocs = 'auto_download_docs';
  static const _kAppLock = 'app_lock_enabled';
  static const _kBlocked = 'blocked_peers'; // json map uid→{name,handle}

  /// Load all rows once — call from main() before runApp.
  Future<void> load() async {
    if (_loaded) return;
    try {
      final db = await ChatDatabase.instance.db;
      final rows = await db.query('settings');
      for (final r in rows) {
        _cache[r['key'] as String] = r['value'] as String? ?? '';
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> _set(String key, String value) async {
    _cache[key] = value;
    notifyListeners();
    try {
      final db = await ChatDatabase.instance.db;
      await db.insert('settings', {
        'key': key,
        'value': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  String? _get(String key) => _cache[key];
  bool _bool(String key, {bool fallback = true}) =>
      _get(key) == null ? fallback : _get(key) == '1';

  // -- Appearance ----------------------------------------------------

  /// 'system' | 'light' | 'dark'
  String get themeMode => _get(_kTheme) ?? 'system';
  Future<void> setThemeMode(String v) => _set(_kTheme, v);

  /// Chat wallpaper as an argb int; null = default canvas.
  int? get wallpaperColor {
    final v = _get(_kWallpaper);
    return v == null ? null : int.tryParse(v);
  }

  Future<void> setWallpaperColor(int? argb) =>
      _set(_kWallpaper, argb?.toString() ?? '');

  // -- Privacy --------------------------------------------------------

  bool get readReceipts => _bool(_kReadReceipts);
  Future<void> setReadReceipts(bool v) => _set(_kReadReceipts, v ? '1' : '0');

  /// 'everyone' | 'contacts' | 'nobody'
  String get lastSeenPrivacy => _get(_kLastSeen) ?? 'contacts';
  Future<void> setLastSeenPrivacy(String v) => _set(_kLastSeen, v);

  String get profilePhotoPrivacy => _get(_kProfilePhoto) ?? 'contacts';
  Future<void> setProfilePhotoPrivacy(String v) => _set(_kProfilePhoto, v);

  String get groupsPrivacy => _get(_kGroups) ?? 'contacts';
  Future<void> setGroupsPrivacy(String v) => _set(_kGroups, v);

  bool get securityNotifications => _bool(_kSecurityNotifs);
  Future<void> setSecurityNotifications(bool v) =>
      _set(_kSecurityNotifs, v ? '1' : '0');

  // -- Notifications / data -------------------------------------------

  bool get notifyMessages => _bool(_kNotifyMessages);
  Future<void> setNotifyMessages(bool v) =>
      _set(_kNotifyMessages, v ? '1' : '0');

  bool get soundsVibration => _bool(_kSounds);
  Future<void> setSoundsVibration(bool v) => _set(_kSounds, v ? '1' : '0');

  bool get wifiOnlySync => _bool(_kWifiOnly);
  Future<void> setWifiOnlySync(bool v) => _set(_kWifiOnly, v ? '1' : '0');

  bool get autoDownloadPhotos => _bool(_kAutoPhotos);
  Future<void> setAutoDownloadPhotos(bool v) =>
      _set(_kAutoPhotos, v ? '1' : '0');

  bool get autoDownloadVideos => _bool(_kAutoVideos);
  Future<void> setAutoDownloadVideos(bool v) =>
      _set(_kAutoVideos, v ? '1' : '0');

  bool get autoDownloadDocs => _bool(_kAutoDocs);
  Future<void> setAutoDownloadDocs(bool v) => _set(_kAutoDocs, v ? '1' : '0');

  /// Whether auto-download is on for a media kind folder name.
  bool autoDownloadFor(String kind) => switch (kind) {
    'images' => autoDownloadPhotos,
    'videos' => autoDownloadVideos,
    _ => autoDownloadDocs,
  };

  // -- App lock ---------------------------------------------------------

  bool get appLockEnabled => _get(_kAppLock) == '1';
  Future<void> setAppLockEnabled(bool v) => _set(_kAppLock, v ? '1' : '0');

  // -- Blocked peers ----------------------------------------------------

  /// uid → {'name':…, 'handle':…}
  Map<String, Map<String, String>> get blockedPeers {
    final raw = _get(_kBlocked);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return j.map((k, v) => MapEntry(k, Map<String, String>.from(v as Map)));
    } catch (_) {
      return const {};
    }
  }

  bool isBlocked(String uid) => blockedPeers.containsKey(uid);

  Future<void> blockPeer(
    String uid, {
    String name = '',
    String handle = '',
  }) async {
    final m = Map<String, Map<String, String>>.from(blockedPeers);
    m[uid] = {'name': name, 'handle': handle};
    await _set(_kBlocked, jsonEncode(m));
  }

  Future<void> unblockPeer(String uid) async {
    final m = Map<String, Map<String, String>>.from(blockedPeers);
    m.remove(uid);
    await _set(_kBlocked, jsonEncode(m));
  }
}
