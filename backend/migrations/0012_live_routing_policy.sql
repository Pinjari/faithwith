CREATE TABLE live_routing_policy (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  targets_json TEXT NOT NULL CHECK (json_valid(targets_json) AND json_type(targets_json) = 'array')
);
