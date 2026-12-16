import { describe, expect, it } from "vitest";
import { openAccount, seal } from "../src/crypto";
import { Snapshot } from "../src/snapshot";
import { callJson, connect, docSnapshot, generateToken, makeApp, uploadSnapshot } from "./helpers";

const HOME = "01JF2A0000HOMEGYM0000000000";
const WORK = "01JF2A0000WORKGYM0000000000";

describe("docs", () => {
  it("the snapshot example in docs/snapshot-schema.md passes server validation", () => {
    const r = Snapshot.safeParse(docSnapshot());
    expect(r.success, JSON.stringify(r.error?.issues)).toBe(true);
  });
});

describe("phone API", () => {
  it("creates the account on first upload and rejects a different secret for it", async () => {
    const app = makeApp();
    const token = generateToken();
    const res = await uploadSnapshot(app, token, docSnapshot());
    expect(res.status).toBe(200);
    const { accountId } = (await openAccount(token))!;
    expect((await app.store.getAccount(accountId))?.snapshot?.snapshotId).toBe(docSnapshot().snapshot_id);

    // Same account id, different secret.
    const forged = token.slice(0, 22) + generateToken().slice(22);
    const res2 = await uploadSnapshot(app, forged, docSnapshot());
    expect(res2.status).toBe(401);
  });

  it("rejects snapshots that don't decrypt or don't validate", async () => {
    const app = makeApp();
    const token = generateToken();
    const account = (await openAccount(token))!;
    const snap = docSnapshot();
    const wrongRecord = await seal(account, "snapshot", "other-id", snap);
    const put = (envelope: unknown) =>
      app.fetch("/api/snapshot", {
        method: "PUT",
        headers: { authorization: `Bearer ${token}` },
        body: JSON.stringify({ snapshot_id: snap.snapshot_id, schema_version: "1.0", as_of: snap.as_of, envelope }),
      });
    expect((await put(wrongRecord)).status).toBe(422);
    const invalid = await seal(account, "snapshot", snap.snapshot_id, { ...snap, gyms: { gyms: "nope" } });
    expect((await put(invalid)).status).toBe(422);
    expect((await app.fetch("/api/snapshot", { method: "PUT", body: "{}" })).status).toBe(401);
  });

  it("lists and acknowledges outbox items, and deletes the account", async () => {
    const app = makeApp();
    const token = generateToken();
    await uploadSnapshot(app, token, docSnapshot());
    const account = (await openAccount(token))!;
    const envelope = await seal(account, "plan", "p1", { name: "Upper A" });
    await app.store.addOutbox(account.accountId, {
      id: "p1",
      kind: "plan",
      createdAt: "2026-12-10T11:00:00Z",
      expiresAt: "2027-01-09T11:00:00Z",
      envelope,
    });
    const auth = { authorization: `Bearer ${token}` };
    const list = await (await app.fetch("/api/outbox", { headers: auth })).json<any>();
    expect(list.items).toHaveLength(1);
    const ack = await app.fetch("/api/outbox/ack", { method: "POST", headers: auth, body: JSON.stringify({ ids: ["p1"] }) });
    expect((await ack.json<any>()).deleted).toBe(1);
    expect((await app.fetch("/api/account", { method: "DELETE", headers: auth })).status).toBe(200);
    expect(await app.store.getAccount(account.accountId)).toBeNull();
  });
});

