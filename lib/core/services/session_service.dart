import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../config/firebase_options.dart';
import '../crypto/signal_crypto_service.dart';
import '../services/chat_controller.dart';
import '../services/push_service.dart';
import '../webrtc/directory_service.dart';
import '../webrtc/key_directory_service.dart';
import '../webrtc/presence_service.dart';
import 'settings_store.dart';

/// App session bootstrap: Firebase init → anonymous auth → Signal identity
/// → publish public keys → go online.
///
/// Anonymous auth gives each install a uid. "Login with Peer ID" for
/// returning users is a later phase (custom-token auth); for now both
/// onboarding paths create/restore this device's identity.
class SessionService {
  SessionService._();
  static final SessionService instance = SessionService._();

  bool _firebaseReady = false;
  Object? _initError;

  /// The underlying Firebase init failure, if any — surfaced in UI errors.
  Object? get initError => _initError;

  /// Call once in main() before runApp. Safe to call when Firebase isn't
  /// configured — the UI still boots, but sign-in will fail with a clear
  /// error instead of a silent fake login.
  Future<void> initialize() async {
    if (_firebaseReady) return;
    try {
      // google-services.json auto-initializes a native FirebaseApp via
      // FirebaseInitProvider before Dart runs — initializeApp then
      // throws duplicate-app. Treat that as success.
      if (Firebase.apps.isEmpty) {
        try {
          await Firebase.initializeApp(
            options: DefaultFirebaseOptions.currentPlatform,
          );
        } on FirebaseException catch (e) {
          if (e.code != 'duplicate-app') rethrow;
        }
      }
      _firebaseReady = true;
      // Firestore offline persistence — messages queue locally and sync
      // when connectivity returns (explicit; it's the mobile default).
      FirebaseFirestore.instance.settings = const Settings(
        persistenceEnabled: true,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      );
      // App Check — debug provider in dev builds; release builds need
      // Play Integrity (Android) / App Attest (iOS) configured in the
      // Firebase console. Failure must not block the app.
      try {
        await FirebaseAppCheck.instance.activate(
          providerAndroid: kDebugMode
              ? const AndroidDebugProvider()
              : const AndroidPlayIntegrityProvider(),
          providerApple: kDebugMode
              ? const AppleDebugProvider()
              : const AppleAppAttestProvider(),
        );
      } catch (e) {
        debugPrint('App Check activation failed: $e');
      }
    } catch (e) {
      _initError = e;
      rethrow;
    }
  }

  bool get isSignedIn =>
      Firebase.apps.isNotEmpty && FirebaseAuth.instance.currentUser != null;
  String? get uid => Firebase.apps.isNotEmpty
      ? FirebaseAuth.instance.currentUser?.uid
      : null;

  /// Full onboarding. Returns the uid on success.
  /// Throws [FirebaseException]/[StateError] with a user-presentable reason.
  Future<String> registerOrLogin() async {
    if (!_firebaseReady) {
      final cause = _initError?.toString() ?? 'unknown';
      throw StateError('Firebase is not initialized: $cause');
    }

    // 1. Anonymous sign-in → stable uid for this install.
    final cred = await FirebaseAuth.instance.signInAnonymously();
    final uid = cred.user?.uid;
    if (uid == null) throw StateError('Anonymous sign-in returned no uid');

    // 2–6. Identity + services (shared with the resume path).
    await _startServices(uid);
    return uid;
  }

  /// Steps 2–6 of onboarding: Signal identity, public keys, presence,
  /// chat controller, push. Shared by first-run register and resume.
  Future<void> _startServices(String uid) async {
    // Signal identity: load or generate X25519+Kyber keys (Keystore).
    await SignalCryptoService.instance.init(uid);

    // Publish PUBLIC key bundle so peers can run X3DH with us.
    await KeyDirectoryService.instance.publishOwnKeys();

    // Publish the public directory profile (handle + name) so peers
    // can find us. Contains no private material.
    await DirectoryService.instance.publishProfile();

    // Appear online + start heartbeat — unless the user chose
    // "Last Seen & Online → Nobody" in Privacy settings.
    await PresenceService.instance.goOnline(uid);
    if (SettingsStore.instance.lastSeenPrivacy == 'nobody') {
      unawaited(PresenceService.instance.setHidden(uid, true));
    }

    // Start listening for incoming P2P calls + Firestore messages.
    await ChatController.instance.start(uid);

    // Register the FCM token for push wakes (no-op until a sender
    // Cloud Function is deployed).
    unawaited(PushService.instance.start(uid));
  }

  /// Cold-start resume for returning installs: anonymous auth and the
  /// Signal identity persist across restarts, so verification only
  /// happens once — afterwards we re-run just the service startup.
  Future<void> resumeSession() async {
    if (!_firebaseReady) return;
    final uid = this.uid;
    if (uid == null) return;
    await _startServices(uid);
  }

  Future<void> signOut() async {
    final u = uid;
    await ChatController.instance.stop();
    if (u != null) await PresenceService.instance.goOffline(u);
    await FirebaseAuth.instance.signOut();
  }
}
