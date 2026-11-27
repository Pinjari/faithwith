CREATE TABLE reply_reports (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  source TEXT NOT NULL CHECK (source IN ('chat', 'live_call')),
  reason TEXT NOT NULL CHECK (reason IN ('inaccurate_scripture', 'harmful', 'theology', 'unhelpful', 'other')),
  reply TEXT NOT NULL,
  citations_json TEXT NOT NULL,
  note TEXT,
  conversation_id TEXT REFERENCES conversations(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX idx_reply_reports_user_created ON reply_reports(user_id, created_at);
CREATE INDEX idx_reply_reports_created ON reply_reports(created_at);
