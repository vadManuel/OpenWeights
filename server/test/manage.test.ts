import { describe, expect, it } from "vitest";
import { open, openAccount } from "../src/crypto";
import { expireAccounts } from "../src/retention";
import { HOME_GYM, callJson, connect, docHistory, docSnapshot, generateToken, makeApp, uploadHistory, uploadSnapshot } from "./helpers";

const SNAP = "01JF3Q8Z7K2M4N5P6R7S8T9V0W";
const UNDO = /the phone applies it within seconds if the app is open, else the next time it opens; undoable for 30 days in Recently deleted/i;

async function setup(opts: { history?: boolean; mutate?: (snap: Record<string, any>) => void } = {}) {
  const app = makeApp(); // now = 2026-12-10 12:00Z
  const token = generateToken();
  const snap = docSnapshot();
  opts.mutate?.(snap);
  await uploadSnapshot(app, token, snap);
  if (opts.history !== false) expect((await uploadHistory(app, token, docHistory())).status).toBe(200);
  const client = await connect(app, token);
  const account = (await openAccount(token))!;
  const phoneOutbox = async () => {
    const res = await app.fetch("/api/outbox", { headers: { authorization: `Bearer ${token}` } });
    const { items } = await res.json<any>();
    return Promise.all(items.map(async (i: any) => ({ ...i, payload: await open(account, i.kind, i.id, i.envelope) })));
  };
  /** The only outbox item, which must be of this kind. */
  const only = async (kind: string) => {
    const items = await phoneOutbox();
    expect(items.map((i: any) => i.kind)).toEqual([kind]);
    return items[0].payload;
  };
  return { app, token, client, account, phoneOutbox, only };
}

const ids = (body: any) => body.workouts.map((w: any) => w.session_id);

describe("PUT /api/history", () => {
  it("stores a valid document, with keys the server doesn't know about, and counts as a sync", async () => {
    const { app, token, account } = await setup({ history: false });
    app.env.now = () => new Date("2026-12-11T09:00:00Z");
    const doc = docHistory();
    doc.new_top_level_thing = { x: 1 };
    const res = await uploadHistory(app, token, doc);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, as_of: doc.as_of });
    const stored = await app.store.getHistoryDoc(account.accountId);
    expect(stored?.asOf).toBe(doc.as_of);
    expect(stored?.updatedAt).toBe("2026-12-11T09:00:00.000Z");
    expect((await app.store.getAccount(account.accountId))!.lastSeenAt).toBe("2026-12-11T09:00:00.000Z");
  });

  it("rejects oversize, undecryptable and malformed documents", async () => {
    const { app, token, account } = await setup({ history: false });
    const auth = { authorization: `Bearer ${token}` };
    const big = await app.fetch("/api/history", { method: "PUT", headers: auth, body: "x".repeat(1_900_001) });
    expect(big.status).toBe(413);

    expect((await uploadHistory(app, token, docHistory(), { record: "other" })).status).toBe(422);
    expect((await uploadHistory(app, token, docHistory(), { kind: "snapshot" })).status).toBe(422);

    const bad = async (mutate: (d: Record<string, any>) => void) => {
      const d = docHistory();
      mutate(d);
      const res = await uploadHistory(app, token, d, { as_of: docHistory().as_of });
      return { status: res.status, body: await res.json<any>() };
    };
    expect((await bad((d) => (d.workouts = "nope"))).body.error).toBe("invalid_history");
    expect((await bad((d) => delete d.workouts[0].session_id))).toMatchObject({ status: 422, body: { error: "invalid_history" } });
    expect((await bad((d) => (d.workouts[1].exercises[0].sets[0].load_kg = "100"))).status).toBe(422);
    expect((await bad((d) => (d.recently_deleted[0].reason = "lost"))).status).toBe(422);
    expect((await bad((d) => (d.schema_version = "2.0"))).status).toBe(422);
    expect((await bad((d) => (d.as_of = "2026-12-10T00:00:00Z"))).body.error).toBe("metadata_mismatch");
    expect(await app.store.getHistoryDoc(account.accountId)).toBeNull();
  });

  it("needs the account to exist (the snapshot comes first)", async () => {
    const app = makeApp();
    const res = await uploadHistory(app, generateToken(), docHistory());
    expect(res.status).toBe(409);
  });
});

