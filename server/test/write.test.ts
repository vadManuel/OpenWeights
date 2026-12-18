import { describe, expect, it } from "vitest";
import { open, openAccount } from "../src/crypto";
import { decodeImport } from "../src/importlink";
import { callJson, connect, docSnapshot, generateToken, makeApp, uploadSnapshot } from "./helpers";

const HOME = "01JF2A0000HOMEGYM0000000000";
const WORK = "01JF2A0000WORKGYM0000000000";
const SNAP = "01JF3Q8Z7K2M4N5P6R7S8T9V0W";

async function setup(mutate?: (snap: Record<string, any>) => void) {
  const app = makeApp(); // now = 2026-12-10 12:00Z, Thursday in America/Chicago
  const token = generateToken();
  const snap = docSnapshot();
  mutate?.(snap);
  await uploadSnapshot(app, token, snap);
  const client = await connect(app, token);
  const account = (await openAccount(token))!;
  const phoneOutbox = async () => {
    const res = await app.fetch("/api/outbox", { headers: { authorization: `Bearer ${token}` } });
    const { items } = await res.json<any>();
    return Promise.all(items.map(async (i: any) => ({ ...i, payload: await open(account, i.kind, i.id, i.envelope) })));
  };
  return { app, token, client, snap, account, phoneOutbox };
}

const set = (count: number, reps: number | [number, number], rpe = 8) => ({ count, reps, intensity: { rpe } });

let lineNo = 0;
/** A new line of encouragement each time, as the server requires (#20). */
const line = () => `Workout ${++lineNo}: your chest is fresh, so press with intent today.`;

function upperPlan(overrides: Record<string, any> = {}) {
  return {
    based_on_snapshot_id: SNAP,
    rationale: "Quads are still recovering, so an upper day. Chest is fresh.",
    sessions: [
      {
        ref: "A",
        name: "Upper B",
        date: "2026-12-11",
        gym_id: WORK,
        estimated_minutes: 60,
        encouragement: line(),
        warmup: "auto",
        blocks: [
          {
            type: "straight",
            exercises: [
              {
                exercise_id: "incline_dumbbell_press",
                name: "Incline Dumbbell Press",
                sets: [
                  { count: 1, kind: "top", reps: 6, intensity: { rpe: 8 } },
                  { count: 3, kind: "backoff", reps: 8, intensity: { pct_of_top: 0.88 } },
                ],
                rest_s: 150,
              },
            ],
          },
          {
            type: "superset",
            exercises: [
              { exercise_id: "chest_supported_row", name: "Chest-Supported Dumbbell Row", sets: [set(3, [8, 10])] },
              { exercise_id: "face_pull", name: "Face Pull", sets: [set(3, [12, 15], 9)] },
            ],
          },
          {
            type: "cardio",
            modality: "row",
            indoor: true,
            segments: [
              { kind: "warmup", duration_s: 120, target: { zone: 1 } },
              { kind: "repeat", times: 4, segments: [{ kind: "work", duration_s: 60, target: { zone: 4 } }, { kind: "recover", duration_s: 90, target: { zone: 2 } }] },
            ],
          },
        ],
      },
    ],
    ...overrides,
  };
}

function withBlocks(blocks: any[], session: Record<string, any> = {}) {
  const p = upperPlan();
  p.sessions[0] = { ...p.sessions[0]!, blocks, ...session } as any;
  return p;
}

describe("tool schemas", () => {
  it("are inlined JSON Schema without $ref", async () => {
    const { client } = await setup();
    const { tools } = await client.listTools();
    for (const t of tools) expect(JSON.stringify(t.inputSchema)).not.toContain("$ref");
    const plan = tools.find((t) => t.name === "save_workout_plan")!;
    expect(JSON.stringify(plan.inputSchema).length).toBeLessThan(40_000);
  });
});

describe("custom copies and warm-up pairs (#6)", () => {
  const custom = (id: string, name: string) => ({
    id, name, pattern: "mobility", measure: "reps", primary_muscles: ["glutes"], equipment: [], instructions: "Swing.",
  });
  const warmup = (ids: string[]) => ids.map((id) => ({
    type: "straight",
    phase: "warmup",
    exercises: [{ exercise_id: id, name: id, sets: [{ count: 1, kind: "working", reps: 10, intensity: { rpe: 5 } }] }],
  }));

  it("refuses a custom exercise with a catalog exercise's name, and names the catalog id", async () => {
    const { client } = await setup();
    const plan = withBlocks(warmup(["custom:leg_swing_both", "lateral_leg_swing"]));
    (plan as any).new_exercises = [custom("custom:leg_swing_both", "Leg Swings (front and side)")];
    const res = await callJson(client, "save_workout_plan", plan);
    expect(res.isError).toBe(true);
    expect(res.text).toContain("already in the catalog as leg_swing");
  });

  it("warns when only the id looks like a catalog exercise", async () => {
    const { client } = await setup();
    const plan = withBlocks(warmup(["custom:tibialis_raise"]));
    (plan as any).new_exercises = [{ ...custom("custom:tibialis_raise", "Toe-Up Wall Lean"), pattern: "other", primary_muscles: ["calves"] }];
    const res = await callJson(client, "save_workout_plan", plan);
    expect(res.isError, res.text).toBe(false);
    expect(JSON.stringify(res.body.warnings)).toContain("looks like the catalog's tibialis_raise");
    expect(JSON.stringify(res.body.warnings)).toContain("timed hold");
  });

  it("warns about one leg-swing direction without the other", async () => {
    const { client } = await setup();
    const one = await callJson(client, "save_workout_plan", withBlocks(warmup(["leg_swing"])));
    expect(one.isError, one.text).toBe(false);
    expect(JSON.stringify(one.body.warnings)).toContain("leg_swing without lateral_leg_swing");
    const both = await callJson(client, "save_workout_plan", withBlocks(warmup(["leg_swing", "lateral_leg_swing"])));
    expect(JSON.stringify(both.body.warnings ?? [])).not.toContain("lateral_leg_swing");
  });
});

