import { DatabaseSync } from 'node:sqlite';

export function openStore(path) {
  const db = new DatabaseSync(path);
  db.exec(`
    PRAGMA foreign_keys = ON;
    PRAGMA journal_mode = WAL;
    PRAGMA busy_timeout = 5000;

    CREATE TABLE IF NOT EXISTS users (
      id TEXT PRIMARY KEY,
      username TEXT NOT NULL UNIQUE,
      salt TEXT NOT NULL,
      password_hash TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS sessions (
      token_hash TEXT PRIMARY KEY,
      user_id TEXT NOT NULL REFERENCES users(id),
      expires_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS servers (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      owner_id TEXT NOT NULL REFERENCES users(id),
      invite_code TEXT NOT NULL UNIQUE
    );
    CREATE TABLE IF NOT EXISTS server_members (
      server_id TEXT NOT NULL REFERENCES servers(id),
      user_id TEXT NOT NULL REFERENCES users(id),
      PRIMARY KEY (server_id, user_id)
    );
    CREATE TABLE IF NOT EXISTS conversations (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL CHECK (kind IN ('direct', 'group', 'channel')),
      name TEXT,
      direct_pair TEXT UNIQUE,
      server_id TEXT REFERENCES servers(id),
      UNIQUE (server_id, name)
    );
    CREATE TABLE IF NOT EXISTS conversation_members (
      conversation_id TEXT NOT NULL REFERENCES conversations(id),
      user_id TEXT NOT NULL REFERENCES users(id),
      PRIMARY KEY (conversation_id, user_id)
    );
    CREATE TABLE IF NOT EXISTS messages (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      conversation_id TEXT NOT NULL REFERENCES conversations(id),
      author_id TEXT NOT NULL REFERENCES users(id),
      body TEXT NOT NULL,
      sent_at TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS message_requests (
      conversation_id TEXT NOT NULL REFERENCES conversations(id),
      author_id TEXT NOT NULL REFERENCES users(id),
      request_id TEXT NOT NULL,
      message_id INTEGER NOT NULL REFERENCES messages(id),
      PRIMARY KEY (conversation_id, author_id, request_id)
    );
    CREATE TABLE IF NOT EXISTS attachments (
      id TEXT PRIMARY KEY,
      conversation_id TEXT NOT NULL REFERENCES conversations(id),
      uploader_id TEXT NOT NULL REFERENCES users(id),
      storage_key TEXT NOT NULL UNIQUE,
      original_name TEXT NOT NULL,
      media_type TEXT NOT NULL,
      byte_count INTEGER NOT NULL CHECK (byte_count > 0),
      sha256 TEXT NOT NULL,
      state TEXT NOT NULL CHECK (state IN ('uploading', 'ready')),
      created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS message_attachments (
      message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
      attachment_id TEXT NOT NULL UNIQUE REFERENCES attachments(id) ON DELETE CASCADE,
      PRIMARY KEY (message_id, attachment_id)
    );
    CREATE INDEX IF NOT EXISTS messages_by_conversation ON messages (conversation_id, id);
    CREATE INDEX IF NOT EXISTS conversations_by_member ON conversation_members (user_id);
    CREATE INDEX IF NOT EXISTS servers_by_member ON server_members (user_id);
    CREATE INDEX IF NOT EXISTS attachments_by_conversation ON attachments (conversation_id, created_at);
    CREATE INDEX IF NOT EXISTS attachments_by_message ON message_attachments (message_id);
  `);

  function transaction(work) {
    db.exec('BEGIN IMMEDIATE');
    try {
      const result = work();
      db.exec('COMMIT');
      return result;
    } catch (error) {
      db.exec('ROLLBACK');
      throw error;
    }
  }

  return {
    get: (sql, ...params) => db.prepare(sql).get(...params),
    all: (sql, ...params) => db.prepare(sql).all(...params),
    run: (sql, ...params) => db.prepare(sql).run(...params),
    transaction,
    close: () => db.close(),
  };
}
