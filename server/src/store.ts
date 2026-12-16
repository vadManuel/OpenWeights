import type { Envelope } from "./crypto";

export interface StoredSnapshot {
  snapshotId: string;
  schemaVersion: string;
  asOf: string;
  sizeBytes: number;
  envelope: Envelope;
}

export interface AccountRow {
  accountId: string;
  secretHash: string;
  createdAt: string;
  /** Last time the phone called the API with this account. Drives expiry (src/retention.ts). */
  lastSeenAt: string;
  snapshot: StoredSnapshot | null;
}

/** The phone's full workout history (src/history.ts), stored as one encrypted document. */
export interface StoredHistoryDoc {
  asOf: string;
  sizeBytes: number;
  updatedAt: string;
  envelope: Envelope;
}

export type OutboxKind =
  | "plan"
  | "program"
  | "gym"
  | "cancel"
  | "history"
  | "workout_delete"
  | "workout_update"
  | "workout_restore"
  | "settings"
  | "constraint"
  | "note"
  | "body_metrics"
  | "body_metrics_delete"
  | "body_metrics_update"
  | "program_response";

export interface OutboxItem {
  id: string;
  kind: OutboxKind;
  createdAt: string;
  expiresAt: string;
  envelope: Envelope;
}

/** Persistence. D1 in production, in-memory for tests and local scripts. */
export interface Store {
  getAccount(accountId: string): Promise<AccountRow | null>;
  createAccount(accountId: string, secretHash: string, now: string): Promise<void>;
  /** Records that the phone is still using this account. */
  touchAccount(accountId: string, now: string): Promise<void>;
  /** Deletes accounts, their outbox and history, the phone hasn't used since `cutoff`. Returns how many. */
  deleteAccountsNotSeenSince(cutoff: string): Promise<number>;
  countAccountsCreatedSince(since: string): Promise<number>;
  countOutbox(accountId: string, now: string): Promise<number>;
  putSnapshot(accountId: string, snapshot: StoredSnapshot): Promise<void>;
  /** Kept apart from the account row: it can be ~2 MB, and most calls don't need it. */
  getHistoryDoc(accountId: string): Promise<StoredHistoryDoc | null>;
  putHistoryDoc(accountId: string, doc: StoredHistoryDoc): Promise<void>;
  deleteAccount(accountId: string): Promise<void>;
  addOutbox(accountId: string, item: OutboxItem): Promise<void>;
  listOutbox(accountId: string, now: string): Promise<OutboxItem[]>;
  deleteOutbox(accountId: string, ids: string[]): Promise<number>;
}

export class MemoryStore implements Store {
  private accounts = new Map<string, AccountRow>();
  private outbox = new Map<string, OutboxItem[]>();
  private history = new Map<string, StoredHistoryDoc>();

  async getAccount(accountId: string) {
    const row = this.accounts.get(accountId);
    return row ? structuredClone(row) : null;
  }
  async createAccount(accountId: string, secretHash: string, now: string) {
    if (!this.accounts.has(accountId)) {
      this.accounts.set(accountId, { accountId, secretHash, createdAt: now, lastSeenAt: now, snapshot: null });
    }
  }
  async touchAccount(accountId: string, now: string) {
    const row = this.accounts.get(accountId);
    if (row) row.lastSeenAt = now;
  }
  async deleteAccountsNotSeenSince(cutoff: string) {
    const stale = [...this.accounts.values()].filter((a) => a.lastSeenAt < cutoff);
    for (const a of stale) await this.deleteAccount(a.accountId);
    return stale.length;
  }
  async countAccountsCreatedSince(since: string) {
    return [...this.accounts.values()].filter((a) => a.createdAt >= since).length;
  }
  async countOutbox(accountId: string, now: string) {
    return (this.outbox.get(accountId) ?? []).filter((i) => i.expiresAt > now).length;
  }
  async putSnapshot(accountId: string, snapshot: StoredSnapshot) {
    const row = this.accounts.get(accountId);
    if (row) row.snapshot = structuredClone(snapshot);
  }
  async getHistoryDoc(accountId: string) {
    const doc = this.history.get(accountId);
    return doc ? structuredClone(doc) : null;
  }
  async putHistoryDoc(accountId: string, doc: StoredHistoryDoc) {
    if (this.accounts.has(accountId)) this.history.set(accountId, structuredClone(doc));
  }
  async deleteAccount(accountId: string) {
    this.accounts.delete(accountId);
    this.outbox.delete(accountId);
    this.history.delete(accountId);
  }
  async addOutbox(accountId: string, item: OutboxItem) {
    const list = this.outbox.get(accountId) ?? [];
    list.push(structuredClone(item));
    this.outbox.set(accountId, list);
  }
  async listOutbox(accountId: string, now: string) {
    return (this.outbox.get(accountId) ?? []).filter((i) => i.expiresAt > now).map((i) => structuredClone(i));
  }
  async deleteOutbox(accountId: string, ids: string[]) {
    const list = this.outbox.get(accountId) ?? [];
    const keep = list.filter((i) => !ids.includes(i.id));
    this.outbox.set(accountId, keep);
    return list.length - keep.length;
  }
}

export class D1Store implements Store {
  constructor(private db: D1Database) {}

