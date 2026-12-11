import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

/// Firestore transport for 1:1 text chat.
///
/// Path: chats/{chatId} — ONE document per conversation:
///   chatId    = the two member uids sorted and joined with '_'
///   doc       = {
///                 members: [uidA, uidB],
///                 messages: [ {id, sender, kind, body, cipherType,
///                              ts, status, readAt?}, ... ],
///                 typing: {uid: {active, at}},
///                 updatedAt
///               }
///
/// Contains ONLY Signal-ciphertext — never plaintext. Clients delete
/// nothing; history is local (SQLite) + this doc is the sync transport.
///
/// Appends use FieldValue.arrayUnion so sends are atomic and idempotent
/// (the element's client-generated `id` makes a replayed write a no-op).
/// Status updates go through a transaction that rewrites the `messages`
/// array from a fresh read, so concurrent appends can't be lost.
class ConversationService {
  ConversationService._();
  static final ConversationService instance = ConversationService._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  DocumentReference<Map<String, dynamic>> _chat(String chatId) =>
      _db.collection('chats').doc(chatId);

  /// Deterministic 1:1 chat id — order-independent.
  static String chatIdFor(String uidA, String uidB) {
    final ids = [uidA, uidB]..sort();
    return '${ids[0]}_${ids[1]}';
  }

  /// Create the chat doc if missing (membership is what rules check).
  /// Idempotent — safe before every send. Writes ONLY `members` on a
  /// fresh doc: touching `messages`/`typing` on an existing doc would
  /// hit the update rule's affectedKeys check, and `messages: []` under
  /// merge would WIPE history.
  Future<void> ensureChat(String peerUid, String myUid) async {
    final ref = _chat(chatIdFor(myUid, peerUid));
    try {
      final snap = await ref.get();
      if (snap.exists) return;
    } on FirebaseException {
      // Read denied almost always means the doc doesn't exist yet —
      // rules only allow reads by members, and a missing doc has no
      // members to match. Fall through and try the create.
    }
    await ref.set({
      'members': [myUid, peerUid],
    });
  }

  /// Append an E2E-encrypted text message to the chat's `messages`
  /// array. [msgId] is client-generated and stored as the element's
  /// `id` — arrayUnion dedupes byte-identical elements, so SDK-level
  /// write retries can't double-post.
  ///
  /// With persistence enabled this future completes on server ack;
  /// offline it stays pending until connectivity returns — the SDK
  /// queues the write, so messages are never lost.
  Future<void> sendText({
    required String peerUid,
    required String myUid,
    required String msgId,
    required String bodyB64,
    required int cipherType,
  }) async {
    final id = chatIdFor(myUid, peerUid);
    await ensureChat(peerUid, myUid);
    await _chat(id).set({
      'messages': FieldValue.arrayUnion([
        {
          'id': msgId,
          'sender': myUid,
          'kind': 'text',
          'body': bodyB64,
          'cipherType': cipherType,
          'ts': DateTime.now().millisecondsSinceEpoch,
          'status': 'sent',
        },
      ]),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    // Firestore docs cap at 1 MiB — trim oldest elements before we
    // hit it. Local SQLite keeps full history on both devices.
    unawaited(_compactIfLarge(id));
  }

  /// Estimate the serialized size of the messages array and, past
  /// [_compactThreshold], keep only the newest elements that fit under
  /// [_compactTarget]. Runs in a transaction so a concurrent append
  /// is retried rather than silently dropped.
  static const _compactThreshold = 700 * 1024;
  static const _compactTarget = 500 * 1024;

  Future<void> _compactIfLarge(String chatId) async {
    final ref = _chat(chatId);
    try {
      await _db.runTransaction((tx) async {
        final snap = await tx.get(ref);
        if (!snap.exists) return;
        final raw = snap.data()?['messages'];
        if (raw is! List || raw.isEmpty) return;
        if (jsonEncode(raw).length < _compactThreshold) return;
        // Walk newest→oldest, keeping elements until the target size.
        final kept = <dynamic>[];
        var size = 2; // '[]'
        for (var i = raw.length - 1; i >= 0; i--) {
          final enc = jsonEncode(raw[i]).length + 1;
          if (kept.isNotEmpty && size + enc > _compactTarget) break;
          kept.insert(0, raw[i]);
          size += enc;
        }
        if (kept.length == raw.length) return;
        tx.update(ref, {'messages': kept});
      });
    } catch (_) {}
  }

  /// Live stream of the whole chat doc — carries `members`, `messages`
  /// and `typing` in one snapshot. Every change (append, status flip,
  /// typing toggle) refires with the full array; clients diff by id.
  /// Only subscribe while the conversation is relevant.
  Stream<DocumentSnapshot<Map<String, dynamic>>> watchChatDoc(String chatId) =>
      _chat(chatId).snapshots();

  /// One-shot fetch of the chat doc (initial sync / fallback).
  Future<DocumentSnapshot<Map<String, dynamic>>> fetchChat(String chatId) =>
      _chat(chatId).get();

  /// Recipient-side status update for one message element. Runs in a
  /// transaction: reads the fresh array, patches the element, writes
  /// `messages` back — a concurrent append forces a retry instead of
  /// being overwritten.
  Future<void> setStatus(String chatId, String msgId, String status) async {
    final ref = _chat(chatId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final raw = snap.data()?['messages'];
      if (raw is! List) return;
      var changed = false;
      final msgs = raw.map((e) {
        if (e is Map && e['id'] == msgId) {
          changed = true;
          return <String, dynamic>{
            ...Map<String, dynamic>.from(e),
            'status': status,
            if (status == 'read')
              'readAt': DateTime.now().millisecondsSinceEpoch,
          };
        }
        return e;
      }).toList();
      if (changed) tx.update(ref, {'messages': msgs});
    });
  }

  /// Mark every incoming message from [peerUid] in this chat as read —
  /// one transaction, same rewrite-the-array pattern as [setStatus].
  Future<void> markAllRead(String chatId, String peerUid) async {
    final ref = _chat(chatId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final raw = snap.data()?['messages'];
      if (raw is! List) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      var changed = false;
      final msgs = raw.map((e) {
        if (e is Map && e['sender'] == peerUid && e['status'] != 'read') {
          changed = true;
          return <String, dynamic>{
            ...Map<String, dynamic>.from(e),
            'status': 'read',
            'readAt': now,
          };
        }
        return e;
      }).toList();
      if (changed) tx.update(ref, {'messages': msgs});
    });
  }

