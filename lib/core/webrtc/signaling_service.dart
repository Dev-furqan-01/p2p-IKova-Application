import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Ephemeral WebRTC signaling over Firestore.
///
/// Path: signals/{sessionId}
///
/// A session doc holds ONLY connection metadata:
///   caller, callee, state, offer/answer SDP, ICE candidates[], createdAt.
/// It contains no messages and no key material beyond what SDP inherently
/// carries (fingerprints). Docs are deleted on connect or after ~60 s.
///
/// ICE candidates are BATCHED: each onIceCandidate used to be its own
/// Firestore write + snapshot refire on both peers. Now candidates buffer
/// per session+side and flush as ONE arrayUnion write every ~200 ms (and
/// immediately on ICE gathering-complete / session end).
class SignalingService {
  SignalingService._();
  static final SignalingService instance = SignalingService._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('signals');

  /// How often buffered ICE candidates are flushed to Firestore.
  static const _iceFlushInterval = Duration(milliseconds: 200);

  /// Max flush retries before dropping a batch — a permanently denied
  /// write (rules, deleted doc) must not retry forever.
  static const _maxFlushAttempts = 3;

  /// Buffered candidates: '$sessionId|$side' → candidate maps.
  final _iceBuffers = <String, List<Map<String, dynamic>>>{};
  final _iceFlushTimers = <String, Timer>{};
  final _iceFlushAttempts = <String, int>{};

  /// Sessions that have ended (connected / declined / closed). Late
  /// candidate writes must NOT recreate the deleted doc via set(merge).
  final _endedSessions = <String>{};
  final _endedOrder = <String>[];

  static const _maxEndedSessions = 200;

  bool _isEnded(String sessionId) => _endedSessions.contains(sessionId);

  void _markEnded(String sessionId) {
    if (_endedSessions.add(sessionId)) {
      _endedOrder.add(sessionId);
      if (_endedOrder.length > _maxEndedSessions) {
        _endedSessions.remove(_endedOrder.removeAt(0));
      }
    }
    // Drop anything still buffered for this session — the doc is gone
    // (or going), so pending candidates have nowhere valid to land.
    for (final key
        in _iceBuffers.keys
            .where((k) => k.startsWith('$sessionId|'))
            .toList()) {
      _iceBuffers.remove(key);
      _iceFlushAttempts.remove(key);
      _iceFlushTimers.remove(key)?.cancel();
    }
  }

  // ------------------------------------------------------------------
  // Session lifecycle
  // ------------------------------------------------------------------

