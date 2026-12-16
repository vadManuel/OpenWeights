import { describe, expect, it } from "vitest";
import { open, openAccount } from "../src/crypto";
import { callJson, connect, docSnapshot, generateToken, makeApp, uploadSnapshot } from "./helpers";

async function setup() {
  const app = makeApp();
  const token = generateToken();
  await uploadSnapshot(app, token, docSnapshot());
  const client = await connect(app, token);
  const account = (await openAccount(token))!;
  const phoneOutbox = async () => {
    const res = await app.fetch("/api/outbox", { headers: { authorization: `Bearer ${token}` } });
    const { items } = await res.json<any>();
    return Promise.all(items.map(async (i: any) => ({ ...i, payload: await open(account, i.kind, i.id, i.envelope) })));
  };
  return { client, phoneOutbox };
}

const session = (id: string, at: string, extra: Record<string, unknown> = {}) => ({
  external_id: `fitbod:${id}`,
  started_at: at,
  exercises: [{ exercise_id: "barbell_bench_press", sets: [{ reps: 10, load_kg: 20, warmup: true }, { reps: 5, load_kg: 80 }] }],
  cardio: [{ modality: "elliptical", duration_s: 360, distance_m: 611.6 }],
  ...extra,
});

describe("import_history", () => {
  it("takes climbing, and corrections that replace an earlier import", async () => {
    const { client, phoneOutbox } = await setup();
    const res = await callJson(client, "import_history", {
      source: "fitbod",
      replace: true,
      sessions: [session("a", "2025-01-13T18:00:00Z", { cardio: [{ modality: "climb", duration_s: 3600, indoor: true }] })],
    });
    expect(res.isError).toBe(false);
    expect(res.body.note).toContain("replace");
    const h = (await phoneOutbox()).find((i: any) => i.kind === "history");
    expect(h.payload.history.replace).toBe(true);
    expect(h.payload.history.sessions[0].cardio[0].modality).toBe("climb");
  });

  it('accepts replace sent as the text "true"', async () => {
    const { client, phoneOutbox } = await setup();
    const res = await callJson(client, "import_history", { source: "fitbod", replace: "true", sessions: [session("a", "2025-01-13T18:00:00Z")] });
    expect(res.isError).toBe(false);
    const h = (await phoneOutbox()).find((i: any) => i.kind === "history");
    expect(h.payload.history.replace).toBe(true);
  });

  it("queues past workouts for the phone", async () => {
    const { client, phoneOutbox } = await setup();
    const res = await callJson(client, "import_history", {
      source: "fitbod",
      sessions: [session("a", "2025-01-13T18:00:00Z"), session("b", "2025-01-15T18:00:00Z", { name: "Push" })],
    });
    expect(res.isError).toBe(false);
    expect(res.body).toMatchObject({ status: "saved", sessions: 2, sets: 4, from: "2025-01-13", to: "2025-01-15" });
    const items = await phoneOutbox();
    const h = items.find((i: any) => i.kind === "history");
    expect(h.payload.history.sessions).toHaveLength(2);
    expect(h.payload.history.sessions[0].exercises[0].sets[0].warmup).toBe(true);
  });

  it("rejects unknown exercises, but takes new ones it is given", async () => {
    const { client } = await setup();
    const bad = await callJson(client, "import_history", {
      source: "fitbod",
      sessions: [session("a", "2025-01-13T18:00:00Z", { exercises: [{ exercise_id: "made_up_curl", sets: [{ reps: 10 }] }] })],
    });
    expect(bad.isError).toBe(true);
    expect(bad.text).toContain("unknown exercise");
    const ok = await callJson(client, "import_history", {
      source: "fitbod",
      new_exercises: [
        {
          id: "custom:palms_down_wrist_curl",
          name: "Palms-Down Dumbbell Wrist Curl",
          pattern: "grip",
          measure: "load_reps",
          primary_muscles: ["forearms"],
          equipment: ["dumbbells"],
          instructions: "Forearms on a bench, palms down; curl the dumbbells up with the wrists.",
        },
      ],
      sessions: [session("a", "2025-01-13T18:00:00Z", { exercises: [{ exercise_id: "custom:palms_down_wrist_curl", sets: [{ reps: 30, load_kg: 4.5 }] }] })],
    });
    expect(ok.isError).toBe(false);
  });

  it("refuses repeated ids, empty sessions and too much at once", async () => {
    const { client } = await setup();
    const dup = await callJson(client, "import_history", {
      source: "x",
      sessions: [session("a", "2025-01-13T18:00:00Z"), session("a", "2025-01-13T18:00:00Z"), { external_id: "x:empty", started_at: "2025-01-14T10:00:00Z" }],
    });
    expect(dup.isError).toBe(true);
    expect(dup.text).toContain("appears twice");
    expect(dup.text).toContain("needs exercises or cardio");
    const many = Array.from({ length: 31 }, (_, i) => session(`n${i}`, `2025-02-${String((i % 28) + 1).padStart(2, "0")}T18:00:${String(i).padStart(2, "0")}Z`));
    const big = await callJson(client, "import_history", { source: "x", sessions: many });
    expect(big.isError).toBe(true);
  });
});

describe("calories in the history document", async () => {
  const { sameWorkout, applyChanges, workoutRow } = await import("../src/history");
  const w = {
    session_id: "s1", source: "app", started_at: "2026-12-15T18:00:00Z", ended_at: "2026-12-15T19:04:00Z",
    local_date: "2026-12-15", exercises: [], cardio: [], active_kcal: 312, active_kcal_measured: true,
  };
  it("lists them and never lets them make two versions differ", () => {
    const row = workoutRow(w as any, { gyms: [], custom: [], units: { load: "lb", distance: "mi" } } as any);
    expect(row).toMatchObject({ kcal: 312, kcal_measured: true });
    const { active_kcal: _a, active_kcal_measured: _b, ...bare } = w;
    expect(sameWorkout(w as any, bare as any)).toBe(true);
    // An edit drops them until the phone works them out again.
    const next = applyChanges(w as any, { name: "Upper A" }, "UTC");
    expect(next.active_kcal).toBeUndefined();
  });
});
