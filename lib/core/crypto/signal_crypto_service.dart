import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal/libsignal.dart';

import 'sqlite_session_store.dart';

/// Application-layer E2EE using the real Signal Protocol (X3DH + Double
/// Ratchet) via the official `libsignal` package. No custom crypto anywhere.
///
/// What lives where:
///   - Identity key pair, signed prekey, Kyber prekey private halves →
///     flutter_secure_storage (Android Keystore / iOS Keychain backed).
///   - Session records → SQLite `signal_sessions` (SqliteSessionStore) so
///     the Double Ratchet survives restarts — an in-memory store rolls
///     every session back on cold start and inbound messages then fail
///     with sessionNotFound permanently.
///   - PUBLIC key material → Firestore `users/{uid}/keys/{deviceId}` via
///     KeyDirectoryService. Private keys never leave the device.
///
/// Addressing: two lanes per peer, both published under our uid —
///   deviceId 1 → WebRTC P2P transport (media chunks, legacy envelopes)
///   deviceId 2 → Firestore transport (text messages)
/// Separate ProtocolAddresses = separate Double-Ratchet sessions, which
/// is REQUIRED: Signal messages must arrive in send order, and the two
/// transports cannot guarantee cross-transport ordering.
class SignalCryptoService {
  SignalCryptoService._();
  static final SignalCryptoService instance = SignalCryptoService._();

  /// P2P lane — WebRTC DataChannel envelopes.
  static const int deviceIdP2p = 1;

  /// Firestore lane — chat message docs.
  static const int deviceIdFirestore = 2;

  /// @deprecated use deviceIdP2p / deviceIdFirestore.
  static const int deviceId = deviceIdP2p;

  static const _kIdentity = 'ikova_ls_identity';
  static const _kRegId = 'ikova_ls_regid';
  static const _kSignedPreKey = 'ikova_ls_signed_prekey';
  static const _kKyberPreKey = 'ikova_ls_kyber_prekey';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();

  late IdentityKeyPair _identity;
  late int _registrationId;
  late SignedPreKeyRecord _signedPreKey;
  late KyberPreKeyRecord _kyberPreKey;

  late final SessionStore _sessionStore = SqliteSessionStore();
  late final IdentityKeyStore _identityStore;
  late final PreKeyStore _preKeyStore = InMemoryPreKeyStore();
  late final SignedPreKeyStore _signedPreKeyStore = InMemorySignedPreKeyStore();
  late final KyberPreKeyStore _kyberPreKeyStore = InMemoryKyberPreKeyStore();

  String _uid = '';
  bool _ready = false;

  bool get isReady => _ready;
  String get uid => _uid;
  ProtocolAddress get myAddress =>
      ProtocolAddress(name: _uid, deviceId: deviceId);

  /// Call once after Firebase Auth signs in.
  Future<void> init(String uid) async {
    if (_ready && _uid == uid) return;
    _uid = uid;
    await LibSignal.init();

    // --- identity -------------------------------------------------------
    final identityBytes = await _secure.read(key: _kIdentity);
    if (identityBytes != null) {
      _identity = IdentityKeyPair.deserialize(
        bytes: base64Decode(identityBytes),
      );
    } else {
      _identity = IdentityKeyPair.generate();
      await _secure.write(
        key: _kIdentity,
        value: base64Encode(_identity.serialize()),
      );
    }

    // --- registration id --------------------------------------------------
    final regIdStr = await _secure.read(key: _kRegId);
    _registrationId = regIdStr != null
        ? int.parse(regIdStr)
        : Random.secure().nextInt(0x4000) + 1;
    if (regIdStr == null) {
      await _secure.write(key: _kRegId, value: '$_registrationId');
    }

    // --- signed prekey (X25519, signed by identity key) ------------------
    final spkBytes = await _secure.read(key: _kSignedPreKey);
    if (spkBytes != null) {
      _signedPreKey = SignedPreKeyRecord.deserialize(
        bytes: base64Decode(spkBytes),
      );
    } else {
      final priv = PrivateKey.generate();
      final pub = priv.getPublicKey();
      final signature = _identity.sign(message: pub.serialize().toList());
      _signedPreKey = SignedPreKeyRecord(
        id: 1,
        timestamp: BigInt.from(DateTime.now().millisecondsSinceEpoch ~/ 1000),
        publicKey: pub,
        privateKey: priv,
        signature: signature.toList(),
      );
      await _secure.write(
        key: _kSignedPreKey,
        value: base64Encode(_signedPreKey.serialize()),
      );
    }

    // --- Kyber prekey (post-quantum, REQUIRED by libsignal 9 / PQXDH) ----
    final kyberBytes = await _secure.read(key: _kKyberPreKey);
    if (kyberBytes != null) {
      _kyberPreKey = KyberPreKeyRecord.deserialize(
        bytes: base64Decode(kyberBytes),
      );
    } else {
      final kp = KyberKeyPair.generate();
      final signature = _identity.sign(
        message: kp.getPublicKey().serialize().toList(),
      );
      _kyberPreKey = KyberPreKeyRecord.create(
        id: 1,
        timestamp: BigInt.from(DateTime.now().millisecondsSinceEpoch ~/ 1000),
        keyPair: kp,
        signature: signature.toList(),
      );
      await _secure.write(
        key: _kKyberPreKey,
        value: base64Encode(_kyberPreKey.serialize()),
      );
    }

    // --- stores ----------------------------------------------------------
    _identityStore = InMemoryIdentityKeyStore(_identity, _registrationId);
    await _signedPreKeyStore.storeSignedPreKey(
      _signedPreKey.id(),
      _signedPreKey,
    );
    await _kyberPreKeyStore.storeKyberPreKey(_kyberPreKey.id(), _kyberPreKey);

    _ready = true;
  }

