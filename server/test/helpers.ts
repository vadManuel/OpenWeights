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

export const HOME_GYM = "01JF2A0000HOMEGYM0000000000";

/** A small full-history document in the phone's shape (src/history.ts). Loads in kg. */
export function docHistory(): Record<string, any> {
  const lift = (exercise_id: string, sets: [number, number][], extra: Record<string, unknown> = {}) => ({
    exercise_id,
    sets: sets.map(([reps, load_kg]) => ({ reps, load_kg })),
    ...extra,
  });
  return {
    schema_version: "1.0",
    as_of: "2026-12-09T18:42:10-06:00",
    workouts: [
      {
        session_id: "S_IMPORTED",
        external_id: "fitbod:2025-01-13T18:00:00Z",
        source: "import",
        started_at: "2025-01-13T18:00:00Z",
        local_date: "2025-01-13",
        exercises: [lift("barbell_bench_press", [[5, 80]])],
        cardio: [],
      },
      {
        session_id: "S_LOWER",
        source: "app",
        started_at: "2026-12-08T17:30:00-06:00",
        ended_at: "2026-12-08T18:30:00-06:00",
        paused_s: 120,
        local_date: "2026-12-08",
        name: "Lower A",
        gym_id: HOME_GYM,
        plan_id: "p_112",
        session_rpe: 8,
        notes: "Felt strong",
        exercises: [
          lift("barbell_back_squat", [[5, 100], [5, 100], [5, 100]], { future_field: true }),
          lift("bulgarian_split_squat", [[8, 20]], { substituted_for: "leg_press" }),
        ],
        cardio: [],
      },
      {
        session_id: "S_RUN",
        source: "app",
        started_at: "2026-12-09T07:00:00-06:00",
        ended_at: "2026-12-09T07:42:00-06:00",
        local_date: "2026-12-09",
        name: "Morning run",
        exercises: [],
        cardio: [{ modality: "run", indoor: false, duration_s: 2520, distance_m: 7725, avg_hr: 142 }],
      },
    ],
    recently_deleted: [
      {
        trash_id: "T2",
        reason: "edited",
        deleted_at: "2026-12-08T20:00:00-06:00",
        deleted_by: "user",
        workout: {
          session_id: "S_LOWER",
          source: "app",
          started_at: "2026-12-08T17:30:00-06:00",
          local_date: "2026-12-08",
          name: "Lower",
          exercises: [lift("barbell_back_squat", [[5, 95]])],
          cardio: [],
        },
      },
      {
        trash_id: "T1",
        reason: "deleted",
        deleted_at: "2026-12-05T09:00:00-06:00",
        deleted_by: "user",
        workout: {
          session_id: "S_GONE",
          source: "app",
          started_at: "2026-12-04T17:00:00-06:00",
          local_date: "2026-12-04",
          name: "Arms",
          exercises: [lift("dumbbell_curl", [[12, 12]])],
          cardio: [],
        },
      },
    ],
  };
}

/** Plays the phone uploading its full history, sealed like the app does. */
export async function uploadHistory(
  app: ReturnType<typeof makeApp>,
  token: string,
  doc: unknown,
  opts: { as_of?: string; kind?: string; record?: string } = {},
): Promise<Response> {
  const account = (await openAccount(token))!;
  const envelope = await seal(account, opts.kind ?? "history_doc", opts.record ?? "history", doc);
  return app.fetch("/api/history", {
    method: "PUT",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify({ as_of: opts.as_of ?? (doc as { as_of?: string }).as_of, envelope }),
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
