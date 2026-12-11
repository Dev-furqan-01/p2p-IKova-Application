import 'dart:typed_data';

import 'package:libsignal/libsignal.dart';
import 'package:sqflite/sqflite.dart';

import '../storage/chat_database.dart';

/// SQLite-backed [SessionStore] — persists Double-Ratchet session records
/// across app restarts.
///
/// This matters: with an in-memory store every cold start rolls every
/// ratchet back, and inbound messages from peers whose sessions were
/// lost fail with sessionNotFound and are dropped permanently. Persisted
/// sessions keep the chain keys alive so history survives restarts.
///
/// Durability: writes go through sqflite on a WAL-mode database, so a
/// completed `storeSession`/`deleteSession` future means the record is
/// committed — satisfying the SessionStore contract closely enough for
/// this app's threat model (no backup/restore rollback protection).
class SqliteSessionStore implements SessionStore {
  SqliteSessionStore();

  static String _key(ProtocolAddress address) =>
      '${address.name()}:${address.deviceId()}';

  @override
  Future<SessionRecord?> loadSession(ProtocolAddress address) async {
    final db = await ChatDatabase.instance.db;
    final rows = await db.query(
      'signal_sessions',
      where: 'addr = ?',
      whereArgs: [_key(address)],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final blob = rows.first['record'];
    if (blob is! Uint8List) return null;
    try {
      return SessionRecord.deserialize(bytes: blob.toList());
    } catch (_) {
      // Corrupt record — treat as no session so X3DH re-establishes.
      return null;
    }
  }

  @override
  Future<void> storeSession(
    ProtocolAddress address,
    SessionRecord record,
  ) async {
    final db = await ChatDatabase.instance.db;
    await db.insert('signal_sessions', {
      'addr': _key(address),
      'record': record.serialize(),
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<bool> containsSession(ProtocolAddress address) async {
    final db = await ChatDatabase.instance.db;
    final rows = await db.query(
      'signal_sessions',
      columns: ['addr'],
      where: 'addr = ?',
      whereArgs: [_key(address)],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  @override
  Future<void> deleteSession(ProtocolAddress address) async {
    final db = await ChatDatabase.instance.db;
    await db.delete(
      'signal_sessions',
      where: 'addr = ?',
      whereArgs: [_key(address)],
    );
  }

  @override
  Future<void> deleteAllSessions(String name) async {
    final db = await ChatDatabase.instance.db;
    await db.delete(
      'signal_sessions',
      where: 'addr LIKE ?',
      whereArgs: ['$name:%'],
    );
  }

  @override
  Future<List<int>> getSubDeviceSessions(String name) async {
    final db = await ChatDatabase.instance.db;
    final rows = await db.query(
      'signal_sessions',
      columns: ['addr'],
      where: 'addr LIKE ?',
      whereArgs: ['$name:%'],
    );
    final prefix = '$name:';
    return rows
        .map(
          (r) => int.tryParse((r['addr'] as String).substring(prefix.length)),
        )
        .whereType<int>()
        .toList();
  }
}
