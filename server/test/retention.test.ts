import { describe, expect, it } from "vitest";
import { handle } from "../src/app";
import { openAccount, seal } from "../src/crypto";
import { expireAccounts } from "../src/retention";
import { D1Store, MemoryStore, type OutboxItem, type Store } from "../src/store";
import { callJson, connect, docSnapshot, generateToken, makeApp, sqliteD1, uploadSnapshot } from "./helpers";

const DAY = 86_400_000;
const T0 = new Date("2026-12-10T12:00:00.000Z");
const at = (days: number) => new Date(T0.getTime() + days * DAY);

async function outboxItem(token: string, id: string): Promise<OutboxItem> {
  const account = (await openAccount(token))!;
  return {
    id,
    kind: "plan",
    createdAt: T0.toISOString(),
    expiresAt: at(400).toISOString(),
    envelope: await seal(account, "plan", id, { name: "Upper A" }),
  };
}

const accountId = async (token: string) => (await openAccount(token))!.accountId;

describe("account expiry", () => {
  it("deletes accounts not seen in 90 days with their outbox, and keeps recent ones", async () => {
    const app = makeApp(T0);
    const old = generateToken();
    const recent = generateToken();
    await uploadSnapshot(app, old, docSnapshot());
    await app.store.addOutbox(await accountId(old), await outboxItem(old, "p1"));
    app.env.now = () => at(60);
    await uploadSnapshot(app, recent, docSnapshot());
    await app.store.addOutbox(await accountId(recent), await outboxItem(recent, "p2"));

    expect(await expireAccounts(app.store, at(89))).toBe(0);
    expect(await expireAccounts(app.store, at(91))).toBe(1);
    expect(await app.store.getAccount(await accountId(old))).toBeNull();
    expect(await app.store.listOutbox(await accountId(old), at(91).toISOString())).toEqual([]);
    expect(await app.store.getAccount(await accountId(recent))).not.toBeNull();
    expect(await app.store.listOutbox(await accountId(recent), at(91).toISOString())).toHaveLength(1);
  });

  it("moves last seen on phone calls, not on MCP calls", async () => {
    const app = makeApp(T0);
    const token = generateToken();
    const id = await accountId(token);
    const auth = { authorization: `Bearer ${token}` };
    const lastSeen = async () => (await app.store.getAccount(id))!.lastSeenAt;

    await uploadSnapshot(app, token, docSnapshot());
    expect(await lastSeen()).toBe(T0.toISOString());
    app.env.now = () => at(1);
    await app.fetch("/api/outbox", { headers: auth });
    expect(await lastSeen()).toBe(at(1).toISOString());
    app.env.now = () => at(2);
    await app.fetch("/api/outbox/ack", { method: "POST", headers: auth, body: JSON.stringify({ ids: [] }) });
    expect(await lastSeen()).toBe(at(2).toISOString());
    app.env.now = () => at(3);
    await uploadSnapshot(app, token, docSnapshot());
    expect(await lastSeen()).toBe(at(3).toISOString());

    app.env.now = () => at(4);
    const client = await connect(app, token);
    await callJson(client, "list_plans");
    expect(await lastSeen()).toBe(at(3).toISOString());
  });

  it("recreates the account when an expired phone syncs again", async () => {
    const app = makeApp(T0);
    const token = generateToken();
    const auth = { authorization: `Bearer ${token}` };
    await uploadSnapshot(app, token, docSnapshot());
    expect(await expireAccounts(app.store, at(100))).toBe(1);

    // The phone's usual sync order: outbox, then snapshot. Same token, no new setup.
    app.env.now = () => at(100);
    const list = await app.fetch("/api/outbox", { headers: auth });
    expect(list.status).toBe(200);
    expect((await list.json<any>()).items).toEqual([]);
    expect((await uploadSnapshot(app, token, docSnapshot())).status).toBe(200);
    const row = await app.store.getAccount(await accountId(token));
    expect(row?.snapshot?.snapshotId).toBe(docSnapshot().snapshot_id);
    expect(row?.lastSeenAt).toBe(at(100).toISOString());
    // The assistant's old connector URL works again too.
    const ctx = await callJson(await connect(app, token), "get_training_context", { sections: [] });
    expect(ctx.isError).toBe(false);
  });
});

