CREATE TABLE live_call_usage (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  usage_date TEXT NOT NULL,
  starts INTEGER NOT NULL CHECK (starts BETWEEN 1 AND 10),
  PRIMARY KEY (user_id, usage_date)
);