  async getAccount(accountId: string): Promise<AccountRow | null> {
    const r = await this.db
      .prepare("SELECT * FROM accounts WHERE account_id = ?")
      .bind(accountId)
      .first<Record<string, string | number | null>>();
    if (!r) return null;
    return {
      accountId: String(r.account_id),
      secretHash: String(r.secret_hash),
      createdAt: String(r.created_at),
      lastSeenAt: String(r.last_seen_at ?? r.created_at),
      snapshot: r.envelope
        ? {
            snapshotId: String(r.snapshot_id),
            schemaVersion: String(r.schema_version),
            asOf: String(r.as_of),
            sizeBytes: Number(r.size_bytes),
            envelope: JSON.parse(String(r.envelope)) as Envelope,
          }
        : null,
    };
  }
  async createAccount(accountId: string, secretHash: string, now: string) {
    await this.db
      .prepare("INSERT OR IGNORE INTO accounts (account_id, secret_hash, created_at, last_seen_at) VALUES (?, ?, ?, ?)")
      .bind(accountId, secretHash, now, now)
      .run();
  }
  async touchAccount(accountId: string, now: string) {
    await this.db.prepare("UPDATE accounts SET last_seen_at = ? WHERE account_id = ?").bind(now, accountId).run();
  }
  async deleteAccountsNotSeenSince(cutoff: string) {
    // Rows written by the previous deploy between migrating and deploying have no
    // last_seen_at; fall back to created_at for them. Outbox and history rows go first
    // and explicitly: D1 doesn't promise to enforce ON DELETE CASCADE. One batch is one
    // transaction, so a sync can't slip in between the deletes.
    const stale = "last_seen_at < ?1 OR (last_seen_at IS NULL AND created_at < ?1)";
    const [, , accounts] = await this.db.batch([
      this.db.prepare(`DELETE FROM outbox WHERE account_id IN (SELECT account_id FROM accounts WHERE ${stale})`).bind(cutoff),
      this.db.prepare(`DELETE FROM history_docs WHERE account_id IN (SELECT account_id FROM accounts WHERE ${stale})`).bind(cutoff),
      this.db.prepare(`DELETE FROM accounts WHERE ${stale}`).bind(cutoff),
    ]);
    return accounts?.meta.changes ?? 0;
  }
  async countAccountsCreatedSince(since: string) {
    const r = await this.db.prepare("SELECT count(*) AS n FROM accounts WHERE created_at >= ?").bind(since).first<{ n: number }>();
    return r?.n ?? 0;
  }
  async countOutbox(accountId: string, now: string) {
    const r = await this.db
      .prepare("SELECT count(*) AS n FROM outbox WHERE account_id = ? AND expires_at > ?")
      .bind(accountId, now)
      .first<{ n: number }>();
    return r?.n ?? 0;
  }
  async putSnapshot(accountId: string, s: StoredSnapshot) {
    await this.db
      .prepare(
        "UPDATE accounts SET snapshot_id = ?, schema_version = ?, as_of = ?, size_bytes = ?, envelope = ? WHERE account_id = ?",
      )
      .bind(s.snapshotId, s.schemaVersion, s.asOf, s.sizeBytes, JSON.stringify(s.envelope), accountId)
      .run();
  }
  async getHistoryDoc(accountId: string): Promise<StoredHistoryDoc | null> {
    const r = await this.db
      .prepare("SELECT * FROM history_docs WHERE account_id = ?")
      .bind(accountId)
      .first<Record<string, string | number>>();
    if (!r) return null;
    return {
      asOf: String(r.as_of),
      sizeBytes: Number(r.size_bytes),
      updatedAt: String(r.updated_at),
      envelope: JSON.parse(String(r.envelope)) as Envelope,
    };
  }
  async putHistoryDoc(accountId: string, d: StoredHistoryDoc) {
    await this.db
      .prepare(
        `INSERT INTO history_docs (account_id, envelope, size_bytes, as_of, updated_at) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(account_id) DO UPDATE SET envelope = excluded.envelope, size_bytes = excluded.size_bytes,
           as_of = excluded.as_of, updated_at = excluded.updated_at`,
      )
      .bind(accountId, JSON.stringify(d.envelope), d.sizeBytes, d.asOf, d.updatedAt)
      .run();
  }
  async deleteAccount(accountId: string) {
    await this.db.batch([
      this.db.prepare("DELETE FROM outbox WHERE account_id = ?").bind(accountId),
      this.db.prepare("DELETE FROM history_docs WHERE account_id = ?").bind(accountId),
      this.db.prepare("DELETE FROM accounts WHERE account_id = ?").bind(accountId),
    ]);
  }
  async addOutbox(accountId: string, i: OutboxItem) {
    await this.db
      .prepare("INSERT INTO outbox (id, account_id, kind, created_at, expires_at, envelope) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(i.id, accountId, i.kind, i.createdAt, i.expiresAt, JSON.stringify(i.envelope))
      .run();
  }
  async listOutbox(accountId: string, now: string): Promise<OutboxItem[]> {
    const { results } = await this.db
      .prepare("SELECT * FROM outbox WHERE account_id = ? AND expires_at > ? ORDER BY created_at")
      .bind(accountId, now)
      .all<Record<string, string>>();
    return results.map((r) => ({
      id: r.id!,
      kind: r.kind as OutboxItem["kind"],
      createdAt: r.created_at!,
      expiresAt: r.expires_at!,
      envelope: JSON.parse(r.envelope!) as Envelope,
    }));
  }
  async deleteOutbox(accountId: string, ids: string[]) {
    if (ids.length === 0) return 0;
    const res = await this.db
      .prepare(`DELETE FROM outbox WHERE account_id = ? AND id IN (${ids.map(() => "?").join(",")})`)
      .bind(accountId, ...ids)
      .run();
    return res.meta.changes ?? 0;
  }
}