  /// Hide ONE message element for [uid] only — the ciphertext stays in
  /// Firestore for the other member ("delete for me"). Once BOTH members
  /// have hidden it, the element is physically removed from the array.
  /// Transactional, same read-patch-write pattern as [setStatus].
  Future<void> hideMessage(String chatId, String uid, String msgId) async {
    final ref = _chat(chatId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final data = snap.data()!;
      final raw = data['messages'];
      if (raw is! List) return;
      final members =
          (data['members'] as List?)?.whereType<String>().toSet() ?? {uid};
      var changed = false;
      final msgs = <dynamic>[];
      for (final e in raw) {
        if (e is Map && e['id'] == msgId) {
          final hidden =
              (e['hiddenFor'] as List?)?.whereType<String>().toSet() ??
              <String>{};
          if (hidden.contains(uid)) {
            msgs.add(e); // already hidden for me — keep as-is
            continue;
          }
          changed = true;
          hidden.add(uid);
          // Both members hid it → remove from Firestore entirely.
          if (members.every(hidden.contains)) continue;
          msgs.add(<String, dynamic>{
            ...Map<String, dynamic>.from(e),
            'hiddenFor': hidden.toList(),
          });
        } else {
          msgs.add(e);
        }
      }
      if (changed) tx.update(ref, {'messages': msgs});
    });
  }

  /// Hide EVERY message for [uid] ("delete chat" for this user only).
  /// When the last visible element becomes hidden for BOTH members the
  /// whole chat doc is deleted — that's the "both deleted → Firestore
  /// delete" case.
  Future<void> hideAllForMe(String chatId, String uid, String peerUid) async {
    final ref = _chat(chatId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final data = snap.data()!;
      final raw = data['messages'];
      final members =
          (data['members'] as List?)?.whereType<String>().toList() ??
          [uid, peerUid];
      if (raw is! List || raw.isEmpty) {
        // Nothing left to hide — if the doc is already empty for both
        // sides, remove it entirely.
        tx.delete(ref);
        return;
      }
      var allHiddenBoth = true;
      final msgs = raw.map((e) {
        if (e is! Map) return e;
        final m = Map<String, dynamic>.from(e);
        final hidden =
            (m['hiddenFor'] as List?)?.whereType<String>().toSet() ??
            <String>{};
        hidden.add(uid);
        m['hiddenFor'] = hidden.toList();
        for (final mem in members) {
          if (!hidden.contains(mem)) allHiddenBoth = false;
        }
        return m;
      }).toList();
      if (allHiddenBoth) {
        tx.delete(ref);
      } else {
        tx.update(ref, {'messages': msgs});
      }
    });
  }

  /// Typing flag on the chat doc — {uid: {active, at}} so watchers can
  /// expire stale flags (a killed app can't send "stopped typing").
  /// Rules allow members to update only `typing`/`updatedAt`/`messages`.
  Future<void> setTyping(String chatId, String uid, bool typing) async {
    await _chat(chatId).set({
      'typing': {
        uid: {'active': typing, 'at': FieldValue.serverTimestamp()},
      },
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }
}
