-- For the daily new-account cap (src/app.ts).
CREATE INDEX accounts_created_at ON accounts(created_at);