describe("save_workout_plan", () => {
  it("takes a treadmill incline per cardio segment, beside the target", async () => {
    const { client, phoneOutbox } = await setup();
    const walk = { type: "cardio", modality: "walk", indoor: true,
      segments: [{ kind: "steady", duration_s: 1800, target: { zone: 2 }, incline_pct: 12 }] };
    const res = await callJson(client, "save_workout_plan", withBlocks([walk]));
    expect(res.isError, res.text).toBe(false);
    expect((await phoneOutbox())[0].payload.plan.sessions[0].blocks[0].segments[0].incline_pct).toBe(12);
    const steep = await callJson(client, "save_workout_plan", withBlocks([{ ...walk, segments: [{ ...walk.segments[0], incline_pct: 60 }] }]));
    expect(steep.isError).toBe(true);
  });

  it("takes a machine resistance on elliptical, bike, stair, row and ski erg blocks only", async () => {
    const { client, phoneOutbox } = await setup();
    const block = (modality: string, resistance: number, extra: Record<string, unknown> = {}) => ({
      type: "cardio", modality, indoor: true, resistance, segments: [{ kind: "steady", duration_s: 1200, target: { zone: 2 } }], ...extra,
    });
    const ok = await callJson(client, "save_workout_plan", withBlocks([block("elliptical", 8), block("row", 6)]));
    expect(ok.isError, ok.text).toBe(false);
    const blocks = (await phoneOutbox())[0].payload.plan.sessions[0].blocks;
    expect(blocks.map((b: any) => b.resistance)).toEqual([8, 6]);

    const run = await callJson(client, "save_workout_plan", withBlocks([block("run", 5)]));
    expect(run.isError).toBe(true);
    expect(run.text).toMatch(/resistance is for elliptical, bike, stair, row, ski_erg \(not run\)/);
    expect(run.text).toMatch(/at sessions\[0\]\.blocks\[0\]/);
    const climb = await callJson(client, "save_workout_plan", withBlocks([block("climb", 3)]));
    expect(climb.text).toMatch(/not climb/);
    const damper = await callJson(client, "save_workout_plan", withBlocks([block("ski_erg", 12)]));
    expect(damper.text).toMatch(/damper on a ski erg runs 1–10/);
    const outdoors = await callJson(client, "save_workout_plan", withBlocks([block("bike", 8, { indoor: false })]));
    expect(outdoors.text).toMatch(/indoor bike/);
    const lifting = withBlocks([{ ...(upperPlan().sessions[0]!.blocks[0] as any), resistance: 4 }]);
    expect((await callJson(client, "save_workout_plan", lifting)).text).toMatch(/resistance is for cardio blocks/);
  });

  it("saves a valid plan to the encrypted outbox for the phone", async () => {
    const { client, phoneOutbox } = await setup();
    const res = await callJson(client, "save_workout_plan", upperPlan());
    expect(res.isError, res.text).toBe(false);
    expect(res.body.status).toBe("saved");
    expect(res.body.sessions[0].gym).toBe("Work gym");
    const items = await phoneOutbox();
    expect(items).toHaveLength(1);
    expect(items[0].kind).toBe("plan");
    expect(items[0].payload.plan_id).toBe(res.body.plan_id);
    expect(items[0].payload.plan.sessions[0].name).toBe("Upper B");
  });

  it("rejects structural mistakes with paths the assistant can fix", async () => {
    const { client } = await setup();
    const both = withBlocks([
      { type: "straight", exercises: [{ exercise_id: "dumbbell_curl", name: "Dumbbell Curl", sets: [{ count: 3, reps: 10, intensity: { rpe: 8, load: 30 } }] }] },
    ]);
    const r1 = await callJson(client, "save_workout_plan", both);
    expect(r1.isError).toBe(true);
    expect(r1.text).toMatch(/exactly one of rpe, pct_e1rm, pct_of_top, load \(got rpe and load\)/);
    expect(r1.text).toMatch(/at sessions\[0\]\.blocks\[0\]\.exercises\[0\]\.sets\[0\]\.intensity/);

    const amrap = withBlocks([
      { type: "circuit", format: "amrap", exercises: [{ exercise_id: "push_up", name: "Push-Up", sets: [set(1, 10)] }] },
    ]);
    const r2 = await callJson(client, "save_workout_plan", amrap);
    expect(r2.isError).toBe(true);
    expect(r2.text).toMatch(/amrap needs time_cap_s/);

    const typo = withBlocks([{ type: "straight", exercises: [{ exercise_name: "x", name: "x", sets: [set(1, 5)] }] }]);
    const r3 = await callJson(client, "save_workout_plan", typo);
    expect(r3.isError).toBe(true);
  });

  it("rejects unknown exercises and ones the gym can't do", async () => {
    const { client } = await setup();
    const unknown = withBlocks([{ type: "straight", exercises: [{ exercise_id: "made_up_press", name: "X", sets: [set(3, 8)] }] }]);
    const r1 = await callJson(client, "save_workout_plan", unknown);
    expect(r1.isError).toBe(true);
    expect(r1.text).toMatch(/unknown exercise "made_up_press"/);

    const legPressAtHome = withBlocks([{ type: "straight", exercises: [{ exercise_id: "leg_press", name: "Leg Press", sets: [set(3, 10)] }] }], { gym_id: HOME });
    const r2 = await callJson(client, "save_workout_plan", legPressAtHome);
    expect(r2.isError).toBe(true);
    expect(r2.text).toMatch(/Home garage can't do Leg Press \(needs leg_press\)/);

    const withAlternate = withBlocks(
      [{ type: "straight", exercises: [{ exercise_id: "leg_press", name: "Leg Press", alternates: ["goblet_squat"], sets: [set(3, 10)] }] }],
      { gym_id: HOME },
    );
    const r3 = await callJson(client, "save_workout_plan", withAlternate);
    expect(r3.isError, r3.text).toBe(false);
    expect(r3.body.warnings.join(" ")).toMatch(/will use the alternate Goblet Squat/);
  });

  it("checks sets against how the exercise is measured", async () => {
    const { client } = await setup();
    const plankReps = withBlocks([{ type: "straight", exercises: [{ exercise_id: "plank", name: "Plank", sets: [set(3, 10)] }] }]);
    const r1 = await callJson(client, "save_workout_plan", plankReps);
    expect(r1.isError).toBe(true);
    expect(r1.text).toMatch(/measured in time: set time_s/);

    const backoffOnly = withBlocks([
      { type: "straight", exercises: [{ exercise_id: "barbell_bench_press", name: "Bench", sets: [{ count: 3, reps: 8, intensity: { pct_of_top: 0.9 } }] }] },
    ]);
    const r2 = await callJson(client, "save_workout_plan", backoffOnly);
    expect(r2.text).toMatch(/pct_of_top needs an earlier set group with kind "top"/);
  });

  it("enforces constraints: avoid lists block, mild injuries warn", async () => {
    const { client } = await setup((s) => {
      s.constraints.push({ kind: "avoid_exercise", description: "No dips, elbow", exercise_ids: ["chest_dip"] });
    });
    const dips = withBlocks([{ type: "straight", exercises: [{ exercise_id: "chest_dip", name: "Dip", sets: [set(3, 8)] }] }]);
    const r1 = await callJson(client, "save_workout_plan", dips);
    expect(r1.isError).toBe(true);
    expect(r1.text).toMatch(/conflicts with "No dips, elbow"/);

    const ohp = withBlocks([{ type: "straight", exercises: [{ exercise_id: "dumbbell_shoulder_press", name: "DB Press", sets: [set(3, 8)] }] }]);
    const r2 = await callJson(client, "save_workout_plan", ohp);
    expect(r2.isError, r2.text).toBe(false);
    expect(r2.body.warnings.join(" ")).toMatch(/shoulder impingement/);
  });

  it("doesn't flag stretches for an area a constraint covers, only ones it names", async () => {
    const { client } = await setup((s) => {
      s.constraints.push({ kind: "injury", description: "Tight hips: stretch daily", muscles: ["glutes", "hamstrings"], severity: "mild" });
      s.constraints.push({ kind: "avoid_exercise", description: "No deep hip rotation", exercise_ids: ["lying_crossover"] });
      s.recovery = [{ muscle: "hamstrings", recovery_pct: 20, last_trained: "2026-12-09", hard_sets_7d: 12 }];
    });
    const hold = (id: string, name: string) => ({ exercise_id: id, name, sets: [{ count: 3, time_s: 40, intensity: { bodyweight: true } }] });
    const stretch = withBlocks([{ type: "straight", exercises: [hold("lying_glute", "Lying Glute")] }, { type: "straight", exercises: [hold("90_90_hamstring", "90/90 Hamstring")] }]);
    const r1 = await callJson(client, "save_workout_plan", stretch);
    expect(r1.isError, r1.text).toBe(false);
    expect((r1.body.warnings ?? []).join(" ")).not.toMatch(/conflicts with|recovered/);
    const named = withBlocks([{ type: "straight", exercises: [hold("lying_crossover", "Lying Crossover")] }]);
    const r2 = await callJson(client, "save_workout_plan", named);
    expect(r2.isError).toBe(true);
    expect(r2.text).toMatch(/conflicts with "No deep hip rotation"/);
  });

  it("warns about poor recovery, long sessions, stale data, and long text", async () => {
    const { client } = await setup((s) => {
      s.recovery = [{ muscle: "quads", recovery_pct: 30, last_trained: "2026-12-09", hard_sets_7d: 12 }];
    });
    const legs = upperPlan({
      based_on_snapshot_id: "OLDER",
      rationale: "x".repeat(700),
    });
    legs.sessions[0]!.estimated_minutes = 95;
    legs.sessions[0]!.blocks = [
      { type: "straight", exercises: [{ exercise_id: "barbell_back_squat", name: "Squat", sets: [set(4, 5)] }] } as any,
    ];
    const r = await callJson(client, "save_workout_plan", legs);
    expect(r.isError, r.text).toBe(false);
    const w = r.body.warnings.join("\n");
    expect(w).toMatch(/4 hard sets for quads, which is only 30% recovered/);
    expect(w).toMatch(/95 min is well over the user's usual 60 min/);
    expect(w).toMatch(/latest data is 01JF3Q8Z/);
    expect(w).toMatch(/rationale: shortened to 600/);
  });

  it("replaces pending plans it supersedes", async () => {
    const { client, phoneOutbox } = await setup();
    const first = await callJson(client, "save_workout_plan", upperPlan());
    const second = await callJson(client, "save_workout_plan", upperPlan({ supersedes: [first.body.plan_id] }));
    expect(second.body.replaced).toEqual([first.body.plan_id]);
    const items = await phoneOutbox();
    expect(items.map((i: any) => i.id)).toEqual([second.body.plan_id]);
  });
});

describe("double progression", () => {
  it("warns when double has no rep range to climb", async () => {
    const { client } = await setup();
    const press = (reps: number | [number, number]) => withBlocks([{ type: "straight", exercises: [{
      exercise_id: "incline_dumbbell_press", name: "Incline Dumbbell Press", progression: "double",
      sets: [{ count: 3, reps, intensity: { load: 40 } }] }] }]);
    const exact = await callJson(client, "save_workout_plan", press(10));
    expect(exact.isError, exact.text).toBe(false);
    expect(JSON.stringify(exact.body.warnings)).toContain("progression double needs a rep range");
    const range = await callJson(client, "save_workout_plan", press([10, 12]));
    expect(range.isError, range.text).toBe(false);
    expect(JSON.stringify(range.body.warnings ?? [])).not.toContain("progression double");
  });
});

describe("gyms", () => {
  it("creates a gym from a preset and plans against it in the same chat", async () => {
    const { client, phoneOutbox } = await setup();
    const g = await callJson(client, "save_gym", {
      name: "Hotel",
      preset: "hotel_gym",
      weights: { dumbbells: { min: 5, max: 40, step: 5 } },
      temporary_until: "2026-12-14",
    });
    expect(g.isError, g.text).toBe(false);
    const hotel = g.body.gym_id;
    expect(g.body.gym.items).toContain("dumbbells");
    expect(g.body.gym.weights.dumbbells.max).toBe(40);

    const ctx = await callJson(client, "get_training_context", { sections: [] });
    expect(ctx.body.note).toMatch(/1 change\(s\) saved from chat/);
    expect(ctx.body.gyms.gyms.map((x: any) => x.name)).toContain("Hotel");

    const search = await callJson(client, "search_exercises", { gym_id: hotel, muscles: ["chest"], limit: 50 });
    const ids = search.body.exercises.map((e: any) => e.id);
    expect(ids).toContain("dumbbell_bench_press");
    expect(ids).not.toContain("barbell_bench_press");

    const plan = withBlocks([{ type: "straight", exercises: [{ exercise_id: "dumbbell_bench_press", name: "DB Bench", sets: [set(3, 10)] }] }], { gym_id: hotel });
    expect((await callJson(client, "save_workout_plan", plan)).isError).toBe(false);

    const items = await phoneOutbox();
    expect(items.map((i: any) => i.kind)).toEqual(["gym", "plan"]);
    expect(items[0].payload).toMatchObject({ created: true, gym_id: hotel });
  });

  it("updates with add_items and doesn't duplicate once the phone has the change", async () => {
    const { app, token, client, snap } = await setup();
    const g = await callJson(client, "save_gym", { id: HOME, add_items: ["dip_station"] });
    expect(g.body.gym.items).toContain("dip_station");
    expect(g.body.gym.items).toContain("barbell");

    const created = await callJson(client, "save_gym", { name: "Park", preset: "outdoor_park" });
    // Phone applies both and uploads a new snapshot, but hasn't acked yet.
    snap.gyms.gyms[0].items.push("dip_station");
    snap.gyms.gyms.push({ id: created.body.gym_id, name: "Park", items: ["pull_up_bar", "dip_station", "outdoor_running"] });
    snap.snapshot_id = "SNAP2";
    await uploadSnapshot(app, token, snap);
    const ctx = await callJson(client, "get_training_context", { sections: [] });
    const names = ctx.body.gyms.gyms.map((x: any) => x.name);
    expect(names.filter((n: string) => n === "Park")).toHaveLength(1);
  });

  it("refuses unsafe or invalid changes", async () => {
    const { client } = await setup();
    expect((await callJson(client, "save_gym", { id: HOME, archive: true })).text).toMatch(/can't archive the default gym/);
    expect((await callJson(client, "save_gym", { id: "nope", add_items: ["bench"] })).text).toMatch(/unknown gym id "nope"/);
    expect((await callJson(client, "save_gym", { id: "new:hotel", name: "Hotel" })).text).toMatch(/only for prepare_import/);
    expect((await callJson(client, "save_gym", { name: "X", preset: "castle" })).text).toMatch(/unknown preset "castle"/);
    expect((await callJson(client, "save_gym", { add_items: ["flux_capacitor"], id: HOME })).isError).toBe(true);
  });
});

describe("prepare_import", () => {
  it("returns a link carrying a new gym and a plan that uses it, and stores nothing", async () => {
    const { client, phoneOutbox } = await setup();
    const plan = withBlocks([{ type: "straight", exercises: [{ exercise_id: "goblet_squat", name: "Goblet Squat", sets: [set(3, 12)] }] }], { gym_id: "new:hotel" });
    const r = await callJson(client, "prepare_import", {
      gyms: [{ id: "new:hotel", name: "Hotel", preset: "hotel_gym" }],
      plan,
    });
    expect(r.isError, r.text).toBe(false);
    expect(r.body.import_url).toMatch(/^https:\/\/openweights\.test\/import#v1\./);
    expect(r.body.summary.sessions[0].gym).toBe("Hotel");
    const payload: any = await decodeImport(r.body.import_url.split("#")[1]);
    expect(payload.gyms[0].id).toBe("new:hotel");
    expect(payload.plan.sessions[0].blocks[0].exercises[0].exercise_id).toBe("goblet_squat");
    expect(await phoneOutbox()).toHaveLength(0);
  });

  it("validates like the save tools", async () => {
    const { client } = await setup();
    const noId = await callJson(client, "prepare_import", { gyms: [{ name: "Hotel", preset: "hotel_gym" }] });
    expect(noId.text).toMatch(/new gyms need an id like "new:hotel"/);
    const bad = withBlocks([{ type: "straight", exercises: [{ exercise_id: "leg_press", name: "Leg Press", sets: [set(3, 10)] }] }], { gym_id: HOME });
    const r = await callJson(client, "prepare_import", { plan: bad });
    expect(r.isError).toBe(true);
    expect(r.text).toMatch(/plan\.sessions\[0\]\.blocks\[0\]\.exercises\[0\]\.exercise_id: Home garage can't do Leg Press/);
  });

  it("serves a landing page for the link", async () => {
    const { app } = await setup();
    const res = await app.fetch("/import");
    expect(res.status).toBe(200);
    expect(await res.text()).toMatch(/Open this in OpenWeights/);
  });
});

describe("programs and plan management", () => {
  const program = () => ({
    based_on_snapshot_id: SNAP,
    name: "Winter strength block",
    intent: "Upper/lower, four days, RPE-driven progression with a deload in week 4.",
    start_date: "2026-12-14",
    split: "Upper/Lower, 4x/week",
    days: ["mon", "tue", "thu", "fri"],
    templates: [
      { ref: "UA", name: "Upper A", estimated_minutes: 60, blocks: [{ type: "straight", exercises: [{ exercise_id: "barbell_bench_press", name: "Bench", sets: [set(4, 5)] }] }] },
      { ref: "LA", name: "Lower A", estimated_minutes: 60, blocks: [{ type: "straight", exercises: [{ exercise_id: "barbell_back_squat", name: "Squat", sets: [set(4, 5)] }] }] },
    ],
    rotation: ["UA", "LA", "UA", "LA"],
    weeks: [
      { week: 1, phase: "accumulation", encouragement: [line(), line(), line(), line()] },
      { week: 2, phase: "accumulation", rpe_offset: 0.5, encouragement: [line(), line(), line(), line()] },
      { week: 3, phase: "intensification", rpe_offset: 1, encouragement: [line(), line(), line(), line()] },
      { week: 4, phase: "deload", rpe_offset: -2, volume_scale: 0.5, encouragement: [line(), line(), line(), line()] },
    ],
  });

  it("takes cardio that grows: week cardio_scale and auto blocks with a ceiling", async () => {
    const { client } = await setup();
    const run = (extra: Record<string, unknown>) => ({
      type: "cardio", modality: "run", indoor: true, progression: "auto", ...extra,
      segments: [{ kind: "repeat", times: 7, segments: [
        { kind: "recover", duration_s: 60, target: { rpe: 3 } }, { kind: "work", duration_s: 120, target: { zone: 2 } }] }],
    });
    const withRun = (block: Record<string, unknown>) => {
      const p: any = program();
      p.templates[1].blocks.push(block);
      p.weeks[3].cardio_scale = 0.7;
      return p;
    };
    const capped = await callJson(client, "save_program", withRun(run({ max_minutes: 30 })));
    expect(capped.isError, capped.text).toBe(false);
    expect(JSON.stringify(capped.body.warnings ?? [])).not.toContain("set a ceiling");
    const open = await callJson(client, "save_program", withRun(run({})));
    expect(open.isError, open.text).toBe(false);
    expect(JSON.stringify(open.body.warnings)).toContain("set a ceiling");
    const onLifts: any = program();
    onLifts.templates[0].blocks[0].progression = "auto";
    expect((await callJson(client, "save_program", onLifts)).text).toMatch(/are for cardio blocks/);
  });

  it("saves a program and rejects bad structure", async () => {
    const { client, phoneOutbox } = await setup();
    const ok = await callJson(client, "save_program", program());
    expect(ok.isError, ok.text).toBe(false);
    expect(ok.body.weeks).toBe(4);
    expect((await phoneOutbox())[0].kind).toBe("program");

    const badRef = { ...program(), rotation: ["UA", "XX"] };
    expect((await callJson(client, "save_program", badRef)).text).toMatch(/"XX" is not a template ref/);
    const badWeeks = { ...program(), weeks: [{ week: 2, phase: "accumulation", encouragement: [line(), line(), line(), line()] }] };
    expect((await callJson(client, "save_program", badWeeks)).text).toMatch(/numbered 1, 2, 3/);
    const short = program();
    short.weeks[0]!.encouragement = [line()];
    expect((await callJson(client, "save_program", short)).text).toMatch(/week 1 has 1 lines of encouragement for 4 workouts/);
    const longName = { ...program(), name: "Winter strength block for the wedding" };
    expect((await callJson(client, "save_program", longName)).text).toMatch(/program names are at most 32 characters/);
  });

  it("needs a short name and a new line of encouragement for every workout (#19, #20)", async () => {
    const { client } = await setup();
    const noLine = upperPlan();
    delete (noLine.sessions[0] as any).encouragement;
    expect((await callJson(client, "save_workout_plan", noLine)).isError).toBe(true);

    const long = upperPlan();
    long.sessions[0]!.name = "Upper B: heavy press and rows";
    expect((await callJson(client, "save_workout_plan", long)).text).toMatch(/session names are at most 24 characters/);

    const first = upperPlan();
    first.sessions[0]!.encouragement = "You've got this: one more good week before the deload.";
    expect((await callJson(client, "save_workout_plan", first)).isError).toBe(false);
    // Waiting in the outbox counts as recent; punctuation and case don't make it new.
    const again = upperPlan();
    again.sessions[0]!.encouragement = "you've got this - one more good week before the deload!";
    expect((await callJson(client, "save_workout_plan", again)).text).toMatch(/repeats a recent line of encouragement/);
    // Same first five words, new ending: still a repeat.
    again.sessions[0]!.encouragement = "You've got this: one more strong session, then rest.";
    expect((await callJson(client, "save_workout_plan", again)).text).toMatch(/repeats a recent line/);
  });

  it("lets a resave keep its own lines of encouragement, not other plans' lines", async () => {
    const own = "Small fix, same plan: this one still matters to you.";
    const other = "Another plan's line that has to stay retired for now.";
    const { client } = await setup((s) => {
      s.recent_encouragement = [own, other];
      s.recent_encouragement_plans = [{ plan_id: "p_old", lines: [own] }, { plan_id: "p_other", lines: [other] }];
    });
    const resave = upperPlan();
    resave.sessions[0]!.encouragement = own;
    expect((await callJson(client, "save_workout_plan", resave)).text).toMatch(/repeats a recent line/);
    const r = await callJson(client, "save_workout_plan", { ...resave, supersedes: ["p_old"] });
    expect(r.isError, r.text).toBe(false);
    const borrowed = upperPlan();
    borrowed.sessions[0]!.encouragement = other;
    expect((await callJson(client, "save_workout_plan", { ...borrowed, supersedes: ["p_old"] })).text).toMatch(/repeats a recent line/);
  });

  it("says when the phone last synced and hides the lines-by-plan list", async () => {
    const { client } = await setup((s) => { s.recent_encouragement_plans = [{ plan_id: "p_old", lines: ["x"] }]; });
    const ctx = await callJson(client, "get_training_context");
    expect(typeof ctx.body.synced_hours_ago).toBe("number");
    expect(ctx.body.recent_encouragement_plans).toBeUndefined();
  });

  it("warns when a line of encouragement reads like instructions, and leaves wordplay alone (#20)", async () => {
    const { client } = await setup();
    const save = async (text: string) => {
      const p = upperPlan();
      p.sessions[0]!.encouragement = text;
      const r = await callJson(client, "save_workout_plan", p);
      expect(r.isError, r.text).toBe(false);
      return ((r.body.warnings ?? []) as string[]).filter((w) => w.includes("encouragement")).join(" ");
    };
    expect(await save("Knee warm-up first, then twenty relaxed minutes after work.")).toMatch(/reads like an instruction \(a warm-up/);
    expect(await save("Easy pace today: 20 min and the shins will thank you later.")).toMatch(/a load, time or distance/);
    expect(await save("Same 40 lb as Monday, cleaner this time around.")).toMatch(/a load, time or distance/);
    expect(await save("Three rounds, 3 x 10, nothing fancy, nothing missed.")).toMatch(/a set scheme/);
    expect(await save("Keep the elbow under 3/10 and enjoy the wall tonight.")).toMatch(/a pain or effort score/);
    // Reps, sets and a goal number are fair game.
    expect(await save("Every rep today is a vote for the person you want to be in October.")).toBe("");
    expect(await save("Sets the tone for the week. You want that 200 back, so go say hello.")).toBe("");
    expect(await save("Minutes like these add up to the miles you used to run.")).toBe("");
  });

  it("lists pending plans and cancels them", async () => {
    const { client, phoneOutbox } = await setup();
    const saved = await callJson(client, "save_workout_plan", upperPlan());
    const list = await callJson(client, "list_plans");
    expect(list.body.pending[0].plan_id).toBe(saved.body.plan_id);
    expect(list.body.recent[0].plan_id).toBe("p_112");

    const c1 = await callJson(client, "cancel_plan", { plan_id: saved.body.plan_id });
    expect(c1.body.status).toBe("cancelled");
    expect(await phoneOutbox()).toHaveLength(0);

    const done = await callJson(client, "cancel_plan", { plan_id: "p_112" });
    expect(done.isError).toBe(true);
    expect(done.text).toMatch(/already completed/);

    const delivered = await callJson(client, "cancel_plan", { plan_id: "p_999" });
    expect(delivered.body.status).toBe("cancel requested");
    const items = await phoneOutbox();
    expect(items[0]).toMatchObject({ kind: "cancel", payload: { plan_id: "p_999" } });
  });
});

describe("live-test fixes", () => {
  it("accepts rounds on supersets and warns when they disagree with set counts", async () => {
    const { client } = await setup();
    const plan = upperPlan();
    plan.sessions[0]!.blocks[1] = { ...(plan.sessions[0]!.blocks[1] as any), format: "rounds", rounds: 4 };
    const r = await callJson(client, "save_workout_plan", plan);
    expect(r.isError, r.text).toBe(false);
    expect(r.body.warnings.join(" ")).toMatch(/rounds 4 doesn't match the set counts \(3, 3\)/);
    const timed = upperPlan();
    timed.sessions[0]!.blocks[1] = { ...(timed.sessions[0]!.blocks[1] as any), format: "emom", time_cap_s: 600 };
    expect((await callJson(client, "save_workout_plan", timed)).text).toMatch(/a timed superset is a circuit/);
  });

  it("maps common equipment names to catalog ids", async () => {
    const { client } = await setup();
    const g = await callJson(client, "save_gym", {
      name: "Hotel",
      items: ["dumbbells", "Adjustable bench", "cables", "treadmills", "Pull-up bar"],
    });
    expect(g.isError, g.text).toBe(false);
    expect(g.body.gym.items).toEqual(["dumbbells", "incline_bench", "cable_machine", "treadmill", "pull_up_bar"]);
    const bad = await callJson(client, "save_gym", { name: "X", items: ["flux capacitor"] });
    expect(bad.text).toMatch(/unknown equipment "flux_capacitor". Valid ids: barbell/);
    const search = await callJson(client, "search_exercises", { gym_id: g.body.gym_id, query: "lat pulldown" });
    expect(search.body.exercises[0].id).toBe("lat_pulldown"); // a cable machine covers it
  });

  it("makes a trip gym the default between its dates", async () => {
    const { client } = await setup();
    const g = await callJson(client, "save_gym", {
      name: "Hotel", preset: "hotel_gym", temporary_from: "2026-12-14", temporary_until: "2026-12-18",
    });
    const plan = upperPlan();
    delete (plan.sessions[0] as any).gym_id;
    plan.sessions[0]!.blocks = [plan.sessions[0]!.blocks[0]!];
    plan.sessions[0]!.date = "2026-12-15";
    const during = await callJson(client, "save_workout_plan", plan);
    expect(during.body.sessions[0].gym).toBe("Hotel");
    plan.sessions[0]!.date = "2026-12-21";
    plan.sessions[0]!.encouragement = line(); // a new workout, a new line
    const after = await callJson(client, "save_workout_plan", plan);
    expect(after.body.sessions[0].gym).toBe("Home garage");
    expect(g.body.gym.temporary_from).toBe("2026-12-14");
  });

  it("splits the climbing wall: bouldering_wall and rope_wall, climbing_wall still accepted but not offered", async () => {
    const { client } = await setup();
    const g = await callJson(client, "save_gym", { name: "Crag", items: ["Bouldering", "top rope", "climbing gym", "rope_wall"] });
    expect(g.isError, g.text).toBe(false);
    expect(g.body.gym.items).toEqual(["bouldering_wall", "rope_wall", "climbing_wall"]);
    const bad = await callJson(client, "save_gym", { name: "X", items: ["flux capacitor"] });
    expect(bad.text).toMatch(/bouldering_wall/);
    expect(bad.text).not.toMatch(/climbing_wall/);
    const { tools } = await client.listTools();
    const gymSchema = JSON.stringify(tools.find((t) => t.name === "save_gym")!.inputSchema);
    expect(gymSchema).toMatch(/bouldering_wall, rope_wall/);
    expect(gymSchema).not.toMatch(/climbing_wall/);
    expect(client.getInstructions()).not.toMatch(/climbing_wall/);
  });

  it("names machines one by one; the old machines item is still accepted but not offered", async () => {
    const { client } = await setup();
    const g = await callJson(client, "save_gym", {
      name: "Big box",
      items: ["chest press", "leg_curl_machine", "Pec deck", "ghd", "yoke", "heavy bag", "machines"],
    });
    expect(g.isError, g.text).toBe(false);
    expect(g.body.gym.items).toEqual(["chest_press_machine", "leg_curl_machine", "pec_deck_machine", "ghd", "yoke", "heavy_bag", "machines"]);
    const search = await callJson(client, "search_exercises", { gym_id: g.body.gym_id, query: "machine chest press" });
    expect(search.body.exercises.map((e: any) => e.id)).toContain("machine_chest_press");
    const bad = await callJson(client, "save_gym", { name: "X", items: ["flux capacitor"] });
    expect(bad.text).toMatch(/chest_press_machine/);
    expect(bad.text).not.toMatch(/\bmachines\b|specialty|strongman_implements/);
    const { tools } = await client.listTools();
    const gymSchema = JSON.stringify(tools.find((t) => t.name === "save_gym")!.inputSchema);
    expect(gymSchema).toMatch(/chest_press_machine/);
    expect(gymSchema).not.toMatch(/specialty|strongman_implements/);
    expect(client.getInstructions()).not.toMatch(/\bmachines covers|specialty|strongman_implements/);
  });

  it("saves each machine's numbers in weights.machines, merged machine by machine", async () => {
    const { client, phoneOutbox } = await setup();
    const g = await callJson(client, "save_gym", {
      id: WORK,
      add_items: ["lat_pulldown", "hack_squat_machine"],
      weights: {
        ez_bar: 25,
        trap_bar: 60,
        smith_bar: 15,
        machines: {
          "lat pulldown": { unit: "kg", step: 5, addons: [2.5] },
          chest_press_machine: { values: [10, 25, 40, 55, 70, 85, 100] },
          leg_press: { plates: true, sled: 75 },
          cable_machine: { min: 5, step: 5, max: 100, stacks: 2 },
        },
      },
    });
    expect(g.isError, g.text).toBe(false);
    expect(g.body.gym.weights).toMatchObject({ ez_bar: 25, trap_bar: 60, smith_bar: 15 });
    expect(g.body.gym.weights.machines.lat_pulldown).toEqual({ unit: "kg", step: 5, addons: [2.5] });
    expect(g.body.gym.weights.machines.leg_press).toEqual({ plates: true, sled: 75 });

    // A later change replaces one machine's entry and keeps the rest.
    const again = await callJson(client, "save_gym", { id: WORK, weights: { machines: { lat_pulldown: { unit: "lb", step: 10 } } } });
    expect(again.isError, again.text).toBe(false);
    expect(again.body.gym.weights.machines.lat_pulldown).toEqual({ unit: "lb", step: 10 });
    expect(Object.keys(again.body.gym.weights.machines).sort()).toEqual(["cable_machine", "chest_press_machine", "lat_pulldown", "leg_press"]);
    expect(again.body.gym.weights.ez_bar).toBe(25);

    const ctx = await callJson(client, "get_training_context", { sections: [] });
    const work = ctx.body.gyms.gyms.find((x: any) => x.id === WORK);
    expect(work.weights.machines.chest_press_machine).toEqual({ values: [10, 25, 40, 55, 70, 85, 100] });
    expect(work.weights.machines.lat_pulldown).toEqual({ unit: "lb", step: 10 });

    const items = await phoneOutbox();
    expect(items[0].payload.change.weights.machines.lat_pulldown).toEqual({ unit: "kg", step: 5, addons: [2.5] });

    const legacy = await callJson(client, "save_gym", { id: WORK, weights: { machines: { machines: { step: 5 } } } });
    expect(legacy.isError, legacy.text).toBe(false);

    const link = await callJson(client, "prepare_import", {
      gyms: [{ id: "new:hotel", name: "Hotel", items: ["cable_machine"], weights: { machines: { cable_machine: { unit: "kg", step: 2.5 } } } }],
    });
    expect(link.isError, link.text).toBe(false);
    const payload: any = await decodeImport(link.body.import_url.split("#")[1]);
    expect(payload.gyms[0].weights.machines.cable_machine).toEqual({ unit: "kg", step: 2.5 });
  });

  it("keeps a second machine of a kind with its own name and numbers, and kettlebells marked in kg", async () => {
    const { client } = await setup();
    const g = await callJson(client, "save_gym", {
      id: WORK,
      add_items: ["lat_pulldown", "kettlebells"],
      weights: {
        kettlebells: [8, 12, 16, 20],
        kettlebell_unit: "kg",
        machines: { lat_pulldown: { step: 10, name: "Old one", others: [{ unit: "kg", step: 5, max: 100, name: "By the window" }] } },
      },
    });
    expect(g.isError, g.text).toBe(false);
    expect(g.body.gym.weights.kettlebell_unit).toBe("kg");
    expect(g.body.gym.weights.machines.lat_pulldown.others).toEqual([{ unit: "kg", step: 5, max: 100, name: "By the window" }]);

    const bad = await callJson(client, "save_gym", {
      id: WORK,
      weights: { kettlebell_unit: "stone", machines: { lat_pulldown: { others: [{ min: 50, max: 10, others: [] }] } } },
    });
    expect(bad.isError).toBe(true);
    expect(bad.text).toMatch(/kettlebell_unit is "lb" or "kg"/);
    expect(bad.text).toMatch(/min \(50\) is more than max \(10\)/);
  });

  it("refuses machine entries that don't make sense", async () => {
    const { client } = await setup();
    const save = (machines: Record<string, unknown>) => callJson(client, "save_gym", { id: WORK, weights: { machines } });
    const cases: [Record<string, unknown>, RegExp][] = [
      [{ flux_capacitor: { step: 5 } }, /"flux_capacitor" isn't a machine. Machine ids: cable_machine/],
      [{ dumbbells: { step: 5 } }, /"dumbbells" isn't a machine/],
      [{ lat_pulldown: { unit: "kgs", step: 5 } }, /unit is "lb" or "kg"/],
      [{ lat_pulldown: { unit: "lbs" } }, /unit is "lb" or "kg"/],
      [{ chest_press_machine: { values: [100, 85, 70] } }, /values go lightest first/],
      [{ chest_press_machine: { values: [10, 25, 25, 40] } }, /values go lightest first/],
      [{ cable_machine: { stacks: 3 } }, /stacks/],
      [{ lat_pulldown: { stacks: 2 } }, /stacks is for cable_machine/],
      [{ lat_pulldown: { step: -5 } }, /step/],
      [{ lat_pulldown: { min: 100, max: 50 } }, /min \(100\) is more than max \(50\)/],
      [{ lat_pulldown: { max: 5000 } }, /max/],
      [{ chest_press_machine: { sled: 50 } }, /sled is for plate-loaded machines/],
      [{ lat_pulldown: { step: 5, color: "red" } }, /color/],
    ];
    for (const [machines, message] of cases) {
      const r = await save(machines);
      expect(r.isError, JSON.stringify(machines)).toBe(true);
      expect(r.text, JSON.stringify(machines)).toMatch(message);
    }
    // Nothing reached the gym.
    const ctx = await callJson(client, "get_training_context", { sections: [] });
    expect(ctx.body.gyms.gyms.find((x: any) => x.id === WORK).weights.machines).toEqual({ cable_machine: { step: 5, max: 100, stacks: 2 } });
  });

  it("describes equipment coverage to the assistant", async () => {
    const { client } = await setup();
    expect(client.getInstructions()).toMatch(/cable_machine covers lat_pulldown/);
    const { tools } = await client.listTools();
    expect(JSON.stringify(tools.find((t) => t.name === "save_gym")!.inputSchema)).toMatch(/incline_bench/);
  });
});