describe("stores", () => {
  const stores: [string, () => Promise<Store>][] = [
    ["MemoryStore", async () => new MemoryStore()],
    ["D1Store (real SQL on SQLite)", async () => new D1Store(await sqliteD1())],
  ];
  for (const [name, make] of stores) {
    it(`${name}: tracks last seen and deletes stale accounts with their outbox`, async () => {
      const store = await make();
      const [a, b] = [generateToken(), generateToken()];
      await store.createAccount(await accountId(a), "h", T0.toISOString());
      await store.createAccount(await accountId(b), "h", T0.toISOString());
      await store.addOutbox(await accountId(a), await outboxItem(a, "pa"));
      await store.addOutbox(await accountId(b), await outboxItem(b, "pb"));
      await store.touchAccount(await accountId(b), at(50).toISOString());
      expect((await store.getAccount(await accountId(b)))!.lastSeenAt).toBe(at(50).toISOString());

      expect(await store.deleteAccountsNotSeenSince(at(10).toISOString())).toBe(1);
      expect(await store.getAccount(await accountId(a))).toBeNull();
      expect(await store.countOutbox(await accountId(a), T0.toISOString())).toBe(0);
      expect(await store.countOutbox(await accountId(b), T0.toISOString())).toBe(1);
    });

    it(`${name}: stores the history doc and deletes it with the account`, async () => {
      const store = await make();
      const [a, b] = [generateToken(), generateToken()];
      for (const t of [a, b]) await store.createAccount(await accountId(t), "h", T0.toISOString());
      const doc = (t: string, asOf: string) => ({ asOf, sizeBytes: 10, updatedAt: asOf, envelope: { v: 1 as const, nonce: t.slice(0, 16), ciphertext: "x" } });
      await store.putHistoryDoc(await accountId(a), doc(a, "2026-12-01T00:00:00Z"));
      await store.putHistoryDoc(await accountId(a), doc(a, "2026-12-02T00:00:00Z"));
      await store.putHistoryDoc(await accountId(b), doc(b, "2026-12-02T00:00:00Z"));
      expect((await store.getHistoryDoc(await accountId(a)))?.asOf).toBe("2026-12-02T00:00:00Z");

      await store.touchAccount(await accountId(b), at(50).toISOString());
      expect(await store.deleteAccountsNotSeenSince(at(10).toISOString())).toBe(1);
      expect(await store.getHistoryDoc(await accountId(a))).toBeNull();
      expect(await store.getHistoryDoc(await accountId(b))).not.toBeNull();
      await store.deleteAccount(await accountId(b));
      expect(await store.getHistoryDoc(await accountId(b))).toBeNull();
    });
  }

  it("migration 0004 backfills last_seen_at from the snapshot time, else created_at", async () => {
    const db = await sqliteD1(["0001_init.sql", "0002_account_created_index.sql", "0003_rate_limits.sql"]);
    const raw = (db as any).raw;
    raw.exec(`INSERT INTO accounts (account_id, secret_hash, created_at, as_of) VALUES
      ('synced', 'h', '2026-01-01T00:00:00.000Z', '2026-03-01T08:30:00-05:00'),
      ('never', 'h', '2026-02-01T00:00:00.000Z', NULL)`);
    const { readFileSync } = await import("node:fs");
    raw.exec(readFileSync(new URL("../migrations/0004_last_seen.sql", import.meta.url), "utf8"));
    const rows = raw.prepare("SELECT account_id, last_seen_at FROM accounts ORDER BY account_id").all();
    expect(rows).toEqual([
      { account_id: "never", last_seen_at: "2026-02-01T00:00:00.000Z" },
      { account_id: "synced", last_seen_at: "2026-03-01T13:30:00.000Z" },
    ]);
    // Rows left without last_seen_at (written by the old code after migrating) still expire.
    raw.exec("INSERT INTO accounts (account_id, secret_hash, created_at) VALUES ('gap', 'h', '2026-02-01T00:00:00.000Z')");
    raw.exec(readFileSync(new URL("../migrations/0005_history_doc.sql", import.meta.url), "utf8"));
    expect(await new D1Store(db).deleteAccountsNotSeenSince("2026-02-15T00:00:00.000Z")).toBe(2);
  });
});

describe("apple-app-site-association", () => {
  const fetchAasa = (appleAppIds?: string) =>
    handle(new Request("https://openweights.test/.well-known/apple-app-site-association"), {
      store: new MemoryStore(),
      appleAppIds,
    });

  it("lists the app ids for import links", async () => {
    const res = await fetchAasa(" YJ7Z4XZL5F.app.openweights.ios, ABCDE12345.com.example.weights ");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("application/json");
    expect(await res.json()).toEqual({
      applinks: {
        details: [
          {
            appIDs: ["YJ7Z4XZL5F.app.openweights.ios", "ABCDE12345.com.example.weights"],
            components: [{ "/": "/import", comment: "Import links from the assistant" }],
          },
        ],
      },
    });
  });

  it("is absent when no app ids are configured", async () => {
    expect((await fetchAasa()).status).toBe(404);
    expect((await fetchAasa(" , ")).status).toBe(404);
  });
});
