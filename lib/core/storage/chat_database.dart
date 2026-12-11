import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Local-only chat database. Lives in the app sandbox; nothing here is
/// ever uploaded. Schema versioned via onUpgrade.
class ChatDatabase {
  ChatDatabase._();
  static final ChatDatabase instance = ChatDatabase._();

  static const _name = 'ikova.db';
  static const _version = 6;

  Database? _db;

  Future<Database> get db async => _db ??= await _open();

  Future<Database> _open() async {
    final dir = await getDatabasesPath();
    final db = await openDatabase(
      p.join(dir, _name),
      version: _version,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    // WAL: readers don't block the Signal-session writer, and commits are
    // durable once they return — the ratchet requires storeSession to be
    // durable before ciphertext leaves the device.
    await db.execute('PRAGMA journal_mode=WAL');
    return db;
  }

  Future<void> _onUpgrade(Database db, int oldV, int newV) async {
    if (oldV < 2) {
      // peer_handle added for directory-backed contact rows.
      try {
        await db.execute(
          'ALTER TABLE conversations ADD COLUMN peer_handle TEXT',
        );
      } catch (_) {}
    }
    if (oldV < 3) {
      // Conversation flags (mute/archive/pin) + generic settings store.
      for (final col in ['muted', 'archived', 'pinned']) {
        try {
          await db.execute(
            'ALTER TABLE conversations ADD COLUMN $col INTEGER NOT NULL DEFAULT 0',
          );
        } catch (_) {}
      }
      await db.execute('''
        CREATE TABLE IF NOT EXISTS settings(
          key TEXT PRIMARY KEY,
          value TEXT
        )
      ''');
    }
    if (oldV < 4) {
      // Ensure the settings table exists even on installs that already
      // ran v3 before the table was introduced.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS settings(
          key TEXT PRIMARY KEY,
          value TEXT
        )
      ''');
    }
    if (oldV < 5) {
      // Signal Double-Ratchet session records, keyed 'name:deviceId'.
      // Without persistence every cold start rolls the ratchet back and
      // all inbound messages from that peer become undecryptable.
      await db.execute('''
        CREATE TABLE IF NOT EXISTS signal_sessions(
          addr TEXT PRIMARY KEY,
          record BLOB NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
    }
    if (oldV < 6) {
      // Media transfer manifests — sender keeps meta_json + path so a
      // declined (auto-download off) transfer can be replayed on demand.
      for (final col in ['kind', 'caption', 'msg_id', 'meta_json']) {
        try {
          await db.execute(
            'ALTER TABLE media_transfers ADD COLUMN $col TEXT',
          );
        } catch (_) {}
      }
      // path already exists in the v1 schema but older DBs created
      // before it was used may have it NULL — no ALTER needed.
    }
  }

  Future<void> _onCreate(Database db, int v) async {
    await db.execute('''
      CREATE TABLE conversations(
        peer_uid TEXT PRIMARY KEY,
        peer_name TEXT NOT NULL,
        peer_handle TEXT,
        peer_identity_key TEXT,
        last_msg_at INTEGER,
        last_preview TEXT,
        unread INTEGER NOT NULL DEFAULT 0,
        encrypted INTEGER NOT NULL DEFAULT 1,
        muted INTEGER NOT NULL DEFAULT 0,
        archived INTEGER NOT NULL DEFAULT 0,
        pinned INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE settings(
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE signal_sessions(
        addr TEXT PRIMARY KEY,
        record BLOB NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE messages(
        id TEXT PRIMARY KEY,
        conv_peer_uid TEXT NOT NULL,
        direction INTEGER NOT NULL,          -- 0 incoming, 1 outgoing
        type TEXT NOT NULL DEFAULT 'text',   -- text|image|video|audio|file
        body TEXT,                           -- plaintext text only for text
        ciphertext BLOB,                     -- raw signal bytes (audit)
        status TEXT NOT NULL DEFAULT 'pending', -- pending|sent|delivered|seen
        peer_msg_id TEXT,                    -- sender's msgId for receipts
        media_path TEXT,
        media_name TEXT,
        media_mime TEXT,
        media_size INTEGER,
        media_sha256 TEXT,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (conv_peer_uid) REFERENCES conversations(peer_uid)
      )
    ''');
    await db.execute('''
      CREATE TABLE pending_outbox(
        id TEXT PRIMARY KEY,
        conv_peer_uid TEXT NOT NULL,
        envelope_json TEXT NOT NULL,         -- still Signal ciphertext inside
        attempts INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE media_transfers(
        id TEXT PRIMARY KEY,
        conv_peer_uid TEXT NOT NULL,
        direction INTEGER NOT NULL,
        name TEXT NOT NULL,
        mime TEXT,
        size INTEGER,
        sha256 TEXT,
        path TEXT,
        status TEXT NOT NULL DEFAULT 'receiving', -- receiving|awaiting_download|complete|failed|declined
        received_chunks INTEGER NOT NULL DEFAULT 0,
        total_chunks INTEGER NOT NULL,
        kind TEXT,
        caption TEXT,
        msg_id TEXT,
        meta_json TEXT,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_messages_conv ON messages(conv_peer_uid, created_at)',
    );
    await db.execute(
      'CREATE INDEX idx_outbox_due ON pending_outbox(next_retry_at)',
    );
  }
}