describe("MCP", () => {
  async function setup(now?: Date) {
    const app = makeApp(now);
    const token = generateToken();
    const snap = docSnapshot();
    snap.custom_exercises = [
      {
        id: "custom:landmine_row_kneeling",
        name: "Kneeling Landmine Row",
        pattern: "horizontal_pull",
        measure: "load_reps",
        primary_muscles: ["upper_back"],
        equipment: ["barbell", "landmine"],
        added_by: "user",
      },
    ];
    await uploadSnapshot(app, token, snap);
    return { app, token, client: await connect(app, token) };
  }

  it("serves instructions and read-only tools", async () => {
    const { client } = await setup();
    expect(client.getInstructions()).toContain("get_training_context");
    const { tools } = await client.listTools();
    const readOnly = tools.filter((t) => t.annotations?.readOnlyHint).map((t) => t.name).sort();
    expect(readOnly).toEqual([
      "get_exercise",
      "get_training_context",
      "get_workout",
      "list_body_metrics",
      "list_plans",
      "list_workouts",
      "prepare_import",
      "search_exercises",
    ]);
    const writes = tools.filter((t) => !t.annotations?.readOnlyHint).map((t) => t.name).sort();
    expect(writes).toEqual([
      "cancel_plan",
      "delete_body_metrics",
      "delete_workouts",
      "import_history",
      "log_body_metrics",
      "log_workout",
      "respond_to_program",
      "restore_workouts",
      "save_constraint",
      "save_gym",
      "save_note",
      "save_program",
      "save_workout_plan",
      "update_body_metrics",
      "update_profile",
      "update_workout",
    ]);
    const destructive = tools.filter((t) => t.annotations?.destructiveHint).map((t) => t.name);
    for (const name of ["update_workout", "delete_workouts", "restore_workouts", "update_profile", "save_constraint", "save_note"]) {
      expect(destructive).toContain(name);
    }
  });

  it("returns the training context, limited by sections, with a staleness note when old", async () => {
    const fresh = await setup();
    const full = await callJson(fresh.client, "get_training_context");
    expect(full.isError).toBe(false);
    expect(full.body.note).toBeUndefined();
    expect(full.body.recent_sessions).toBeDefined();
    const core = await callJson(fresh.client, "get_training_context", { sections: ["notes"] });
    expect(core.body.recent_sessions).toBeUndefined();
    expect(core.body.constraints).toBeDefined();
    expect(core.body.notes).toBeDefined();

    const old = await setup(new Date("2026-12-20T12:00:00Z"));
    const stale = await callJson(old.client, "get_training_context");
    expect(stale.body.note).toMatch(/last synced 10 days ago/);
  });

  it("filters exercise search by gym", async () => {
    const { client } = await setup();
    const today = await callJson(client, "search_exercises", { muscles: ["quads"], limit: 5 });
    expect(today.body.gym).toBe("Work gym"); // Thursday: by_day → Work gym
    const home = await callJson(client, "search_exercises", { muscles: ["quads"], gym_id: HOME, limit: 50 });
    expect(home.body.gym).toBe("Home garage");
    const homeIds = home.body.exercises.map((e: any) => e.id);
    expect(homeIds).toContain("barbell_back_squat");
    expect(homeIds).not.toContain("leg_press");

    const work = await callJson(client, "search_exercises", { muscles: ["quads"], gym_id: WORK, limit: 50 });
    expect(work.body.exercises.map((e: any) => e.id)).toContain("leg_press");

    const bad = await callJson(client, "search_exercises", { gym_id: "nope" });
    expect(bad.isError).toBe(true);
    expect(bad.text).toContain(HOME);
  });

  it("includes the user's custom exercises", async () => {
    const { client } = await setup();
    const any = await callJson(client, "search_exercises", { query: "landmine row", gym_id: "any" });
    expect(any.body.exercises[0].id).toBe("custom:landmine_row_kneeling");
    // Home has a barbell but no landmine.
    const home = await callJson(client, "search_exercises", { query: "landmine row", gym_id: HOME });
    expect(home.body.exercises.map((e: any) => e.id)).not.toContain("custom:landmine_row_kneeling");
    const detail = await callJson(client, "get_exercise", { id: "custom:landmine_row_kneeling" });
    expect(detail.body.name).toBe("Kneeling Landmine Row");
  });

  it("returns exercise details and explains unknown ids", async () => {
    const { client } = await setup();
    const ok = await callJson(client, "get_exercise", { id: "bulgarian_split_squat" });
    expect(ok.body.instructions.length).toBeGreaterThan(2);
    const missing = await callJson(client, "get_exercise", { id: "made_up" });
    expect(missing.isError).toBe(true);
    expect(missing.text).toContain("search_exercises");
  });

  it("tells the assistant to sync first when there is no data", async () => {
    const app = makeApp();
    const client = await connect(app, generateToken());
    const res = await callJson(client, "get_training_context");
    expect(res.isError).toBe(true);
    expect(res.text).toMatch(/open the OpenWeights app/);
  });

  it("rejects bad tokens and non-POST methods", async () => {
    const { app, token } = await setup();
    expect((await app.fetch(`/mcp/${token}`, { method: "GET" })).status).toBe(405);
    expect((await app.fetch(`/mcp/${"a".repeat(63)}`, { method: "POST" })).status).toBe(404);
    const forged = token.slice(0, 22) + generateToken().slice(22);
    expect((await app.fetch(`/mcp/${forged}`, { method: "POST", body: "{}" })).status).toBe(404);
  });
});

describe("plan docs", () => {
  it("the plan example in docs/plan-schema.md passes the save_workout_plan schema", async () => {
    const { readFileSync } = await import("node:fs");
    const { WorkoutPlan } = await import("../src/plan");
    const md = readFileSync(new URL("../../docs/plan-schema.md", import.meta.url), "utf8");
    const blocks = [...md.matchAll(/```json\n([\s\S]*?)```/g)].map((m) => JSON.parse(m[1]!));
    const plan = blocks.find((b) => b.sessions);
    const r = WorkoutPlan.safeParse(plan);
    expect(r.success, JSON.stringify(r.error?.issues)).toBe(true);
  });
});

describe("iOS snapshot", () => {
  it("accepts the snapshot OpenWeightsKit builds and plans against it", async () => {
    const { readFileSync } = await import("node:fs");
    const snap = JSON.parse(readFileSync(new URL("./fixtures/swift-snapshot.json", import.meta.url), "utf8"));
    const parsed = Snapshot.safeParse(snap);
    expect(parsed.success, JSON.stringify(parsed.error?.issues)).toBe(true);
    const app = makeApp(new Date("2026-12-10T18:00:00Z"));
    const token = generateToken();
    expect((await uploadSnapshot(app, token, snap)).status).toBe(200);
    const client = await connect(app, token);
    const ctx = await callJson(client, "get_training_context", { sections: [] });
    expect(ctx.body.today).toBe("2026-12-10");
    expect(ctx.body.gyms.by_day.thu).toBe("gym_work");
    const search = await callJson(client, "search_exercises", { gym_id: "gym_work", query: "leg press" });
    expect(search.body.exercises[0].id).toBe("leg_press");
  });
});

describe("source offer", () => {
  it("points users of a hosted copy at the source (AGPL-3.0 §13)", async () => {
    const app = makeApp();
    const info = await (await app.fetch("/")).json<any>();
    expect(info).toMatchObject({ license: "AGPL-3.0-only", source: expect.stringMatching(/^https:\/\/github\.com\//) });
    expect(await (await app.fetch("/import")).text()).toMatch(/Source code/);
  });
});
