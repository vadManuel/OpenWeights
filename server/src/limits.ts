/**
 * Abuse limits, counted in D1: per-minute fixed windows per account or per hashed IP,
 * plus durable caps (new accounts per day, waiting items per account).
 *
 * Cloudflare's rate limiting binding was tried first, but it is approximate by design and
 * didn't enforce at all in live tests (100 requests in seconds against a limit of 30).
 */
export type LimitKind = "ip" | "mcp" | "phone" | "create";

export interface Limits {
  /** True if the request may proceed. */
  allow(kind: LimitKind, key: string): Promise<boolean>;
}

export const DEFAULT_MAX_NEW_ACCOUNTS_PER_DAY = 1000;
export const MAX_OUTBOX_ITEMS = 200;

export const noLimits: Limits = { allow: async () => true };

/** Requests per minute. */
export const PER_MINUTE: Record<LimitKind, number> = { ip: 120, mcp: 60, phone: 30, create: 3 };

/** IPs are only ever stored hashed. */
async function hashKey(kind: LimitKind, key: string): Promise<string> {
  if (kind !== "ip" && kind !== "create") return key;
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`openweights-limit:${key}`));
  return Array.from(new Uint8Array(digest).slice(0, 12), (b) => b.toString(16).padStart(2, "0")).join("");
}

export class D1Limits implements Limits {
  constructor(
    private db: D1Database,
    private perMinute: Record<LimitKind, number> = PER_MINUTE,
    private now: () => number = Date.now,
  ) {}

  async allow(kind: LimitKind, key: string): Promise<boolean> {
    const window = Math.floor(this.now() / 60_000);
    const k = `${kind}:${await hashKey(kind, key)}`;
    // One transaction: increment, then read back. (INSERT … RETURNING alone occasionally
    // came back empty under concurrency on D1, and an empty result must not mean "allowed".)
    const [, read] = await this.db.batch<{ count: number }>([
      this.db
        .prepare(
          `INSERT INTO rate_limits (key, window, count) VALUES (?, ?, 1)
           ON CONFLICT(key) DO UPDATE SET
             count = CASE WHEN window = excluded.window THEN count + 1 ELSE 1 END,
             window = excluded.window`,
        )
        .bind(k, window),
      this.db.prepare("SELECT count FROM rate_limits WHERE key = ? AND window = ?").bind(k, window),
    ]);
    // Occasionally drop counters from past windows.
    if (Math.random() < 0.01) await this.db.prepare("DELETE FROM rate_limits WHERE window < ?").bind(window - 1).run();
    const count = read?.results?.[0]?.count;
    return count !== undefined && count <= this.perMinute[kind];
  }

  /**
   * Drops counters older than a day. The random cleanup above only runs while requests
   * come in, so the daily cron calls this to make sure hashed IPs don't linger.
   */
  async prune(): Promise<number> {
    const window = Math.floor(this.now() / 60_000);
    const res = await this.db.prepare("DELETE FROM rate_limits WHERE window < ?").bind(window - 24 * 60).run();
    return res.meta.changes ?? 0;
  }
}

/** In-memory fixed-window limiter for tests and local scripts. */
export class MemoryLimits implements Limits {
  private counts = new Map<string, number>();
  constructor(private max: Partial<Record<LimitKind, number>>) {}
  async allow(kind: LimitKind, key: string) {
    const limit = this.max[kind];
    if (limit === undefined) return true;
    const k = `${kind}:${key}`;
    const n = (this.counts.get(k) ?? 0) + 1;
    this.counts.set(k, n);
    return n <= limit;
  }
  reset() { this.counts.clear(); }
}
