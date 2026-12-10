-- When the phone last used each account. Accounts it hasn't used in 90 days are deleted
-- by the daily cron (src/retention.ts): reinstalling the app makes a new account, so old
-- ones are orphaned. Upload times were never stored, so existing rows start from the
-- snapshot's as_of (normalized to UTC; it may carry an offset), else created_at.
ALTER TABLE accounts ADD COLUMN last_seen_at TEXT;
UPDATE accounts SET last_seen_at = COALESCE(strftime('%Y-%m-%dT%H:%M:%fZ', as_of), created_at);
CREATE INDEX accounts_last_seen_at ON accounts(last_seen_at);