  /// Create a session doc as the caller. Returns the session id.
  Future<String> createSession({
    required String callerUid,
    required String calleeUid,
  }) async {
    final ref = _col.doc();
    await ref.set({
      'caller': callerUid,
      'callee': calleeUid,
      'state': 'ringing',
      'createdAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Stream session docs where [uid] is the callee (incoming calls).
  /// NOTE: no state filter — the caller flips ringing→offered within
  /// milliseconds, so filtering by 'ringing' races and misses calls.
  /// Clients filter answered/ended docs themselves.
  Stream<QuerySnapshot<Map<String, dynamic>>> watchIncoming(String uid) =>
      _col.where('callee', isEqualTo: uid).snapshots();

  /// Stream a single session doc (both sides listen for offer/answer/ICE).
  Stream<DocumentSnapshot<Map<String, dynamic>>> watchSession(
    String sessionId,
  ) => _col.doc(sessionId).snapshots();

  Future<void> setOffer(String sessionId, String sdp) =>
      _col.doc(sessionId).set({
        'offer': {'type': 'offer', 'sdp': sdp},
        'state': 'offered',
      }, SetOptions(merge: true));

  Future<void> setAnswer(String sessionId, String sdp) =>
      _col.doc(sessionId).set({
        'answer': {'type': 'answer', 'sdp': sdp},
        'state': 'answered',
      }, SetOptions(merge: true));

  /// Buffer one ICE candidate for the next batch flush. Returns
  /// immediately — the actual Firestore write happens in
  /// [flushIceCandidates] (~200 ms cadence or on demand). Candidates for
  /// ended sessions are dropped silently (the doc is already deleted).
  Future<void> addIceCandidate(
    String sessionId,
    String from,
    Map<String, dynamic> candidate,
  ) async {
    if (_isEnded(sessionId)) return;
    final key = '$sessionId|$from';
    final buf = _iceBuffers.putIfAbsent(key, () => <Map<String, dynamic>>[]);
    // Dedupe inside the buffer — onIceCandidate can refire identical
    // candidates, and arrayUnion only dedupes at write time anyway.
    final sig =
        '${candidate['candidate']}|${candidate['sdpMid']}|'
        '${candidate['sdpMLineIndex']}';
    for (final c in buf) {
      if ('${c['candidate']}|${c['sdpMid']}|${c['sdpMLineIndex']}' == sig) {
        return;
      }
    }
    buf.add(candidate);
    _iceFlushTimers[key] ??= Timer(
      _iceFlushInterval,
      () => unawaited(flushIceCandidates(sessionId)),
    );
  }

  /// Flush all buffered candidates for [sessionId] (both sides) as one
  /// arrayUnion write per side. Called by the 200 ms timer, on ICE
  /// gathering-complete, and defensively before session teardown.
  Future<void> flushIceCandidates(String sessionId) async {
    if (_isEnded(sessionId)) {
      _markEnded(sessionId); // ensure buffers/timers are cleaned
      return;
    }
    final keys = _iceBuffers.keys
        .where((k) => k.startsWith('$sessionId|'))
        .toList();
    for (final key in keys) {
      final buf = _iceBuffers.remove(key);
      _iceFlushTimers.remove(key)?.cancel();
      _iceFlushAttempts.remove(key);
      if (buf == null || buf.isEmpty) continue;
      final from = key.substring(sessionId.length + 1);
      try {
        await _col.doc(sessionId).set({
          'ice_$from': FieldValue.arrayUnion(buf),
        }, SetOptions(merge: true));
      } catch (e) {
        debugPrint('ICE flush failed ($sessionId/$from): $e');
        // Permission-denied means the doc is gone (peer connected and
        // deleted it, or rules changed) — retrying can never succeed,
        // so drop the batch instead of churning denied writes.
        final permanent = e is FirebaseException &&
            e.code == 'permission-denied';
        // Requeue with a bounded retry — a transient failure shouldn't
        // silently drop candidates mid-handshake.
        final attempts = (_iceFlushAttempts[key] ?? 0) + 1;
        if (!permanent &&
            attempts < _maxFlushAttempts &&
            !_isEnded(sessionId)) {
          _iceFlushAttempts[key] = attempts;
          _iceBuffers[key] = [...buf, ...?_iceBuffers[key]];
          _iceFlushTimers[key] ??= Timer(
            _iceFlushInterval * attempts,
            () => unawaited(flushIceCandidates(sessionId)),
          );
        }
      }
    }
  }

  /// List ICE candidates added by [side] ('caller' | 'callee').
  List<Map<String, dynamic>> iceCandidatesOf(
    Map<String, dynamic> data,
    String side,
  ) =>
      (data['ice_$side'] as List?)
          ?.whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList() ??
      const [];

  Future<void> setState(String sessionId, String state) =>
      _col.doc(sessionId).set({'state': state}, SetOptions(merge: true));

  /// Delete the ephemeral doc — call on connect, decline, or timeout.
  /// Marks the session ended FIRST so in-flight candidate flushes and
  /// late onIceCandidate callbacks can't recreate the doc.
  Future<void> endSession(String sessionId) async {
    _markEnded(sessionId);
    try {
      await _col.doc(sessionId).delete();
    } catch (_) {
      // Doc may already be gone — that's fine.
    }
  }

  /// Delete signaling docs older than [maxAge] that involve [uid] —
  /// crashed/killed sessions would otherwise leave docs behind forever.
  /// Rules only let a participant delete, so we query both roles.
  Future<void> sweepStale(
    String uid, {
    Duration maxAge = const Duration(minutes: 2),
  }) async {
    try {
      final cutoff = DateTime.now().subtract(maxAge);
      for (final field in ['caller', 'callee']) {
        final snap = await _col.where(field, isEqualTo: uid).limit(50).get();
        WriteBatch? batch;
        var pending = 0;
        for (final doc in snap.docs) {
          final created = doc.data()['createdAt'];
          if (created is Timestamp && created.toDate().isBefore(cutoff)) {
            batch ??= _db.batch();
            batch.delete(doc.reference);
            pending++;
          }
        }
        if (pending > 0) await batch!.commit();
      }
    } catch (_) {}
  }
}
