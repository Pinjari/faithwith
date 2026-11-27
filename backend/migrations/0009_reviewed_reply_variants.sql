ALTER TABLE messages ADD COLUMN reviewed_question_id TEXT;
ALTER TABLE messages ADD COLUMN reviewed_variant INTEGER;

CREATE INDEX IF NOT EXISTS idx_messages_reviewed_variant
ON messages(conversation_id, reviewed_question_id, reviewed_variant)
WHERE reviewed_variant IS NOT NULL;

CREATE TABLE IF NOT EXISTS reviewed_chat_sends (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  send_id TEXT NOT NULL,
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  request_hash TEXT NOT NULL,
  response_json TEXT,
  created_at TEXT NOT NULL DEFAULT (datetime('now')),
  PRIMARY KEY (user_id, send_id)
);

CREATE INDEX IF NOT EXISTS idx_reviewed_chat_sends_conversation
ON reviewed_chat_sends(conversation_id);
CREATE INDEX IF NOT EXISTS idx_reviewed_chat_sends_created
ON reviewed_chat_sends(created_at);
