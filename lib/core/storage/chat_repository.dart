import 'dart:async';

import 'package:sqflite/sqflite.dart';

import 'chat_database.dart';

/// All SQLite access for chats. Every mutation emits on [changes] so
/// screens can refresh without polling.
class ChatRepository {
  ChatRepository._();
  static final ChatRepository instance = ChatRepository._();

  final _changes = StreamController<void>.broadcast();

  /// Emits after any conversation/message/outbox mutation.
  Stream<void> get changes => _changes.stream;

  void _emit() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<Database> get _db => ChatDatabase.instance.db;

  // ------------------------------------------------------------------
  // Conversations
  // ------------------------------------------------------------------

  Future<void> upsertConversation({
    required String peerUid,
    required String peerName,
    String? peerHandle,
    String? preview,
    int? lastMsgAt,
    int unreadDelta = 0,
  }) async {
    final db = await _db;
    final existing = await db.query(
      'conversations',
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
    );
    if (existing.isEmpty) {
      await db.insert('conversations', {
        'peer_uid': peerUid,
        'peer_name': peerName,
        'peer_handle': peerHandle,
        'last_msg_at': lastMsgAt ?? DateTime.now().millisecondsSinceEpoch,
        'last_preview': preview,
        'unread': unreadDelta,
      });
    } else {
      await db.rawUpdate(
        '''
        UPDATE conversations SET
          peer_name = ?,
          peer_handle = COALESCE(?, peer_handle),
          last_msg_at = ?,
          last_preview = ?,
          unread = unread + ?
        WHERE peer_uid = ?
      ''',
        [
          peerName,
          peerHandle,
          lastMsgAt ?? DateTime.now().millisecondsSinceEpoch,
          preview,
          unreadDelta,
          peerUid,
        ],
      );
    }
    _emit();
  }

  Future<List<Map<String, dynamic>>> conversations() async {
    final db = await _db;
    return db.query('conversations', orderBy: 'last_msg_at DESC');
  }

  /// Refresh stored peer display info after an upstream profile change
  /// (rename). Unlike upsertConversation this touches ONLY peer_name /
  /// peer_handle — last_msg_at, preview and unread stay untouched.
  Future<void> updatePeerInfo(
    String peerUid,
    String name,
    String? handle,
  ) async {
    final db = await _db;
    await db.update(
      'conversations',
      {
        'peer_name': name,
        'peer_handle': ?handle,
      },
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
    );
    _emit();
  }

  Future<void> markRead(String peerUid) async {
    final db = await _db;
    await db.update(
      'conversations',
      {'unread': 0},
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
    );
    _emit();
  }

  /// Update mute/archive/pin flags on a conversation row.
  Future<void> setConvFlag(
    String peerUid, {
    bool? muted,
    bool? archived,
    bool? pinned,
  }) async {
    final db = await _db;
    await db.update(
      'conversations',
      {
        if (muted != null) 'muted': muted ? 1 : 0,
        if (archived != null) 'archived': archived ? 1 : 0,
        if (pinned != null) 'pinned': pinned ? 1 : 0,
      },
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
    );
    _emit();
  }

