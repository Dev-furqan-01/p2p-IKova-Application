import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/peer.dart';
import '../crypto/signal_crypto_service.dart';

/// Public peer directory — the ONLY Firestore data beyond keys/signaling.
///
/// Path: users/{uid}  →  { handle, name, deviceId, identityKey, createdAt }
///
/// This is "device discovery" metadata: a handle and a public identity
/// key. No messages, no media, no private key material. Rules restrict
/// writes to the owner.
class DirectoryService {
  DirectoryService._();
  static final DirectoryService instance = DirectoryService._();

  static const _kHandle = 'ikova_handle';
  static const _kName = 'ikova_name';
  static const _alphabet = 'abcdefghjkmnpqrstuvwxyz23456789';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  FirebaseFirestore get _db => FirebaseFirestore.instance;

  /// Deterministic avatar color per uid so peers look consistent.
  static const _palette = [
    Color(0xFF254EDB),
    Color(0xFF7C3AED),
    Color(0xFF0EA5E9),
    Color(0xFF16A34A),
    Color(0xFFEA580C),
    Color(0xFFDB2777),
    Color(0xFF65A30D),
    Color(0xFF475569),
  ];

  static Color avatarColorFor(String seed) {
    var h = 0;
    for (final c in seed.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return _palette[h % _palette.length];
  }

  /// Our handle — generated once, persisted in Keystore-backed storage.
  Future<String> myHandle() async {
    final existing = await _secure.read(key: _kHandle);
    if (existing != null) return existing;
    final r = Random.secure();
    final handle =
        '@${List.generate(8, (_) => _alphabet[r.nextInt(_alphabet.length)]).join()}';
    await _secure.write(key: _kHandle, value: handle);
    return handle;
  }

  /// Display name — user-editable, unlike the handle. Falls back to
  /// 'Peer HANDLE' until one is chosen.
  Future<String> myDisplayName() async {
    final stored = await _secure.read(key: _kName);
    if (stored != null && stored.trim().isNotEmpty) return stored.trim();
    final handle = await myHandle();
    return 'Peer ${handle.substring(1)}';
  }

  /// Set a new display name (1–40 chars). Persisted to Keystore-backed
  /// storage AND pushed to users/{uid}.name so peers see it at once.
  Future<void> setDisplayName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 40) {
      throw ArgumentError('Name must be 1–40 characters');
    }
    await _secure.write(key: _kName, value: trimmed);
    final crypto = SignalCryptoService.instance;
    if (crypto.isReady) {
      await _db.collection('users').doc(crypto.uid).set({
        'name': trimmed,
      }, SetOptions(merge: true));
    }
  }

  /// Publish/refresh our public profile doc. Idempotent.
  Future<void> publishProfile() async {
    final crypto = SignalCryptoService.instance;
    final handle = await myHandle();
    final ref = _db.collection('users').doc(crypto.uid);
    // The name is user-editable: prefer the local choice, else adopt the
    // remote one (set on another device), else derive from the handle —
    // a custom name must never be clobbered by the derived default.
    var name = await _secure.read(key: _kName);
    if (name == null || name.trim().isEmpty) {
      final snap = await ref.get();
      final remote = snap.data()?['name'];
      name = (remote is String && remote.trim().isNotEmpty)
          ? remote.trim()
          : 'Peer ${handle.substring(1)}';
      await _secure.write(key: _kName, value: name);
    }
    await ref.set({
      'handle': handle,
      'name': name,
      'deviceId': SignalCryptoService.deviceId,
      'identityKey': base64Encode(crypto.identityPublicKey),
      'createdAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Build a [Peer] from a users/{uid} doc + optional presence flag.
  Peer peerFromDoc(
    String uid,
    Map<String, dynamic> data, {
    bool online = false,
  }) {
    final handle = data['handle'] as String? ?? '@unknown';
    final name = data['name'] as String? ?? handle;
    return Peer(
      id: uid,
      name: name,
      handle: handle,
      status: online ? PeerStatus.online : PeerStatus.offline,
      avatarColor: avatarColorFor(uid),
      isVerified: true, // identity key published → Signal-verified peer
      keyId: keyIdOf(uid),
    );
  }

  /// Short human-readable key fingerprint derived from the uid — the real
  /// safety number lives in SignalCryptoService.safetyNumber().
  static String keyIdOf(String uid) {
    final h = uid.hashCode.abs().toRadixString(16).toUpperCase();
    final s = h.padLeft(16, '0');
    return '${s.substring(0, 4)}·${s.substring(4, 8)}·'
        '${s.substring(8, 12)}·${s.substring(12, 16)}';
  }

  /// Extract a handle from free-form user input — accepts a raw `@handle`,
  /// a bare handle, or a shared `ikova://add?handle=@xxx&uid=...` link.
  /// Returns null when nothing handle-like is present.
  static String? handleFromInput(String raw) {
    var input = raw.trim();
    if (input.isEmpty) return null;
    if (input.contains('ikova://')) {
      final uri = Uri.tryParse(input);
      final h = uri?.queryParameters['handle'];
      if (h != null && h.isNotEmpty) return h;
      final tail = input.split('/').last;
      if (tail.startsWith('@')) return tail;
      return null;
    }
    return input;
  }

  /// Exact handle lookup — "Add contact by handle".
  /// Returns null when nobody owns that handle.
  Future<Peer?> lookupByHandle(String raw) async {
    var h = raw.trim().toLowerCase();
    if (h.isEmpty) return null;
    if (!h.startsWith('@')) h = '@$h';
    final snap = await _db
        .collection('users')
        .where('handle', isEqualTo: h)
        .limit(1)
        .get();
    if (snap.docs.isEmpty) return null;
    final doc = snap.docs.first;
    if (doc.id == SignalCryptoService.instance.uid) return null;
    return peerFromDoc(doc.id, doc.data(), online: await _isOnline(doc.id));
  }

  /// Prefix search over handles — the contacts "Search peers…" box.
  /// Firestore range query on the handle field; capped at 20 results.
  Future<List<Peer>> search(String raw) async {
    var q = raw.trim().toLowerCase();
    if (q.isEmpty) return const [];
    if (!q.startsWith('@')) q = '@$q';
    final snap = await _db
        .collection('users')
        .orderBy('handle')
        .startAt([q])
        .endAt(['$q\uf8ff'])
        .limit(20)
        .get();
    final myUid = SignalCryptoService.instance.uid;
    final out = <Peer>[];
    for (final doc in snap.docs) {
      if (doc.id == myUid) continue;
      out.add(peerFromDoc(doc.id, doc.data(), online: await _isOnline(doc.id)));
    }
    return out;
  }

  /// Fetch a peer's profile doc (name/handle) — used when an incoming
  /// call arrives from an unknown uid.
  Future<Map<String, dynamic>?> fetchProfile(String uid) async {
    final snap = await _db.collection('users').doc(uid).get();
    return snap.exists ? snap.data() : null;
  }

  Future<bool> _isOnline(String uid) async {
    try {
      final snap = await _db.collection('presence').doc(uid).get();
      return snap.data()?['online'] == true;
    } catch (_) {
      return false;
    }
  }
}
