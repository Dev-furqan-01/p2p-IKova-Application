import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:libsignal/libsignal.dart';

import '../crypto/signal_crypto_service.dart';

/// Firestore access to the PUBLIC key directory only.
///
/// Path: users/{uid}/keys/{deviceId}
/// Contains only public key material required for X3DH — identity public
/// key, signed prekey, Kyber (post-quantum) prekey, registration id.
/// Private keys are never uploaded.
class KeyDirectoryService {
  KeyDirectoryService._();
  static final KeyDirectoryService instance = KeyDirectoryService._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  /// Publish this device's public bundle for BOTH transport lanes
  /// (P2P deviceId 1 + Firestore deviceId 2). Idempotent — safe to
  /// re-run on every app start (prekey rotation lands here in phase 2).
  Future<void> publishOwnKeys() async {
    final crypto = SignalCryptoService.instance;
    final keys = _db.collection('users').doc(crypto.uid).collection('keys');
    for (final lane in [
      SignalCryptoService.deviceIdP2p,
      SignalCryptoService.deviceIdFirestore,
    ]) {
      await keys.doc('$lane').set(crypto.publicBundle(deviceId: lane));
    }
  }

  /// Fetch a peer's public bundle and build a libsignal [PreKeyBundle].
  /// [deviceId] selects the transport lane (1 = P2P, 2 = Firestore).
  /// Returns null if the peer has no published keys for that lane.
  Future<PreKeyBundle?> fetchBundle(
    String peerUid, {
    int deviceId = SignalCryptoService.deviceIdP2p,
  }) async {
    final snap = await _db
        .collection('users')
        .doc(peerUid)
        .collection('keys')
        .doc('$deviceId')
        .get();
    if (!snap.exists) return null;
    return bundleFromJson(snap.data()!);
  }

  /// Decode a Firestore key doc into a [PreKeyBundle].
  /// Throws [FormatException] on malformed data — never trust the wire.
  static PreKeyBundle bundleFromJson(Map<String, dynamic> j) {
    List<int> b64(String s) => base64Decode(s);
    final spk = j['signedPreKey'] as Map<String, dynamic>;
    final kyber = j['kyberPreKey'] as Map<String, dynamic>;
    return PreKeyBundle(
      registrationId: j['registrationId'] as int,
      deviceId: (j['deviceId'] as int?) ?? SignalCryptoService.deviceId,
      // X25519 one-time prekey is optional in PQXDH; we don't publish one.
      preKeyId: null,
      preKeyPublic: null,
      signedPreKeyId: spk['id'] as int,
      signedPreKeyPublic: b64(spk['publicKey'] as String),
      signedPreKeySignature: b64(spk['signature'] as String),
      identityKey: b64(j['identityKey'] as String),
      kyberPreKeyId: kyber['id'] as int,
      kyberPreKeyPublic: b64(kyber['publicKey'] as String),
      kyberPreKeySignature: b64(kyber['signature'] as String),
    );
  }
}
