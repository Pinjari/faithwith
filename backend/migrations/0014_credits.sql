-- 0014_credits.sql
-- Credit balances, append-only spend/refund/pack ledger, and non-renewing credit pack grants.

CREATE TABLE IF NOT EXISTS credit_balances (
  user_id TEXT PRIMARY KEY,
  bonus_credits INTEGER NOT NULL DEFAULT 0 CHECK (bonus_credits >= 0),
  plus_anchor_at TEXT,
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS credit_ledger (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('spend', 'refund', 'pack_grant', 'pack_revoke')),
  amount INTEGER NOT NULL CHECK (amount >= 0),
  bucket TEXT NOT NULL CHECK (bucket IN ('plan', 'bonus')),
  period_key TEXT,
  request_id TEXT,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_credit_ledger_user_bucket_period
  ON credit_ledger(user_id, bucket, period_key);

CREATE INDEX IF NOT EXISTS idx_credit_ledger_user_request
  ON credit_ledger(user_id, request_id)
  WHERE request_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS credit_pack_grants (
  store_transaction_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  product_id TEXT NOT NULL,
  credits INTEGER NOT NULL CHECK (credits > 0),
  plan_at_purchase TEXT NOT NULL CHECK (plan_at_purchase IN ('free', 'plus')),
  revoked INTEGER NOT NULL DEFAULT 0 CHECK (revoked IN (0, 1)),
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_credit_pack_grants_user
  ON credit_pack_grants(user_id);
