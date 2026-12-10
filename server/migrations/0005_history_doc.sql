-- The phone's full workout history, so the assistant can list, edit and delete workouts.
-- Ciphertext like everything else (kind "history_doc", record id "history"); one row per
-- account, replaced on each upload. Changes still reach the phone only through the outbox.
CREATE TABLE history_docs (
  account_id  TEXT PRIMARY KEY REFERENCES accounts(account_id) ON DELETE CASCADE,
  envelope    TEXT NOT NULL,                -- JSON {v, nonce, ciphertext}
  size_bytes  INTEGER NOT NULL,
  as_of       TEXT NOT NULL,                -- when the phone built it
  updated_at  TEXT NOT NULL                 -- when it was uploaded
);
