import { readFileSync } from "node:fs";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { handle } from "../src/app";
import { generateToken, openAccount, seal } from "../src/crypto";
import { MemoryStore } from "../src/store";

const BASE = "https://openweights.test";

/** The example snapshot from docs/snapshot-schema.md, so the docs stay valid against the server. */
export function docSnapshot(): Record<string, any> {
  const md = readFileSync(new URL("../../docs/snapshot-schema.md", import.meta.url), "utf8");
  return JSON.parse(md.match(/```json\n([\s\S]*?)```/)![1]!);
}

export function makeApp(now = new Date("2026-12-10T12:00:00Z")) {
  const store = new MemoryStore();
  const env = { store, now: () => now };
  const fetchApp = (input: string | URL | Request, init?: RequestInit) =>
    handle(input instanceof Request ? input : new Request(new URL(input, BASE), init), env);
  return { store, env, fetch: fetchApp };
}

export async function uploadSnapshot(
  app: ReturnType<typeof makeApp>,
  token: string,
  snapshot: Record<string, any>,
): Promise<Response> {
  const account = (await openAccount(token))!;
  const envelope = await seal(account, "snapshot", snapshot.snapshot_id, snapshot);
  return app.fetch("/api/snapshot", {
    method: "PUT",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify({
      snapshot_id: snapshot.snapshot_id,
      schema_version: snapshot.schema_version,
      as_of: snapshot.as_of,
      envelope,
    }),
  });
}

export async function connect(app: ReturnType<typeof makeApp>, token: string) {
  const client = new Client({ name: "test", version: "0" });
  const transport = new StreamableHTTPClientTransport(new URL(`/mcp/${token}`, BASE), {
    fetch: (url, init) => app.fetch(String(url), init as RequestInit),
  });
  await client.connect(transport);
  return client;
}

export async function callJson(client: Client, name: string, args: Record<string, unknown> = {}) {
  const res = (await client.callTool({ name, arguments: args })) as {
    content: { type: string; text: string }[];
    isError?: boolean;
  };
  const text = res.content[0]!.text;
  let body: any = text;
  try {
    body = JSON.parse(text);
  } catch {}
  return { isError: !!res.isError, body, text };
}

/**
 * Just enough of D1's API over node:sqlite to run the real SQL, with the given migrations
 * applied (all of them by default). Foreign keys stay off, as D1 doesn't promise them.
 */
export async function sqliteD1(migrations?: string[]) {
  const { DatabaseSync } = await import("node:sqlite");
  const { readdirSync } = await import("node:fs");
  const db = new DatabaseSync(":memory:");
  const dir = new URL("../migrations/", import.meta.url);
  for (const f of migrations ?? readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) {
    db.exec(readFileSync(new URL(f, dir), "utf8"));
  }
  const prepare = (sql: string) => {
    let args: unknown[] = [];
    // D1 returns rows for any statement and the change count in meta.
    const exec = () => {
      const st = db.prepare(sql);
      return /^\s*(insert|update|delete)\b/i.test(sql) && !/\breturning\b/i.test(sql)
        ? { results: [], meta: { changes: Number(st.run(...(args as any[])).changes) } }
        : { results: st.all(...(args as any[])), meta: { changes: 0 } };
    };
    const stmt = {
      bind: (...a: unknown[]) => ((args = a), stmt),
      first: async () => db.prepare(sql).get(...(args as any[])) ?? null,
      run: async () => exec(),
      all: async () => exec(),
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

export { generateToken };
