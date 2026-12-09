-- One row per account. The server stores only ciphertext plus the metadata it needs
-- to report staleness; it cannot decrypt without the secret from the user's URL.
CREATE TABLE accounts (
  account_id     TEXT PRIMARY KEY,          -- hex, random, from the token
  secret_hash    TEXT NOT NULL,             -- hex SHA-256 of the secret
  created_at     TEXT NOT NULL,
  snapshot_id    TEXT,
  schema_version TEXT,
  as_of          TEXT,
  size_bytes     INTEGER,
  envelope       TEXT                       -- JSON {v, nonce, ciphertext}
);

-- Items waiting for the phone: plans, programs, gym changes. Deleted on ack.
CREATE TABLE outbox (
  id          TEXT PRIMARY KEY,             -- ULID
  account_id  TEXT NOT NULL REFERENCES accounts(account_id) ON DELETE CASCADE,
  kind        TEXT NOT NULL,                -- plan | program | gym | cancel
  created_at  TEXT NOT NULL,
  expires_at  TEXT NOT NULL,
  envelope    TEXT NOT NULL
);
CREATE INDEX outbox_account ON outbox(account_id, created_at);
