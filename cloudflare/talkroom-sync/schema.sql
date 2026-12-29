-- Talkroom Cloudflare D1 同步数据库表结构

CREATE TABLE IF NOT EXISTS conversations (
  sync_uuid          TEXT PRIMARY KEY,
  title              TEXT NOT NULL DEFAULT '新会话',
  model_id           TEXT,
  system_prompt      TEXT,
  temperature        REAL,
  max_tokens         INTEGER,
  top_p              REAL,
  frequency_penalty  REAL,
  presence_penalty   REAL,
  pinned             INTEGER NOT NULL DEFAULT 0,
  archived           INTEGER NOT NULL DEFAULT 0,
  deleted_at         INTEGER,
  last_message       TEXT NOT NULL DEFAULT '',
  created_at         INTEGER NOT NULL,
  updated_at         INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_conversations_updated
  ON conversations(updated_at ASC);

CREATE TABLE IF NOT EXISTS messages (
  server_id               INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_sync_uuid  TEXT NOT NULL,
  device_id               TEXT NOT NULL,
  role                    TEXT NOT NULL,
  content                 TEXT NOT NULL,
  content_type            TEXT NOT NULL DEFAULT 'text',
  status                  TEXT NOT NULL DEFAULT 'done',
  model_id                TEXT,
  prompt_tokens           INTEGER,
  completion_tokens       INTEGER,
  reasoning_content       TEXT,
  reasoning_duration_ms   INTEGER,
  reasoning_tokens        INTEGER,
  cached_tokens           INTEGER,
  duration_ms             INTEGER,
  error_message           TEXT,
  attachments_json        TEXT,
  created_at              INTEGER NOT NULL,
  updated_at              INTEGER NOT NULL,
  UNIQUE(device_id, created_at)
);

CREATE INDEX IF NOT EXISTS idx_messages_server_id
  ON messages(server_id ASC);

CREATE INDEX IF NOT EXISTS idx_messages_conv_uuid
  ON messages(conversation_sync_uuid, created_at ASC);