describe("list_workouts and get_workout", () => {
  it("asks for a sync when there is no history yet", async () => {
    const { client } = await setup({ history: false });
    const r = await callJson(client, "list_workouts");
    expect(r.isError).toBe(true);
    expect(r.text).toContain("Open the app to sync your full history.");
  });

  it("lists compact rows, newest first, in the user's units", async () => {
    const { client } = await setup();
    const r = await callJson(client, "list_workouts");
    expect(r.isError, r.text).toBe(false);
    expect(ids(r.body)).toEqual(["S_RUN", "S_LOWER", "S_IMPORTED"]);
    expect(r.body.workouts[1]).toEqual({
      session_id: "S_LOWER",
      date: "2026-12-08",
      name: "Lower A",
      gym: "Home garage",
      minutes: 58,
      exercises: ["Barbell Back Squat", "Bulgarian Split Squat"],
      sets: 4,
      source: "app",
    });
    expect(r.body.workouts[0].cardio).toBe("run 42 min 4.8 mi");
  });

  it("words machine resistance and climbs, hardest first within each kind", async () => {
    const { app, token, client } = await setup({ history: false });
    const doc = docHistory();
    const cardioWorkout = (session_id: string, local_date: string, cardio: unknown[]) => ({
      session_id, source: "app", started_at: `${local_date}T08:00:00-06:00`, local_date, exercises: [], cardio,
    });
    doc.workouts.push(
      cardioWorkout("S_ELLIPTICAL", "2026-12-01", [{ modality: "elliptical", duration_s: 1800, resistance: 8 }]),
      cardioWorkout("S_ROW", "2026-12-02", [{ modality: "row", duration_s: 1200, distance_m: 5000, resistance: 6 }]),
      cardioWorkout("S_CLIMB", "2026-12-03", [{
        modality: "climb", indoor: true, duration_s: 5400,
        climbs: [
          { kind: "rope", grade: "5.10c", scale: "yds", tries: 3, sent: 1 },
          { kind: "boulder", grade: "V4", scale: "v", tries: 5, sent: 2 },
          { kind: "boulder", grade: "V5", scale: "v", tries: 6, sent: 0 },
          { kind: "rope", grade: "5.9", scale: "yds", tries: 1, sent: 1 },
        ],
      }]),
      cardioWorkout("S_COLORS", "2026-12-04", [{
        modality: "climb", duration_s: 3600,
        climbs: [
          { kind: "boulder", grade: "Green", scale: "colors", rank: 2, tries: 2, sent: 2 },
          { kind: "boulder", grade: "Blue", scale: "colors", rank: 3, tries: 4, sent: 1 },
        ],
      }]),
    );
    expect((await uploadHistory(app, token, doc)).status).toBe(200);
    const rows = Object.fromEntries((await callJson(client, "list_workouts")).body.workouts.map((w: any) => [w.session_id, w]));
    expect(rows.S_ELLIPTICAL.cardio).toBe("elliptical 30 min level 8");
    expect(rows.S_ROW.cardio).toBe("row 20 min 5000 m damper 6");
    expect(rows.S_CLIMB.cardio).toBe("climb 90 min — boulders: V5 6 tries 0 sent, V4 5 tries 2 sent; ropes: 5.10c 3 tries 1 sent, 5.9 1 try 1 sent");
    expect(rows.S_COLORS.cardio).toBe("climb 60 min — boulders: Blue (3 of the gym's circuit) 4 tries 1 sent, Green (2 of the gym's circuit) 2 tries 2 sent");
    const climb = await callJson(client, "get_workout", { session_id: "S_CLIMB" });
    expect(climb.body.workout.cardio[0].climbs).toHaveLength(4);
  });

  it("rejects a history document with a climb sent more often than tried, or an unknown kind or scale", async () => {
    const { app, token } = await setup({ history: false });
    const withClimb = (climb: Record<string, unknown>) => {
      const d = docHistory();
      d.workouts[2].cardio = [{ modality: "climb", duration_s: 3600, climbs: [{ kind: "boulder", grade: "V3", scale: "v", tries: 2, sent: 1, ...climb }] }];
      return d;
    };
    expect((await uploadHistory(app, token, withClimb({}))).status).toBe(200);
    expect((await uploadHistory(app, token, withClimb({ sent: 3 }))).status).toBe(422);
    expect((await uploadHistory(app, token, withClimb({ kind: "sport" }))).status).toBe(422);
    expect((await uploadHistory(app, token, withClimb({ scale: "uiaa" }))).status).toBe(422);
  });

  it("filters by date, exercise, name and Recently deleted, and pages with a cursor", async () => {
    const { client } = await setup();
    expect(ids((await callJson(client, "list_workouts", { from: "2026-12-01", to: "2026-12-08" })).body)).toEqual(["S_LOWER"]);
    expect(ids((await callJson(client, "list_workouts", { exercise_id: "barbell_bench_press" })).body)).toEqual(["S_IMPORTED"]);
    expect(ids((await callJson(client, "list_workouts", { query: "lower" })).body)).toEqual(["S_LOWER"]);
    const all = await callJson(client, "list_workouts", { include_deleted: true });
    expect(ids(all.body)).toEqual(["S_RUN", "S_LOWER", "S_GONE", "S_IMPORTED"]);
    expect(all.body.workouts[2].deleted).toEqual({ at: "2026-12-05T09:00:00-06:00", by: "user" });

    const seen: string[] = [];
    let cursor: string | undefined;
    do {
      const page = await callJson(client, "list_workouts", { limit: 2, ...(cursor ? { cursor } : {}) });
      seen.push(...ids(page.body));
      cursor = page.body.next_cursor;
    } while (cursor);
    expect(seen).toEqual(["S_RUN", "S_LOWER", "S_IMPORTED"]);
    expect((await callJson(client, "list_workouts", { cursor: "garbage" })).isError).toBe(true);
  });

  it("returns one workout in full, with loads in the user's units and earlier versions", async () => {
    const { client } = await setup();
    const r = await callJson(client, "get_workout", { session_id: "S_LOWER" });
    expect(r.isError, r.text).toBe(false);
    expect(r.body.status).toBe("live");
    const w = r.body.workout;
    expect(w).toMatchObject({ session_id: "S_LOWER", gym: "Home garage", notes: "Felt strong", minutes: 58 });
    expect(w.exercises[0].sets[0]).toEqual({ reps: 5, load_kg: 100, load: "220.5 lb" });
    expect(w.exercises[1]).toMatchObject({ name: "Bulgarian Split Squat", substituted_for: "leg_press" });
    expect(w.cardio).toEqual([]);
    expect(r.body.trash).toHaveLength(1);
    expect(r.body.trash[0]).toMatchObject({ reason: "edited", workout: { name: "Lower" } });

    const run = await callJson(client, "get_workout", { session_id: "S_RUN" });
    expect(run.body.workout.cardio[0].distance).toBe("4.8 mi");
    const gone = await callJson(client, "get_workout", { session_id: "S_GONE" });
    expect(gone.body).toMatchObject({ status: "in Recently deleted", workout: { name: "Arms" }, trash: [] });
    expect((await callJson(client, "get_workout", { session_id: "nope" })).isError).toBe(true);
  });

  it("shows this chat's pending deletes, edits, restores and new workouts", async () => {
    const { client, phoneOutbox } = await setup();
    await callJson(client, "delete_workouts", { session_ids: ["S_RUN"] });
    await callJson(client, "update_workout", { session_id: "S_LOWER", changes: { name: "Lower A (heavy)" } });
    await callJson(client, "restore_workouts", { session_ids: ["S_GONE"] });
    const logged = await callJson(client, "log_workout", {
      started_at: "2026-12-10T05:00:00-06:00",
      cardio: [{ modality: "bike", duration_s: 1800 }],
    });
    expect(logged.isError, logged.text).toBe(false);
    const walk = await callJson(client, "log_workout", {
      started_at: "2026-12-09T05:00:00-06:00",
      cardio: [{ modality: "walk", indoor: true, duration_s: 1800, incline_pct: 12 }],
    });
    expect(walk.isError, walk.text).toBe(false);
    expect((await phoneOutbox()).at(-1).payload.history.sessions[0].cardio[0].incline_pct).toBe(12);
    const climbs = [{ kind: "boulder", grade: "V4", scale: "v", tries: 5, sent: 2 }, { kind: "rope", grade: "Blue", scale: "colors", rank: 3, tries: 1, sent: 1 }];
    const climbed = await callJson(client, "log_workout", {
      started_at: "2026-12-07T18:00:00-06:00",
      cardio: [{ modality: "climb", indoor: true, duration_s: 5400, climbs }, { modality: "elliptical", duration_s: 600, resistance: 8 }],
    });
    expect(climbed.isError, climbed.text).toBe(false);
    const logged2 = (await phoneOutbox()).at(-1).payload.history.sessions[0].cardio;
    expect(logged2[0].climbs).toEqual(climbs);
    expect(logged2[1].resistance).toBe(8);
    const badLog = (cardio: Record<string, unknown>) => callJson(client, "log_workout", { started_at: "2026-12-07T18:00:00-06:00", cardio: [cardio] });
    const climb = (c: Record<string, unknown>) => ({ modality: "climb", duration_s: 3600, climbs: [{ ...climbs[0], ...c }] });
    expect((await badLog(climb({ sent: 6 }))).text).toMatch(/sent \(6\) can't be more than tries \(5\)/);
    expect((await badLog(climb({ kind: "sport" }))).isError).toBe(true);
    expect((await badLog(climb({ scale: "uiaa" }))).isError).toBe(true);
    expect((await badLog({ modality: "run", duration_s: 600, resistance: 4 })).text).toMatch(/resistance is for .* \(not run\)/);
    expect((await badLog({ modality: "run", duration_s: 600, climbs })).text).toMatch(/climbs are for modality climb/);
    expect((await badLog({ modality: "row", duration_s: 600, resistance: 14 })).text).toMatch(/damper on a rower runs 1–10/);
    await callJson(client, "delete_workouts", { session_ids: [climbed.body.session_id] });
    await callJson(client, "delete_workouts", { session_ids: [walk.body.session_id] });

    const list = await callJson(client, "list_workouts", { include_deleted: true });
    expect(list.body.note).toMatch(/4 change\(s\) saved from chat/);
    const byId = Object.fromEntries(list.body.workouts.map((w: any) => [w.session_id, w]));
    expect(byId.S_RUN).toMatchObject({ pending: "deleted", deleted: { by: "assistant" } });
    expect(byId.S_LOWER).toMatchObject({ name: "Lower A (heavy)", pending: "edited" });
    expect(byId.S_GONE).toMatchObject({ pending: "restored" });
    expect(byId.S_GONE.deleted).toBeUndefined();
    expect(byId[logged.body.session_id]).toMatchObject({ date: "2026-12-10", source: "assistant", pending: "logged" });
    expect(ids(list.body)[0]).toBe(logged.body.session_id);

    const lower = await callJson(client, "get_workout", { session_id: "S_LOWER" });
    expect(lower.body.trash.map((t: any) => t.workout.name)).toEqual(["Lower A", "Lower"]);

    // A workout logged from chat that the phone hasn't picked up is removed outright.
    const del = await callJson(client, "delete_workouts", { session_ids: [logged.body.session_id] });
    expect(del.body.removed_before_sync).toHaveLength(1);
    expect((await phoneOutbox()).map((i: any) => i.kind)).toEqual(["workout_delete", "workout_update", "workout_restore"]);
  });
});

describe("pending overlay after the phone applied it", () => {
  it("doesn't apply a delete or an edit twice before the ack", async () => {
    const { app, token, client } = await setup();
    await callJson(client, "delete_workouts", { session_ids: ["S_RUN"] });
    await callJson(client, "update_workout", { session_id: "S_LOWER", changes: { name: "Lower A (heavy)" } });
    // The phone applies both and uploads its history, but hasn't acked yet.
    const doc = docHistory();
    const run = doc.workouts.splice(2, 1)[0];
    const before = structuredClone(doc.workouts[1]);
    doc.workouts[1].name = "Lower A (heavy)";
    doc.recently_deleted.unshift(
      { trash_id: "T4", reason: "deleted", deleted_at: "2026-12-10T06:01:00-06:00", deleted_by: "assistant", workout: run },
      { trash_id: "T3", reason: "edited", deleted_at: "2026-12-10T06:01:00-06:00", deleted_by: "assistant", workout: before },
    );
    doc.as_of = "2026-12-10T06:01:00-06:00";
    expect((await uploadHistory(app, token, doc)).status).toBe(200);

    const list = await callJson(client, "list_workouts", { include_deleted: true });
    expect(list.body.note).toBeUndefined();
    expect(ids(list.body).filter((id: string) => id === "S_RUN")).toHaveLength(1);
    const lower = await callJson(client, "get_workout", { session_id: "S_LOWER" });
    expect(lower.body.workout.name).toBe("Lower A (heavy)");
    expect(lower.body.trash.map((t: any) => t.trash_id)).toEqual(["T3", "T2"]);
  });
});

describe("workout writes, through the outbox", () => {
  it("update_workout queues the contract payload", async () => {
    const { client, only } = await setup();
    const exercises = [{ exercise_id: "barbell_back_squat", sets: [{ reps: 5, load_kg: 102.5 }] }];
    const r = await callJson(client, "update_workout", {
      session_id: "S_LOWER",
      changes: { name: "Lower A (heavy)", session_rpe: 9, gym_id: HOME_GYM, exercises },
    });
    expect(r.isError, r.text).toBe(false);
    expect(r.body.note).toMatch(UNDO);
    expect(await only("workout_update")).toEqual({
      session_id: "S_LOWER",
      changes: { name: "Lower A (heavy)", session_rpe: 9, gym_id: HOME_GYM, exercises },
    });
  });

  it("update_workout refuses bad changes and saves nothing", async () => {
    const { client, phoneOutbox } = await setup();
    const bad = await callJson(client, "update_workout", {
      session_id: "S_LOWER",
      changes: {
        gym_id: "nope",
        ended_at: "2026-12-08T17:00:00-06:00",
        exercises: [{ exercise_id: "made_up_press", substituted_for: "also_made_up", sets: [{ reps: 5 }] }],
      },
    });
    expect(bad.isError).toBe(true);
    expect(bad.text).toMatch(/Change not saved/);
    expect(bad.text).toMatch(/unknown gym "nope"/);
    expect(bad.text).toMatch(/unknown exercise "made_up_press"/);
    expect(bad.text).toMatch(/unknown exercise "also_made_up"/);
    expect(bad.text).toMatch(/ends before it starts/);
    expect((await callJson(client, "update_workout", { session_id: "S_GONE", changes: { name: "x" } })).text).toMatch(/restore_workouts first/);
    expect((await callJson(client, "update_workout", { session_id: "S_LOWER", changes: {} })).isError).toBe(true);
    expect(await phoneOutbox()).toEqual([]);
  });

  it("update_workout won't touch notes the user doesn't share", async () => {
    const { client } = await setup({ mutate: (s) => (s.sharing.notes = false) });
    const r = await callJson(client, "update_workout", { session_id: "S_LOWER", changes: { notes: "" } });
    expect(r.text).toMatch(/doesn't share workout notes/);
  });

  it("delete_workouts queues ids and checks them", async () => {
    const { client, only, phoneOutbox } = await setup();
    const tooMany = await callJson(client, "delete_workouts", { session_ids: Array.from({ length: 51 }, (_, i) => `S${i}`) });
    expect(tooMany.isError).toBe(true);
    const unknown = await callJson(client, "delete_workouts", { session_ids: ["S_RUN", "nope", "S_GONE"] });
    expect(unknown.text).toMatch(/no workout "nope"/);
    expect(unknown.text).toMatch(/S_GONE is already in Recently deleted/);
    expect(await phoneOutbox()).toEqual([]);

    const r = await callJson(client, "delete_workouts", { session_ids: ["S_RUN", "S_LOWER", "S_RUN"] });
    expect(r.isError, r.text).toBe(false);
    expect(r.body.deleted.map((d: any) => d.name)).toEqual(["Morning run", "Lower A"]);
    expect(r.body.note).toMatch(UNDO);
    expect(await only("workout_delete")).toEqual({ session_ids: ["S_RUN", "S_LOWER"] });
  });

  it("restore_workouts queues ids from Recently deleted", async () => {
    const { client, only } = await setup();
    expect((await callJson(client, "restore_workouts", { session_ids: ["S_RUN"] })).text).toMatch(/isn't in Recently deleted/);
    const r = await callJson(client, "restore_workouts", { session_ids: ["S_GONE", "S_LOWER"] });
    expect(r.isError, r.text).toBe(false);
    expect(r.body.restored[1].from).toMatch(/before the last edit/);
    expect(await only("workout_restore")).toEqual({ session_ids: ["S_GONE", "S_LOWER"] });
  });

  it("log_workout queues a history item from the assistant", async () => {
    const { client, only } = await setup();
    const session = {
      started_at: "2026-12-08T12:00:00-06:00",
      name: "Lunch pump",
      exercises: [{ exercise_id: "dumbbell_curl", sets: [{ reps: 12, load_kg: 12 }] }],
    };
    const r = await callJson(client, "log_workout", session);
    expect(r.isError, r.text).toBe(false);
    expect(r.body.session_id).toMatch(/^assistant:[0-9A-Z]{26}$/);
    expect(r.body.warnings.join(" ")).toMatch(/already has Lower A \(S_LOWER\) on 2026-12-08/);
    const p = await only("history");
    expect(Object.keys(p).sort()).toEqual(["created_at", "history", "import_id"]);
    expect(p.history).toEqual({ source: "assistant", sessions: [{ external_id: r.body.session_id, ...session }] });

    const future = await callJson(client, "log_workout", { ...session, started_at: "2026-12-12T12:00:00Z" });
    expect(future.text).toMatch(/in the future/);
    const unknown = await callJson(client, "log_workout", { ...session, exercises: [{ exercise_id: "nope", sets: [{ reps: 1 }] }] });
    expect(unknown.text).toMatch(/exercises\[0\]\.exercise_id: unknown exercise "nope"/);
    const withId = await callJson(client, "log_workout", { ...session, external_id: "x:1" });
    expect(withId.isError).toBe(true);
  });
});

describe("profile, constraints, notes, metrics, programs", () => {
  it("update_profile queues settings and refuses sharing", async () => {
    const { client, only, phoneOutbox } = await setup();
    const sharing = await callJson(client, "update_profile", { sharing: { notes: false } });
    expect(sharing.isError).toBe(true);
    expect((await callJson(client, "update_profile", { goals: {} })).text).toMatch(/Nothing to change/);
    expect((await callJson(client, "update_profile", { profile: { birth_year: 2025 } })).text).toMatch(/plausible birth year/);
    expect(await phoneOutbox()).toEqual([]);

    const r = await callJson(client, "update_profile", {
      units: { load: "kg" },
      profile: { birth_year: 1992, height_cm: 180 },
      goals: { primary: "hypertrophy", focus_muscles: ["rear_delts", "lats"] },
      schedule: { session_minutes: 45, preferred_days: ["mon", "thu"] },
    });
    expect(r.isError, r.text).toBe(false);
    expect(await only("settings")).toEqual({
      units: { load: "kg" },
      profile: { birth_year: 1992, height_cm: 180 },
      goals: { primary: "hypertrophy", focus_muscles: ["rear_delts", "lats"] },
      schedule: { session_minutes: 45, preferred_days: ["mon", "thu"] },
    });
    // Profile, goals and schedule apply to this chat right away; units wait for the phone.
    const ctx = await callJson(client, "get_training_context", { sections: [] });
    expect(ctx.body.schedule.session_minutes).toBe(45);
    expect(ctx.body.goals.primary).toBe("hypertrophy");
    expect(ctx.body.units.load).toBe("lb");
  });

  it("save_constraint creates, updates and removes, and validates", async () => {
    const { client, phoneOutbox } = await setup();
    const bad = await callJson(client, "save_constraint", {
      kind: "avoid_exercise",
      description: "x",
      exercise_ids: ["made_up"],
      since: "2026-12-10",
      until: "2026-12-01",
    });
    expect(bad.text).toMatch(/unknown exercise "made_up"/);
    expect(bad.text).toMatch(/until is before since/);
    expect((await callJson(client, "save_constraint", { kind: "injury", description: "x", muscles: ["elbows"] })).isError).toBe(true);
    expect((await callJson(client, "save_constraint", { description: "no kind" })).text).toMatch(/kind is required/);
    expect((await callJson(client, "save_constraint", { id: "nope", severity: "mild" })).text).toMatch(/Unknown constraint id "nope"/);
    expect(await phoneOutbox()).toEqual([]);

    const created = await callJson(client, "save_constraint", {
      kind: "injury",
      description: "Left knee sprain",
      muscles: ["quads"],
      exercise_ids: ["barbell_back_squat"],
      severity: "moderate",
      since: "2026-12-09",
    });
    expect(created.isError, created.text).toBe(false);
    const id = created.body.constraint_id;
    expect(id).toMatch(/^[0-9A-Z]{26}$/);
    const updated = await callJson(client, "save_constraint", { id, severity: "mild", until: "2026-12-31" });
    expect(updated.isError, updated.text).toBe(false);
    const removed = await callJson(client, "save_constraint", { id, remove: true });
    expect(removed.isError, removed.text).toBe(false);

    const payloads = (await phoneOutbox()).map((i: any) => [i.kind, i.payload]);
    const base = { id, kind: "injury", description: "Left knee sprain", muscles: ["quads"], exercise_ids: ["barbell_back_squat"], since: "2026-12-09" };
    expect(payloads).toEqual([
      ["constraint", { constraint: { ...base, severity: "moderate" } }],
      ["constraint", { constraint: { ...base, severity: "mild", until: "2026-12-31" } }],
      ["constraint", { remove_id: id }],
    ]);
  });

  it("a pending constraint blocks the exercise in the next plan", async () => {
    const { client } = await setup();
    const plan = {
      based_on_snapshot_id: SNAP,
      rationale: "Push day.",
      sessions: [
        {
          ref: "A",
          name: "Push",
          date: "2026-12-11",
          estimated_minutes: 45,
          encouragement: "Push day: the bench has been moving well, keep it smooth.",
          blocks: [{ type: "straight", exercises: [{ exercise_id: "barbell_bench_press", name: "Bench", sets: [{ count: 3, reps: 5, intensity: { rpe: 8 } }] }] }],
        },
      ],
    };
    const c = await callJson(client, "save_constraint", { kind: "avoid_exercise", description: "No barbell bench, wrist", exercise_ids: ["barbell_bench_press"] });
    expect(c.isError, c.text).toBe(false);
    const r = await callJson(client, "save_workout_plan", plan);
    expect(r.isError).toBe(true);
    expect(r.text).toMatch(/Barbell Bench Press conflicts with "No barbell bench, wrist"/);
    const ctx = await callJson(client, "get_training_context", { sections: [] });
    expect(ctx.body.constraints.map((x: any) => x.description)).toContain("No barbell bench, wrist");
    expect(ctx.body.note).toMatch(/constraints includes 1 change/);

    // Removing it (still pending) lifts the block.
    await callJson(client, "save_constraint", { id: c.body.constraint_id, remove: true });
    expect((await callJson(client, "save_workout_plan", plan)).isError).toBe(false);
  });

  it("hold exercises take time_s instead of reps; others don't", async () => {
    const { client } = await setup();
    const plan = (exercise_id: string, set: Record<string, unknown>) => ({
      based_on_snapshot_id: SNAP,
      rationale: "Shins.",
      sessions: [{ ref: "A", name: "Shins", date: "2026-12-11", estimated_minutes: 20, encouragement: `Short one today, ${exercise_id}: easy reps, good habits.`,
        blocks: [{ type: "straight", exercises: [{ exercise_id, name: "X", sets: [{ count: 2, intensity: { rpe: 7 }, ...set }] }] }] }],
    });
    const hold = await callJson(client, "save_workout_plan", plan("tibialis_raise", { time_s: 30 }));
    expect(hold.isError, hold.text).toBe(false);
    const squat = await callJson(client, "save_workout_plan", plan("barbell_back_squat", { time_s: 30 }));
    expect(squat.isError).toBe(true);
    expect(squat.text).toMatch(/can't be done as a hold/);
    const grip = await callJson(client, "save_workout_plan", plan("dumbbell_grip_hold", { reps: 10 }));
    expect(grip.text).toMatch(/measured in time/);
    const found = await callJson(client, "search_exercises", { query: "tibialis raise", gym_id: "any", limit: 1 });
    expect(found.body.results?.[0]?.hold ?? found.body.exercises?.[0]?.hold).toBe(true);
  });

  it("save_note adds and removes notes", async () => {
    const { client, phoneOutbox } = await setup();
    expect((await callJson(client, "save_note", { tags: ["pain"] })).text).toMatch(/text is required/);
    const r = await callJson(client, "save_note", { text: "Knee sore after squats", tags: ["pain"] });
    expect(r.isError, r.text).toBe(false);
    const id = r.body.note_id;
    const edited = await callJson(client, "save_note", { id, text: "Knee better" });
    expect(edited.isError, edited.text).toBe(false);
    await callJson(client, "save_note", { id, remove: true });
    expect((await callJson(client, "save_note", { id: "nope", remove: true })).isError).toBe(true);
    expect((await phoneOutbox()).map((i: any) => [i.kind, i.payload])).toEqual([
      ["note", { note: { id, date: "2026-12-10", text: "Knee sore after squats", tags: ["pain"] } }],
      ["note", { note: { id, date: "2026-12-10", text: "Knee better", tags: ["pain"] } }],
      ["note", { remove_id: id }],
    ]);
  });

  it("log_body_metrics queues metrics in range", async () => {
    const { client, only, phoneOutbox } = await setup();
    const bad = await callJson(client, "log_body_metrics", {
      metrics: [
        { type: "weight_kg", date: "2026-12-10", value: 450 },
        { type: "sleep_hours", date: "2026-12-11", value: 7 },
      ],
    });
    expect(bad.text).toMatch(/weight_kg 450 is outside 20–400/);
    expect(bad.text).toMatch(/2026-12-11 is in the future/);
    expect((await callJson(client, "log_body_metrics", { metrics: [{ type: "mood", date: "2026-12-10", value: 3 }] })).isError).toBe(true);
    expect(await phoneOutbox()).toEqual([]);
    const metrics = [
      { type: "weight_kg", date: "2026-12-10", value: 82.5 },
      { type: "resting_hr", date: "2026-12-10", value: 56 },
    ];
    expect((await callJson(client, "log_body_metrics", { metrics })).isError).toBe(false);
    expect(await only("body_metrics")).toEqual({ metrics });
  });

  it("list_body_metrics reads the phone's body history with pending changes on top", async () => {
    const app = makeApp();
    const token = generateToken();
    await uploadSnapshot(app, token, docSnapshot());
    const doc = docHistory();
    doc.schema_version = "1.1";
    doc.body_metrics = [
      { type: "weight_kg", date: "2026-12-09", value: 82, source: "manual" },
      { type: "weight_kg", date: "2026-12-08", value: 84.1, source: "manual" },
      { type: "chest_mm", date: "2026-12-08", value: 12, source: "manual" },
    ];
    expect((await uploadHistory(app, token, doc)).status).toBe(200);
    const client = await connect(app, token);
    await callJson(client, "delete_body_metrics", { metrics: [{ type: "weight_kg", date: "2026-12-08" }] });
    await callJson(client, "log_body_metrics", { metrics: [{ type: "weight_kg", date: "2026-12-10", value: 81.8 }] });
    const r = await callJson(client, "list_body_metrics", { type: "weight_kg" });
    expect(r.isError, r.text).toBe(false);
    expect(r.body.entries.map((e: any) => [e.date, e.value, e.pending ?? null])).toEqual([
      ["2026-12-10", 81.8, "logged"],
      ["2026-12-09", 82, null],
      ["2026-12-08", 84.1, "deleted"],
    ]);
    // An older app (or body data not shared) sends no body history.
    const { client: old } = await setup();
    expect((await callJson(old, "list_body_metrics", {})).body.note).toMatch(/hasn't sent body history/);
  });

  it("list_body_metrics keeps a day's values from different sources apart", async () => {
    const app = makeApp();
    const token = generateToken();
    await uploadSnapshot(app, token, docSnapshot());
    const doc = docHistory();
    doc.schema_version = "1.1";
    doc.body_metrics = [
      { type: "body_fat_pct", date: "2026-12-09", value: 22.9, source: "tape" },
      { type: "body_fat_pct", date: "2026-12-09", value: 18.7, source: "caliper" },
      { type: "weight_kg", date: "2026-12-09", value: 91.0, source: "user" },
      { type: "weight_kg", date: "2026-12-09", value: 91.4, source: "healthkit" },
      { type: "waist_cm", date: "2026-12-08", value: 97.5, source: "assistant" },
    ];
    expect((await uploadHistory(app, token, doc)).status).toBe(200);
    const client = await connect(app, token);
    const rows = async (type: string) =>
      (await callJson(client, "list_body_metrics", { type })).body.entries.map((e: any) => [e.date, e.value, e.source, e.pending ?? null]);
    expect(await rows("body_fat_pct")).toEqual([
      ["2026-12-09", 18.7, "caliper", null],
      ["2026-12-09", 22.9, "tape", null],
    ]);
    // A changed value replaces the user's; Health's stays beside it.
    await callJson(client, "update_body_metrics", { changes: [{ type: "weight_kg", date: "2026-12-09", value: 90.8 }] });
    expect(await rows("weight_kg")).toEqual([
      ["2026-12-09", 90.8, "assistant", "logged"],
      ["2026-12-09", 91.4, "healthkit", null],
    ]);
    // Moved: the old day shows it leaving.
    await callJson(client, "update_body_metrics", { changes: [{ type: "waist_cm", date: "2026-12-08", new_date: "2026-12-07" }] });
    expect(await rows("waist_cm")).toEqual([
      ["2026-12-08", 97.5, "assistant", "deleted"],
      ["2026-12-07", 97.5, "assistant", "logged"],
    ]);
  });

  it("update_body_metrics moves or changes a value in one step", async () => {
    const { client, only } = await setup();
    expect((await callJson(client, "update_body_metrics", { changes: [{ type: "weight_kg", date: "2026-12-08" }] })).text).toMatch(/give new_date, value or both/);
    expect((await callJson(client, "update_body_metrics", { changes: [{ type: "weight_kg", date: "2026-12-08", value: 900 }] })).text).toMatch(/outside/);
    const changes = [{ type: "weight_kg", date: "2026-12-08", new_date: "2026-12-09", value: 82.2 }];
    const r = await callJson(client, "update_body_metrics", { changes });
    expect(r.isError, r.text).toBe(false);
    expect(await only("body_metrics_update")).toEqual({ changes });
  });

  it("delete_body_metrics queues the values to delete", async () => {
    const { client, only, phoneOutbox } = await setup();
    expect((await callJson(client, "delete_body_metrics", { metrics: [{ type: "weight_kg", date: "2026-12-11" }] })).text).toMatch(/is in the future/);
    expect((await callJson(client, "delete_body_metrics", { metrics: [{ type: "mood", date: "2026-12-10" }] })).isError).toBe(true);
    expect(await phoneOutbox()).toEqual([]);
    const metrics = [{ type: "weight_kg", date: "2026-12-10" }];
    const r = await callJson(client, "delete_body_metrics", { metrics });
    expect(r.isError, r.text).toBe(false);
    expect(await only("body_metrics_delete")).toEqual({ metrics });
  });

  it("respond_to_program checks the program id", async () => {
    const { client, only } = await setup();
    expect((await callJson(client, "respond_to_program", { program_id: "nope", action: "accept" })).text).toMatch(/Known programs: prog_7/);
    const r = await callJson(client, "respond_to_program", { program_id: "prog_7", action: "decline" });
    expect(r.isError, r.text).toBe(false);
    expect(await only("program_response")).toEqual({ program_id: "prog_7", action: "decline" });
  });
});

describe("history doc lifetime", () => {
  it("goes with the account, on delete and on expiry", async () => {
    const { app, token, account } = await setup();
    expect(await app.store.getHistoryDoc(account.accountId)).not.toBeNull();
    const del = await app.fetch("/api/account", { method: "DELETE", headers: { authorization: `Bearer ${token}` } });
    expect(del.status).toBe(200);
    expect(await app.store.getHistoryDoc(account.accountId)).toBeNull();

    const other = await setup();
    expect(await expireAccounts(other.app.store, new Date("2027-04-01T00:00:00Z"))).toBe(1);
    expect(await other.app.store.getHistoryDoc(other.account.accountId)).toBeNull();
  });
});

describe("climb difficulty", () => {
  it("reads the phone's typographic minus in YDS −/+ grades", async () => {
    const { climbDifficulty } = await import("../src/history");
    const minus = climbDifficulty({ grade: "5.10−", scale: "ydspm" });
    const plain = climbDifficulty({ grade: "5.10", scale: "ydspm" });
    const plus = climbDifficulty({ grade: "5.10+", scale: "ydspm" });
    expect(minus).toBeLessThan(plain);
    expect(plain).toBeLessThan(plus);
    expect(climbDifficulty({ grade: "V2–V4", scale: "vrange" })).toBe(4);
  });
});

describe("body-fat scans", () => {
  async function withBody(entries: Record<string, unknown>[]) {
    const app = makeApp();
    const token = generateToken();
    await uploadSnapshot(app, token, docSnapshot());
    const doc = docHistory();
    doc.schema_version = "1.1";
    doc.body_metrics = entries;
    expect((await uploadHistory(app, token, doc)).status).toBe(200);
    return { client: await connect(app, token) };
  }
  const rows = async (client: any) =>
    (await callJson(client, "list_body_metrics", { type: "body_fat_pct" })).body.entries.map((e: any) => [e.date, e.value, e.source, e.corrected ?? null, e.pending ?? null]);

  it("logs a scan beside the day's estimates, and reads corrected values", async () => {
    const { client } = await withBody([
      { type: "body_fat_pct", date: "2026-12-09", value: 22.4, source: "tape", corrected: 21 },
      { type: "body_fat_pct", date: "2026-12-09", value: 18.2, source: "caliper", corrected: 21 },
    ]);
    expect((await callJson(client, "log_body_metrics", { metrics: [{ type: "weight_kg", date: "2026-12-09", value: 80, scan: "dexa" }] })).text).toMatch(/scan goes only with body_fat_pct/);
    expect((await callJson(client, "log_body_metrics", { metrics: [{ type: "body_fat_pct", date: "2026-12-09", value: 21, scan: "mri" }] })).isError).toBe(true);
    const r = await callJson(client, "log_body_metrics", { metrics: [{ type: "body_fat_pct", date: "2026-12-09", value: 21, scan: "dexa" }] });
    expect(r.isError, r.text).toBe(false);
    expect(await rows(client)).toEqual([
      ["2026-12-09", 18.2, "caliper", 21, null],
      ["2026-12-09", 21, "dexa", null, "logged"],
      ["2026-12-09", 22.4, "tape", 21, null],
    ]);
  });

  it("changes or deletes one source of a day's body fat", async () => {
    const { client } = await withBody([
      { type: "body_fat_pct", date: "2026-12-09", value: 21, source: "dexa" },
      { type: "body_fat_pct", date: "2026-12-09", value: 22.4, source: "tape" },
      { type: "body_fat_pct", date: "2026-12-08", value: 20, source: "bod_pod" },
    ]);
    await callJson(client, "update_body_metrics", { changes: [{ type: "body_fat_pct", date: "2026-12-09", value: 20.8, source: "dexa" }] });
    await callJson(client, "delete_body_metrics", { metrics: [{ type: "body_fat_pct", date: "2026-12-08", source: "bod_pod" }] });
    expect(await rows(client)).toEqual([
      ["2026-12-09", 20.8, "dexa", null, "logged"],
      ["2026-12-09", 22.4, "tape", null, null],
      ["2026-12-08", 20, "bod_pod", null, "deleted"],
    ]);
  });

  it("takes the seven caliper sites", async () => {
    const { client } = await withBody([]);
    const r = await callJson(client, "log_body_metrics", { metrics: [{ type: "midaxillary_mm", date: "2026-12-09", value: 14 }, { type: "subscapular_mm", date: "2026-12-09", value: 16 }] });
    expect(r.isError, r.text).toBe(false);
  });
});