  /// Single conversation row (for flag reads) — null if unknown.
  Future<Map<String, dynamic>?> conversationRow(String peerUid) async {
    final db = await _db;
    final rows = await db.query(
      'conversations',
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  // ------------------------------------------------------------------
  // Messages
  // ------------------------------------------------------------------

  Future<void> insertMessage(Map<String, Object?> m) async {
    final db = await _db;
    await db.insert(
      'messages',
      m,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _emit();
  }

  Future<List<Map<String, dynamic>>> messagesFor(String peerUid) async {
    final db = await _db;
    return db.query(
      'messages',
      where: 'conv_peer_uid = ?',
      whereArgs: [peerUid],
      orderBy: 'created_at ASC, rowid ASC',
    );
  }

  /// True if a message row with this id already exists — used to avoid
  /// double-counting unread when Firestore history is re-synced.
  Future<bool> messageExists(String id) async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      columns: ['id'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Single message row by id — null when missing. Used by delete flows
  /// that need direction/status before removing the row.
  Future<Map<String, dynamic>?> messageById(String id) async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> updateMessageStatus(String id, String status) async {
    final db = await _db;
    await db.update(
      'messages',
      {'status': status},
      where: 'id = ?',
      whereArgs: [id],
    );
    _emit();
  }

  /// Delete one message row by id (local "delete for me").
  Future<void> deleteMessage(String id) async {
    final db = await _db;
    await db.delete('messages', where: 'id = ?', whereArgs: [id]);
    _emit();
  }

  /// Wipe all local rows for a conversation — messages AND the
  /// conversation entry itself ("delete chat" for this user only).
  Future<void> deleteConversation(String peerUid) async {
    final db = await _db;
    await db.delete(
      'messages',
      where: 'conv_peer_uid = ?',
      whereArgs: [peerUid],
    );
    await db.delete(
      'conversations',
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
    );
    _emit();
  }

  /// Delete-contact wipe: everything [deleteConversation] does PLUS
  /// queued outbox envelopes and media transfer rows for the peer.
  /// Used when the user removes a contact entirely (vs "delete chat",
  /// which keeps queued sends and transfer manifests).
  Future<void> deletePeerData(String peerUid) async {
    final db = await _db;
    await db.delete(
      'messages',
      where: 'conv_peer_uid = ?',
      whereArgs: [peerUid],
    );
    await db.delete(
      'conversations',
      where: 'peer_uid = ?',
      whereArgs: [peerUid],
    );
    await db.delete(
      'pending_outbox',
      where: 'conv_peer_uid = ?',
      whereArgs: [peerUid],
    );
    await db.delete(
      'media_transfers',
      where: 'conv_peer_uid = ?',
      whereArgs: [peerUid],
    );
    _emit();
  }

  /// Per-conversation media footprint: peer_uid → total bytes of media
  /// attachments (received + sent). Used by Storage Management.
  Future<Map<String, int>> mediaUsageByPeer() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT conv_peer_uid AS uid, COALESCE(SUM(media_size),0) AS bytes
      FROM messages
      WHERE media_path IS NOT NULL
      GROUP BY conv_peer_uid
    ''');
    return {
      for (final r in rows) r['uid'] as String: (r['bytes'] as int?) ?? 0,
    };
  }

  /// Media messages over [minBytes] — for the "Large files" review.
  Future<List<Map<String, dynamic>>> largeMedia({
    int minBytes = 5 * 1024 * 1024,
    int limit = 50,
  }) async {
    final db = await _db;
    return db.query(
      'messages',
      where: 'media_path IS NOT NULL AND media_size > ?',
      whereArgs: [minBytes],
      orderBy: 'media_size DESC',
      limit: limit,
    );
  }

  /// All media file paths still referenced by a message row — used to
  /// find orphaned files safe to delete when clearing cache.
  Future<Set<String>> referencedMediaPaths() async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      columns: ['media_path'],
      where: 'media_path IS NOT NULL',
    );
    return rows.map((r) => r['media_path'] as String).toSet();
  }

  /// media_path values for one peer — for per-chat storage cleanup.
  Future<List<String>> mediaPathsForPeer(String peerUid) async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      columns: ['media_path'],
      where: 'conv_peer_uid = ? AND media_path IS NOT NULL',
      whereArgs: [peerUid],
    );
    return rows.map((r) => r['media_path'] as String).toList();
  }

  /// Detach every media file from a peer's messages (files themselves
  /// are deleted by the caller). Message rows stay — they just lose
  /// their attachment, like WhatsApp's "clear media".
  Future<void> clearMediaForPeer(String peerUid) async {
    final db = await _db;
    await db.update(
      'messages',
      {'media_path': null},
      where: 'conv_peer_uid = ? AND media_path IS NOT NULL',
      whereArgs: [peerUid],
    );
    _emit();
  }

  /// Detach one message's media file; returns the path that was
  /// referenced (caller deletes the file). Null if no media attached.
  Future<String?> clearMediaForMessage(String id) async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      columns: ['media_path'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final path = rows.first['media_path'] as String?;
    if (path == null) return null;
    await db.update(
      'messages',
      {'media_path': null},
      where: 'id = ?',
      whereArgs: [id],
    );
    _emit();
    return path;
  }

  /// Latest incoming message not yet marked seen (for read receipts).
  Future<Map<String, dynamic>?> latestIncomingUnseen(String peerUid) async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      where: 'conv_peer_uid = ? AND direction = 0 AND status != ?',
      whereArgs: [peerUid, 'seen'],
      orderBy: 'created_at DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// Outgoing text rows stuck at 'pending' — sendText failed (offline,
  /// rules, crypto) and the plaintext is still in `body`, so the
  /// controller can re-encrypt and retry with the same msgId.
  Future<List<Map<String, dynamic>>> pendingOutgoingTexts(
    String peerUid,
  ) async {
    final db = await _db;
    return db.query(
      'messages',
      where: 'conv_peer_uid = ? AND direction = 1 AND type = \'text\' AND status = \'pending\'',
      whereArgs: [peerUid],
      orderBy: 'created_at ASC',
    );
  }

  // ------------------------------------------------------------------
  // Outbox — pending envelopes when the peer is offline
  // ------------------------------------------------------------------

  Future<void> enqueueOutbox({
    required String id,
    required String peerUid,
    required String envelopeJson,
  }) async {
    final db = await _db;
    await db.insert('pending_outbox', {
      'id': id,
      'conv_peer_uid': peerUid,
      'envelope_json': envelopeJson,
      'attempts': 0,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
    _emit();
  }

  /// Due outbox rows for [peerUid], oldest first — preserves send order.
  /// Rows with a future next_retry_at (unacked resend window / backoff)
  /// are skipped until they're due.
  Future<List<Map<String, dynamic>>> outboxFor(String peerUid) async {
    final db = await _db;
    final now = DateTime.now().millisecondsSinceEpoch;
    return db.query(
      'pending_outbox',
      where:
          'conv_peer_uid = ? AND (next_retry_at IS NULL OR next_retry_at <= ?)',
      whereArgs: [peerUid, now],
      orderBy: 'created_at ASC',
    );
  }

  /// Total outbox rows for [peerUid] regardless of next_retry_at —
  /// lets the controller keep a retry sweep alive while anything is
  /// queued (backoff rows aren't returned by [outboxFor]).
  Future<int> outboxCount(String peerUid) async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM pending_outbox WHERE conv_peer_uid = ?',
      [peerUid],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  /// Envelope was handed to the DataChannel — keep the row until the
  /// receiver's receipt arrives, but schedule a re-send window in case
  /// the ack itself was lost. Receiver dedupes by msgId, so a replay is
  /// harmless and re-triggers the ack.
  Future<void> markOutboxSent(String id) async {
    final db = await _db;
    await db.rawUpdate(
      'UPDATE pending_outbox SET attempts = attempts + 1, '
      'next_retry_at = ? WHERE id = ?',
      [DateTime.now().millisecondsSinceEpoch + 5 * 60 * 1000, id],
    );
  }

  /// Send attempt failed (channel down) — exponential backoff, capped
  /// at 5 minutes between retries.
  Future<void> markOutboxFailed(String id, int attempts) async {
    final db = await _db;
    final delayMs = (1 << attempts.clamp(0, 6)) * 5000;
    await db.rawUpdate(
      'UPDATE pending_outbox SET attempts = attempts + 1, '
      'next_retry_at = ? WHERE id = ?',
      [
        DateTime.now().millisecondsSinceEpoch +
            (delayMs > 300000 ? 300000 : delayMs),
        id,
      ],
    );
  }

  Future<void> removeOutbox(String id) async {
    final db = await _db;
    await db.delete('pending_outbox', where: 'id = ?', whereArgs: [id]);
  }

  // ------------------------------------------------------------------
  // Media transfers
  // ------------------------------------------------------------------

  Future<void> createTransfer(Map<String, Object?> t) async {
    final db = await _db;
    await db.insert(
      'media_transfers',
      t,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Single transfer row by id — used by the manual-download resend
  /// path (sender replays meta_json + chunks for 'media-req').
  Future<Map<String, dynamic>?> transferById(String id) async {
    final db = await _db;
    final rows = await db.query(
      'media_transfers',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> updateTransfer(String id, Map<String, Object?> fields) async {
    final db = await _db;
    await db.update(
      'media_transfers',
      fields,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  void dispose() => _changes.close();
}
