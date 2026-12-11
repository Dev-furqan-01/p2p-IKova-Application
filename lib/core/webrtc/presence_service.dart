import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

/// Online/offline presence.
///
/// Primary: Firebase Realtime Database `presence/{uid}` — server-managed
/// via onDisconnect, so a killed app flips offline instantly with zero
/// heartbeat writes. Used only when the project has RTDB configured
/// (databaseURL present in FirebaseOptions).
///
/// Fallback: Firestore `presence/{uid}` { online, lastSeen } with a 30 s
/// heartbeat — works everywhere, slightly staler (~75 s detection).
class PresenceService {
  PresenceService._();
  static final PresenceService instance = PresenceService._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  /// RTDB is only usable when the Firebase project has a database URL
  /// configured. Until `flutterfire configure` includes one, we run the
  /// Firestore fallback — both expose the same watchOnline contract.
  bool get _useRtdb {
    try {
      if (Firebase.apps.isEmpty) return false;
      final url = Firebase.app().options.databaseURL;
      return url != null && url.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Timer? _heartbeat;
  DatabaseReference? _rtdbRef;

  /// When true ("Last Seen & Online → Nobody") we publish offline and
  /// the heartbeat stays silent — peers see us as offline.
  bool _hidden = false;

  /// Go invisible/visible. [hidden]=true writes online:false and stops
  /// the heartbeat; false re-publishes via [goOnline].
  Future<void> setHidden(String uid, bool hidden) async {
    _hidden = hidden;
    if (hidden) {
      _heartbeat?.cancel();
      _heartbeat = null;
      await _publishOffline(uid);
    } else {
      await goOnline(uid);
    }
  }

  Future<void> _publishOffline(String uid) async {
    try {
      if (_rtdbRef != null) {
        await _rtdbRef!.update({'online': false});
      } else {
        await _db.collection('presence').doc(uid).set({
          'online': false,
          'lastSeen': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    } catch (_) {}
  }

  Future<void> goOnline(String uid) async {
    if (_hidden) {
      await _publishOffline(uid);
      return;
    }
    if (_useRtdb) {
      await _goOnlineRtdb(uid);
      return;
    }
    await _goOnlineFirestore(uid);
  }

  Future<void> _goOnlineRtdb(String uid) async {
    _heartbeat?.cancel();
    _heartbeat = null;
    try {
      final ref = FirebaseDatabase.instance.ref('presence/$uid');
      _rtdbRef = ref;
      // Server flips us offline the moment the socket drops — even on
      // swipe-kill, which the Firestore heartbeat can't detect.
      await ref.onDisconnect().update({'online': false});
      await ref.set({'online': true, 'lastSeen': ServerValue.timestamp});
    } catch (_) {
      // RTDB misconfigured/unreachable → degrade to Firestore heartbeat.
      await _goOnlineFirestore(uid);
    }
  }

  Future<void> _goOnlineFirestore(String uid) async {
    await _db.collection('presence').doc(uid).set({
      'online': true,
      'lastSeen': FieldValue.serverTimestamp(),
    });
    // Heartbeat every 30 s; watchers treat >75 s stale as offline.
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_hidden) return; // privacy: stay offline
      _db.collection('presence').doc(uid).set({
        'online': true,
        'lastSeen': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    });
  }

  Future<void> goOffline(String uid) async {
    _heartbeat?.cancel();
    _heartbeat = null;
    try {
      if (_rtdbRef != null) {
        await _rtdbRef!.update({'online': false});
        _rtdbRef = null;
        return;
      }
      await _db.collection('presence').doc(uid).set({
        'online': false,
        'lastSeen': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Stream a peer's online flag.
  ///
  /// RTDB: `online` is flipped by the server on disconnect — always fresh.
  /// Firestore fallback: online:true is only trusted while lastSeen is
  /// <75 s old (heartbeat is 30 s) so killed apps don't look online.
  Stream<bool> watchOnline(String uid) {
    if (_useRtdb) {
      try {
        return FirebaseDatabase.instance
            .ref('presence/$uid/online')
            .onValue
            .map((e) => e.snapshot.value == true);
      } catch (_) {
        // fall through to Firestore
      }
    }
    return _db.collection('presence').doc(uid).snapshots().map((s) {
      final d = s.data();
      if (d == null || d['online'] != true) return false;
      final ls = d['lastSeen'];
      if (ls is Timestamp) {
        return DateTime.now().difference(ls.toDate()) <
            const Duration(seconds: 75);
      }
      return true; // server timestamp still pending → just came online
    });
  }
}
