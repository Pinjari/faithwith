CREATE TABLE voice_continuity (
  user_id TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  capture_id TEXT,
  resume_id TEXT,
  exchange_json TEXT,
  updated_at INTEGER
);
