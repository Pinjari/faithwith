-- 0007_companion_plus.sql
-- Companion Plus: subscription state, monthly & timezone-aware quota windows,
-- safety suppression, webhook deduplication, account deletion tombstones, and
-- content-free telemetry.

PRAGMA foreign_keys = ON;

ALTER TABLE users ADD COLUMN timezone TEXT;
ALTER TABLE users ADD COLUMN timezone_changed_at TEXT;
ALTER TABLE users ADD COLUMN active_quota_tz TEXT;
ALTER TABLE users ADD COLUMN active_day_date TEXT;
ALTER TABLE users ADD COLUMN active_day_reset_at TEXT;
ALTER TABLE users ADD COLUMN active_month_key TEXT;
ALTER TABLE users ADD COLUMN active_month_reset_at TEXT;

ALTER TABLE users ADD COLUMN billing_plan TEXT NOT NULL DEFAULT 'free'
  CHECK (billing_plan IN ('free', 'plus'));
ALTER TABLE users ADD COLUMN billing_status TEXT NOT NULL DEFAULT 'none'
  CHECK (billing_status IN ('none', 'active', 'canceled', 'grace', 'billing_retry', 'expired', 'refunded'));
ALTER TABLE users ADD COLUMN billing_store TEXT
  CHECK (billing_store IN ('app_store', 'play_store'));
ALTER TABLE users ADD COLUMN billing_period_start TEXT;
ALTER TABLE users ADD COLUMN billing_period_end TEXT;
ALTER TABLE users ADD COLUMN will_renew INTEGER NOT NULL DEFAULT 0
  CHECK (will_renew IN (0, 1));
ALTER TABLE users ADD COLUMN last_billing_event_ms INTEGER;
ALTER TABLE users ADD COLUMN last_billing_sync_at TEXT;
ALTER TABLE users ADD COLUMN refresh_window_start TEXT;
ALTER TABLE users ADD COLUMN refresh_window_count INTEGER NOT NULL DEFAULT 0;

ALTER TABLE users ADD COLUMN safety_suppressed_until TEXT;
ALTER TABLE users ADD COLUMN paywall_offer_seen_at TEXT;

-- Backfill existing accounts as non-new so they never receive the first-Chat paywall offer.
UPDATE users
SET paywall_offer_seen_at = COALESCE(paywall_offer_seen_at, datetime('now'))
WHERE paywall_offer_seen_at IS NULL;

ALTER TABLE daily_usage ADD COLUMN reservation_token TEXT;
ALTER TABLE daily_usage ADD COLUMN safety_screen_count INTEGER NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS monthly_usage (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  period_key TEXT NOT NULL,
  period_start TEXT NOT NULL,
  period_end TEXT NOT NULL,
  text_count INTEGER NOT NULL DEFAULT 0,
  media_count INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
  PRIMARY KEY (user_id, period_key)
);

CREATE TABLE IF NOT EXISTS billing_events (
  event_id TEXT PRIMARY KEY,
  user_id TEXT,
  event_type TEXT NOT NULL,
  event_timestamp_ms INTEGER NOT NULL,
  store TEXT,
  environment TEXT,
  processed_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS deleted_accounts (
  user_id TEXT PRIMARY KEY,
  deleted_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS telemetry_events (
  id TEXT PRIMARY KEY,
  day TEXT NOT NULL,
  event_type TEXT NOT NULL CHECK (event_type IN (
    'ai_turn',
    'limit_hit',
    'paywall_impression',
    'subscription_proceeds',
    'subscription_refund',
    'paid_conversion'
  )),
  tier TEXT NOT NULL CHECK (tier IN ('free', 'plus')),
  storefront TEXT NOT NULL DEFAULT 'unknown',
  platform TEXT NOT NULL DEFAULT 'unknown',
  price_phase TEXT NOT NULL DEFAULT 'launch',
  model TEXT,
  stage TEXT,
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  thoughts_tokens INTEGER NOT NULL DEFAULT 0,
  estimated_cost_micros INTEGER NOT NULL DEFAULT 0,
  proceeds_usd_micros INTEGER NOT NULL DEFAULT 0,
  currency TEXT,
  amount_micros INTEGER NOT NULL DEFAULT 0,
  limit_kind TEXT,
  created_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_billing_events_user
  ON billing_events(user_id, event_timestamp_ms DESC);
CREATE INDEX IF NOT EXISTS idx_telemetry_created
  ON telemetry_events(created_at);
CREATE INDEX IF NOT EXISTS idx_telemetry_day_type
  ON telemetry_events(day, event_type, storefront, price_phase);
