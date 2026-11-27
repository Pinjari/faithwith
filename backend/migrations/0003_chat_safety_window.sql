ALTER TABLE conversations ADD COLUMN safety_until TEXT;
ALTER TABLE users ADD COLUMN chat_epoch INTEGER NOT NULL DEFAULT 0;

CREATE INDEX idx_chat_messages_retention ON messages(created_at);
CREATE INDEX idx_chat_conversations_retention ON conversations(updated_at);
