-- 0002_prayer_save_keys.sql
-- Idempotent Prayer Journal saves. A client-generated per-save key lets a retry after a lost
-- response resolve to the already-stored row instead of creating a duplicate. Keys are scoped to
-- the owning user, and NULL keys (older clients) keep the original insert behavior.

ALTER TABLE prayer_journal ADD COLUMN save_key TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_prayer_save_key
  ON prayer_journal(user_id, save_key)
  WHERE save_key IS NOT NULL;
