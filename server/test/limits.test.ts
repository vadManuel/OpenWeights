import { describe, expect, it } from "vitest";
import { handle } from "../src/app";
import { MAX_OUTBOX_ITEMS, MemoryLimits } from "../src/limits";
import { MemoryStore } from "../src/store";
import { callJson, connect, docSnapshot, generateToken, uploadSnapshot } from "./helpers";

function limitedApp(limits: MemoryLimits, maxNewAccountsPerDay?: number) {
  const store = new MemoryStore();
  const env = { store, now: () => new Date("2026-12-10T12:00:00Z"), limits, maxNewAccountsPerDay };
  const fetchApp = (input: string | URL | Request, init?: RequestInit) =>
    handle(input instanceof Request ? input : new Request(new URL(input, "https://openweights.test"), init), env);
  return { store, env, fetch: fetchApp };
}

describe("rate limits", () => {
  it("limits requests per IP", async () => {
    const app = limitedApp(new MemoryLimits({ ip: 2 }));
    const hit = () => app.fetch("/", { headers: { "cf-connecting-ip": "1.2.3.4" } });
    expect((await hit()).status).toBe(200);
    expect((await hit()).status).toBe(200);
    const blocked = await hit();
    expect(blocked.status).toBe(429);
    expect(blocked.headers.get("retry-after")).toBe("60");
    expect((await app.fetch("/", { headers: { "cf-connecting-ip": "5.6.7.8" } })).status).toBe(200);
  });

  it("limits MCP calls and phone requests per account", async () => {
    const limits = new MemoryLimits({ mcp: 3, phone: 2 });
    const app = limitedApp(limits);
    const token = generateToken();
    expect((await uploadSnapshot(app, token, docSnapshot())).status).toBe(200);
    const outbox = () => app.fetch("/api/outbox", { headers: { authorization: `Bearer ${token}` } });
    expect((await outbox()).status).toBe(200);
    expect((await outbox()).status).toBe(429); // upload + 1 = 2

    const client = await connect(app, token); // initialize + initialized notification = 2 calls
    await callJson(client, "list_plans"); // 3
    await expect(callJson(client, "list_plans")).rejects.toThrow(/429|Too many/);
  });

  it("limits new accounts per IP and per day", async () => {
    const app = limitedApp(new MemoryLimits({ create: 1 }), 2);
    const up = (token: string, ip: string) =>
      uploadSnapshot({ ...app, fetch: (i: string, init?: RequestInit) => app.fetch(i, { ...init, headers: { ...(init?.headers as any), "cf-connecting-ip": ip } }) } as any, token, docSnapshot());
    expect((await up(generateToken(), "1.1.1.1")).status).toBe(200);
    expect((await up(generateToken(), "1.1.1.1")).status).toBe(429); // 2nd account from this IP this minute
    expect((await up(generateToken(), "2.2.2.2")).status).toBe(200); // 2 accounts today
    const paused = await up(generateToken(), "3.3.3.3");
    expect(paused.status).toBe(503);
    expect(await paused.json<any>()).toMatchObject({ error: "signups_paused" });
  });

  it("existing accounts aren't counted as new", async () => {
    const app = limitedApp(new MemoryLimits({ create: 1 }), 1);
    const token = generateToken();
    expect((await uploadSnapshot(app, token, docSnapshot())).status).toBe(200);
    expect((await uploadSnapshot(app, token, docSnapshot())).status).toBe(200);
  });

  it("caps items waiting for the phone", async () => {
    const app = limitedApp(new MemoryLimits({}));
    const token = generateToken();
    await uploadSnapshot(app, token, docSnapshot());
    const client = await connect(app, token);
    const accountId = (await (await import("../src/crypto")).openAccount(token))!.accountId;
    for (let i = 0; i < MAX_OUTBOX_ITEMS; i++) {
      await app.store.addOutbox(accountId, {
        id: `x${i}`, kind: "cancel", createdAt: "2026-12-10T00:00:00Z", expiresAt: "2027-01-01T00:00:00Z",
        envelope: { v: 1, nonce: "", ciphertext: "" },
      });
    }
    const r = await callJson(client, "save_gym", { name: "Park", preset: "outdoor_park" });
    expect(r.isError).toBe(true);
    expect(r.text).toMatch(/200 items are already waiting for the phone/);
  });
});

describe("D1Limits (real SQL on SQLite)", () => {
  /** Just enough of D1's API over node:sqlite to run the limiter's statements. */
  async function sqliteD1() {
    const { DatabaseSync } = await import("node:sqlite");
    const { readFileSync } = await import("node:fs");
    const db = new DatabaseSync(":memory:");
    db.exec(readFileSync(new URL("../migrations/0003_rate_limits.sql", import.meta.url), "utf8"));
    const prepare = (sql: string) => {
      let args: unknown[] = [];
      const stmt = {
        bind: (...a: unknown[]) => ((args = a), stmt),
        first: async () => db.prepare(sql).get(...(args as any[])) ?? null,
        run: async () => db.prepare(sql).run(...(args as any[])),
        all: async () => ({ results: db.prepare(sql).all(...(args as any[])) }),
      };
      return stmt;
    };
    const batch = async (stmts: { all: () => Promise<unknown> }[]) => {
      db.exec("BEGIN");
      try {
        const out = [];
        for (const s of stmts) out.push(await s.all());
        db.exec("COMMIT");
        return out;
      } catch (e) {
        db.exec("ROLLBACK");
        throw e;
      }
    };
    return { prepare, batch, raw: db } as unknown as D1Database & { raw: InstanceType<typeof DatabaseSync> };
  }

  it("counts per key per minute and resets each window", async () => {
    const { D1Limits } = await import("../src/limits");
    const db = await sqliteD1();
    let t = Date.UTC(2026, 11, 10, 12, 0, 5);
    const limits = new D1Limits(db, { ip: 2, mcp: 3, phone: 1, create: 1 }, () => t);
    expect(await limits.allow("mcp", "acct1")).toBe(true);
    expect(await limits.allow("mcp", "acct1")).toBe(true);
    expect(await limits.allow("mcp", "acct1")).toBe(true);
    expect(await limits.allow("mcp", "acct1")).toBe(false);
    expect(await limits.allow("mcp", "acct2")).toBe(true); // other account
    expect(await limits.allow("phone", "acct1")).toBe(true); // other kind
    t += 60_000; // next minute
    expect(await limits.allow("mcp", "acct1")).toBe(true);
  });

  it("never stores raw IPs", async () => {
    const { D1Limits } = await import("../src/limits");
    const db = await sqliteD1();
    const limits = new D1Limits(db);
    await limits.allow("ip", "203.0.113.7");
    await limits.allow("create", "203.0.113.7");
    const keys = (db as any).raw.prepare("SELECT key FROM rate_limits").all().map((r: any) => r.key);
    expect(keys).toHaveLength(2);
    expect(keys.join(" ")).not.toContain("203.0.113.7");
  });
});