  // ------------------------------------------------------------------
  // Public key material — safe to upload to Firestore.
  // ------------------------------------------------------------------

  /// JSON-safe public bundle for `users/{uid}/keys/{deviceId}`.
  /// Contains ONLY public keys + signatures. No private material.
  /// [deviceId] is the lane this bundle will be fetched for — the same
  /// key material backs both lanes; only the address differs.
  Map<String, dynamic> publicBundle({int deviceId = deviceIdP2p}) => {
    'identityKey': base64Encode(_identity.publicKey),
    'registrationId': _registrationId,
    'deviceId': deviceId,
    'signedPreKey': {
      'id': _signedPreKey.id(),
      'publicKey': base64Encode(_signedPreKey.publicKey()),
      'signature': base64Encode(_signedPreKey.signature()),
    },
    'kyberPreKey': {
      'id': _kyberPreKey.id(),
      'publicKey': base64Encode(_kyberPreKey.getPublicKey().serialize()),
      'signature': base64Encode(_kyberPreKey.signature()),
    },
    'createdAt': DateTime.now().toUtc().toIso8601String(),
  };

  /// Our identity public key (raw bytes) — used for safety numbers.
  Uint8List get identityPublicKey => _identity.publicKey;

  // ------------------------------------------------------------------
  // Session establishment (X3DH) + encrypt / decrypt (Double Ratchet)
  // ------------------------------------------------------------------

  /// Per-address serialization tails. libsignal requires the whole
  /// load → ratchet → store cycle for one address to be serialized;
  /// concurrent encrypts on the same peer rewind/corrupt the ratchet
  /// (sessionNotFound, undecryptable messages). Typing indicators,
  /// receipts and text all encrypt concurrently, so we serialize here.
  final _tails = <String, Future<void>>{};

  Future<T> _serialized<T>(ProtocolAddress addr, Future<T> Function() op) {
    final key = '${addr.name()}:${addr.deviceId()}';
    final prev = _tails[key] ?? Future<void>.value();
    final run = prev.then((_) => op());
    _tails[key] = run.then<void>((_) {}, onError: (Object e, StackTrace s) {});
    return run;
  }

  /// Establish a Signal session with [remote] using their PUBLIC bundle.
  /// Safe to call repeatedly — no-ops if a session already exists.
  Future<void> ensureSession(
    ProtocolAddress remote,
    PreKeyBundle bundle,
  ) async {
    _requireReady();
    await _serialized(remote, () async {
      if (await _sessionStore.containsSession(remote)) return;
      final builder = SessionBuilder(
        localAddress: myAddress,
        sessionStore: _sessionStore,
        identityKeyStore: _identityStore,
      );
      await builder.processPreKeyBundle(remote, bundle);
    });
  }

  /// Drop the session for [remote] so the next send re-runs X3DH.
  /// Used to recover from sessionNotFound / ratchet desync.
  Future<void> resetSession(ProtocolAddress remote) async {
    _requireReady();
    await _serialized(remote, () => _sessionStore.deleteSession(remote));
  }

  /// Returns true if a live session exists for [remote].
  Future<bool> hasSession(ProtocolAddress remote) async {
    _requireReady();
    return _sessionStore.containsSession(remote);
  }

  /// Encrypt [plaintext] for [remote]. Returns
  /// `(cipherType, ciphertextBytes)` — cipherType is the libsignal
  /// CiphertextMessageType.value to embed in the WireEnvelope.
  Future<({int cipherType, Uint8List ciphertext})> encrypt(
    ProtocolAddress remote,
    Uint8List plaintext,
  ) async {
    _requireReady();
    return _serialized(remote, () async {
      final ct = await _cipher().encrypt(remote, plaintext);
      return (cipherType: ct.type.value, ciphertext: ct.ciphertext);
    });
  }

  /// Decrypt [ciphertext] received from [remote].
  /// [cipherType] is the WireEnvelope.cipherType emitted by the sender.
  Future<Uint8List> decrypt(
    ProtocolAddress remote,
    int cipherType,
    Uint8List ciphertext,
  ) async {
    _requireReady();
    return _serialized(remote, () async {
      final ct = CiphertextMessage.fromRaw(
        messageType: cipherType,
        ciphertext: ciphertext,
      );
      return _cipher().decrypt(remote, ct);
    });
  }

  // ------------------------------------------------------------------
  // Safety number (fingerprint) — for out-of-band verification UI.
  // ------------------------------------------------------------------

  /// 60-digit safety number comparing our identity with [peerPublicKeyB64].
  String safetyNumber(String peerUid, String peerPublicKeyB64) {
    _requireReady();
    final fp = Fingerprint(
      iterations: 5200,
      version: 1,
      localIdentifier: utf8.encode(_uid),
      localPublicKey: _identity.publicKey,
      remoteIdentifier: utf8.encode(peerUid),
      remotePublicKey: base64Decode(peerPublicKeyB64),
    );
    return fp.displayString();
  }

  // ------------------------------------------------------------------

  SessionCipher _cipher() => SessionCipher(
    localAddress: myAddress,
    sessionStore: _sessionStore,
    identityKeyStore: _identityStore,
    preKeyStore: _preKeyStore,
    signedPreKeyStore: _signedPreKeyStore,
    kyberPreKeyStore: _kyberPreKeyStore,
  );

  void _requireReady() {
    if (!_ready) {
      throw StateError('SignalCryptoService.init() must be called first');
    }
  }

  /// SHA-256 helper used by media integrity checks.
  static String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();
}
