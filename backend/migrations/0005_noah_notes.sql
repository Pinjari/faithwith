ALTER TABLE users ADD COLUMN notes_enabled INTEGER NOT NULL DEFAULT 0 CHECK (notes_enabled IN (0, 1));

CREATE TABLE noah_notes (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  content TEXT NOT NULL CHECK (length(content) BETWEEN 1 AND 200)
);

CREATE INDEX idx_noah_notes_user ON noah_notes(user_id);
