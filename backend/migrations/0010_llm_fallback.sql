CREATE TABLE llm_circuit (
  provider TEXT PRIMARY KEY,
  open_until INTEGER NOT NULL DEFAULT 0,
  latest INTEGER NOT NULL DEFAULT 0,
  second INTEGER NOT NULL DEFAULT 0,
  third INTEGER NOT NULL DEFAULT 0,
  fourth INTEGER NOT NULL DEFAULT 0
);

ALTER TABLE telemetry_events ADD COLUMN provider TEXT;
ALTER TABLE telemetry_events ADD COLUMN ai_turn_id TEXT;
ALTER TABLE telemetry_events ADD COLUMN latency_ms INTEGER;
ALTER TABLE telemetry_events ADD COLUMN fallback_reason TEXT;
ALTER TABLE telemetry_events ADD COLUMN failure_reason TEXT;
ALTER TABLE telemetry_events ADD COLUMN usage_known INTEGER;
ALTER TABLE telemetry_events ADD COLUMN cache_write_tokens INTEGER NOT NULL DEFAULT 0;
