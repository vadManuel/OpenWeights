-- Fixed-window request counters (src/limits.ts). key = "<kind>:<account id or hashed IP>".
CREATE TABLE rate_limits (
  key     TEXT PRIMARY KEY,
  window  INTEGER NOT NULL,   -- unix minute
  count   INTEGER NOT NULL
);
CREATE INDEX rate_limits_window ON rate_limits(window);
