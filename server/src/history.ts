/**
 * The phone's full workout history (PUT /api/history), and the view the assistant
 * reads: the stored document with changes saved from chat, but not yet applied by the
 * phone, replayed on top. Same idea as pending gym changes over the snapshot.
 */
import { z } from "zod";
import { type Exercise, getExercise } from "./catalog";
import { CLIMB_KINDS, CLIMB_SCALES, RESISTANCE_KIND } from "./plan";
import type { Gyms } from "./snapshot";

/** Encryption kind and record id the phone seals the document with. */
export const HISTORY_KIND = "history_doc";
export const HISTORY_RECORD = "history";

// Lenient on keys the phone may add later, strict on the types of the keys we read.
const Datetime = z.iso.datetime({ offset: true });

const WorkoutSet = z.looseObject({
  reps: z.number().optional(),
  load_kg: z.number().optional(),
  time_s: z.number().optional(),
  distance_m: z.number().optional(),
  rpe: z.number().optional(),
  warmup: z.boolean().optional(),
});

const WorkoutExercise = z.looseObject({
  exercise_id: z.string().min(1),
  substituted_for: z.string().optional(),
  sets: z.array(WorkoutSet),
});

const WorkoutClimb = z
  .looseObject({
    kind: z.enum(CLIMB_KINDS),
    grade: z.string().min(1),
    scale: z.enum(CLIMB_SCALES),
    rank: z.number().int().min(1).optional(),
    tries: z.number().int().min(1),
    sent: z.number().int().min(0),
  })
  .refine((c) => c.sent <= c.tries, { message: "sent can't be more than tries", path: ["sent"] });
type WorkoutClimb = z.infer<typeof WorkoutClimb>;

const WorkoutCardio = z.looseObject({
  modality: z.string().min(1),
  indoor: z.boolean().optional(),
  duration_s: z.number(),
  distance_m: z.number().optional(),
  avg_hr: z.number().optional(),
  max_hr: z.number().optional(),
  avg_power_w: z.number().optional(),
  incline_pct: z.number().optional(),
  resistance: z.number().optional(),
  climbs: z.array(WorkoutClimb).optional(),
  rpe: z.number().optional(),
});

export const WorkoutRecord = z.looseObject({
  session_id: z.string().min(1),
  external_id: z.string().optional(),
  source: z.string(),
  started_at: Datetime,
  ended_at: Datetime.optional(),
  local_date: z.iso.date(),
  name: z.string().optional(),
  gym_id: z.string().optional(),
  plan_id: z.string().optional(),
  session_rpe: z.number().optional(),
  notes: z.string().optional(),
  paused_s: z.number().optional(),
  // 1.2: active calories, Apple Watch's when measured, else the phone's estimate.
  active_kcal: z.number().optional(),
  active_kcal_measured: z.boolean().optional(),
  exercises: z.array(WorkoutExercise),
  cardio: z.array(WorkoutCardio),
});
export type WorkoutRecord = z.infer<typeof WorkoutRecord>;

export const DeletedWorkout = z.looseObject({
  trash_id: z.string().min(1),
  reason: z.enum(["deleted", "edited"]),
  deleted_at: Datetime,
  deleted_by: z.enum(["user", "assistant"]),
  workout: WorkoutRecord,
});
export type DeletedWorkout = z.infer<typeof DeletedWorkout>;

export const HistoryDoc = z.looseObject({
  // Any 1.x: a minor bump adds fields, which the loose objects already accept.
  schema_version: z.string().regex(/^1\.\d+$/, 'expected schema_version "1.x"'),
  as_of: Datetime,
  workouts: z.array(WorkoutRecord),
  recently_deleted: z.array(DeletedWorkout),
  // 1.1: body values, when the user shares body data (kg, cm, mm, %, bpm, ms, hours).
  body_metrics: z.array(z.looseObject({ type: z.string(), date: z.string(), value: z.number(), source: z.string().nullish() })).optional(),
});
export type HistoryDoc = z.infer<typeof HistoryDoc>;

export type BodyEntry = { type: string; date: string; value: number; source?: string | null; corrected?: number | null; pending?: "logged" | "deleted" };

const SCANS = ["dexa", "bod_pod", "underwater"];

/**
 * Body values with this chat's pending log_body_metrics / update_body_metrics /
 * delete_body_metrics on top, as the phone will apply them (ios Sync/Manage.swift). A day
 * can hold one value of a type per source (a tape and a caliper body fat, a Health weight
 * beside the user's), so entries are kept apart by source.
 */
export function overlayBody(entries: BodyEntry[], outbox: PendingInput[]): BodyEntry[] {
  let list: BodyEntry[] = entries.map((e) => ({ ...e }));
  const same = (e: BodyEntry, type: string, date: string) => e.type === type && e.date === date && !e.pending;
  for (const item of [...outbox].sort((a, b) => a.createdAt.localeCompare(b.createdAt))) {
    if (item.kind === "body_metrics") {
      // The phone replaces every value of the type that day; for body fat only a scan of the
      // same kind, or a typed number (the day's estimates, scans and the scale stay).
      for (const m of item.payload.metrics ?? []) {
        const source = m.type === "body_fat_pct" && SCANS.includes(m.scan) ? m.scan : "assistant";
        const replaced = (e: BodyEntry) =>
          e.type === m.type && e.date === m.date &&
          (m.type !== "body_fat_pct" || (source === "assistant" ? e.source === "assistant" || e.source === "user" : e.source === source));
        list = list.filter((e) => !replaced(e));
        list.push({ type: m.type, date: m.date, value: m.value, source, pending: "logged" });
      }
    } else if (item.kind === "body_metrics_update") {
      // The phone moves or changes the user's (or the assistant's) value; Health's stays.
      for (const c of item.payload.changes ?? []) {
        const mine = (e: BodyEntry) =>
          e.source !== "healthkit" &&
          (c.source ? e.source === c.source : c.type !== "body_fat_pct" || e.source === "assistant" || e.source === "user");
        const old = list.filter((e) => same(e, c.type, c.date) && mine(e));
        const e = old.find((x) => x.source === "user") ?? old.at(-1);
        if (!e) continue;
        const date = c.new_date ?? c.date;
        // Moved: the old day shows it leaving. Changed in place: the new value simply replaces it.
        if (date !== c.date) for (const x of old) x.pending = "deleted";
        list = list.filter((x) => !(x.type === c.type && x.date === date && mine(x) && !x.pending));
        const source = SCANS.includes(e.source ?? "") ? e.source : "assistant";
        list.push({ type: e.type, date, value: c.value ?? e.value, source, pending: "logged" });
      }
    } else if (item.kind === "body_metrics_delete") {
      for (const m of item.payload.metrics ?? []) {
        for (const e of list) if (same(e, m.type, m.date) && (!m.source || e.source === m.source)) e.pending = "deleted";
      }
    }
  }
  return list.sort((a, b) => b.date.localeCompare(a.date) || a.type.localeCompare(b.type) || (a.source ?? "").localeCompare(b.source ?? ""));
}

// ── Pending changes overlaid ──────────────────────────────────────────────

/** What a change saved from chat did to a workout, until the phone picks it up. */
export type PendingMark = "logged" | "edited" | "deleted" | "restored";

export type ViewWorkout = WorkoutRecord & { pending?: PendingMark };
export type ViewDeleted = DeletedWorkout & { workout: ViewWorkout; pending?: PendingMark };

export interface HistoryView {
  as_of: string;
  workouts: ViewWorkout[];
  trash: ViewDeleted[]; // newest first, like the phone's
  /** Workouts logged from chat that the phone doesn't have yet: id → outbox item. */
  pendingLogs: Map<string, { itemId: string; sessions: number }>;
  pendingChanges: number;
}

export interface PendingInput {
  id: string;
  kind: string;
  createdAt: string;
  payload: Record<string, any>;
}

export function localDate(at: Date, timezone: string): string {
  try {
    return new Intl.DateTimeFormat("en-CA", { timeZone: timezone }).format(at);
  } catch {
    return at.toISOString().slice(0, 10);
  }
}

const CHANGE_KEYS = ["started_at", "ended_at", "name", "gym_id", "session_rpe", "notes", "exercises", "cardio"] as const;

/** Applies a workout_update's changes, the way the phone does: given fields replace. */
export function applyChanges(w: WorkoutRecord, changes: Record<string, unknown>, timezone: string): WorkoutRecord {
  const next: WorkoutRecord = structuredClone(w);
  for (const k of CHANGE_KEYS) if (changes[k] !== undefined) (next as Record<string, unknown>)[k] = structuredClone(changes[k]);
  if (changes.started_at !== undefined) next.local_date = localDate(new Date(next.started_at), timezone);
  // Worked out from the rest: the phone sends the new number once it applies the change.
  delete next.active_kcal;
  delete next.active_kcal_measured;
  return next;
}

// Calories are derived on the phone, so they never make two versions differ.
const unmarked = ({ pending: _, active_kcal: _k, active_kcal_measured: _m, ...rest }: ViewWorkout): WorkoutRecord => rest;

export const sameWorkout = (a: WorkoutRecord, b: WorkoutRecord) => JSON.stringify(unmarked(a)) === JSON.stringify(unmarked(b));

function fromHistorySession(s: Record<string, any>, source: string, timezone: string): ViewWorkout {
  const w: ViewWorkout = {
    // The phone assigns the real session id; until then the external id stands in.
    session_id: s.external_id,
    external_id: s.external_id,
    source: source === "assistant" ? "assistant" : "import",
    started_at: s.started_at,
    local_date: localDate(new Date(s.started_at), timezone),
    exercises: (s.exercises ?? []).map((e: any) => ({ exercise_id: e.exercise_id, sets: e.sets })),
    cardio: s.cardio ?? [],
    pending: "logged",
  };
  for (const k of ["ended_at", "name", "notes", "session_rpe"]) if (s[k] !== undefined) (w as any)[k] = s[k];
  return w;
}

/**
 * Replays pending outbox items over the stored document, in the order the phone will
 * apply them. Each step skips what the document already shows, so an item the phone
 * applied (and uploaded) but hasn't acked yet doesn't apply twice.
 */
export function overlayHistory(doc: HistoryDoc, items: PendingInput[], timezone: string): HistoryView {
  const workouts: ViewWorkout[] = structuredClone(doc.workouts);
  const trash: ViewDeleted[] = structuredClone(doc.recently_deleted);
  const pendingLogs = new Map<string, { itemId: string; sessions: number }>();
  let pendingChanges = 0;
  const live = (id: string) => workouts.findIndex((w) => w.session_id === id);
  const toTrash = (item: PendingInput, w: ViewWorkout, reason: "deleted" | "edited") =>
    trash.unshift({
      trash_id: `pending:${item.id}:${w.session_id}`,
      reason,
      deleted_at: item.createdAt,
      deleted_by: "assistant",
      workout: unmarked(w),
      pending: reason === "deleted" ? "deleted" : "edited",
    });

  for (const item of items) {
    const p = item.payload;
    if (item.kind === "history") {
      const sessions: Record<string, any>[] = p.history?.sessions ?? [];
      for (const s of sessions) {
        const i = workouts.findIndex((w) => w.external_id === s.external_id);
        if (i === -1) {
          workouts.push(fromHistorySession(s, p.history.source, timezone));
          pendingLogs.set(s.external_id, { itemId: item.id, sessions: sessions.length });
          pendingChanges++;
        } else if (p.history.replace && workouts[i]!.source !== "app") {
          // A correction replaces what the import gave; the phone's own fields (id, gym…) stay.
          const current = workouts[i]!;
          const next = { ...current, ...fromHistorySession(s, p.history.source, timezone), session_id: current.session_id, source: current.source };
          if (!sameWorkout(current, next)) {
            workouts[i] = { ...next, pending: "edited" };
            pendingChanges++;
          }
        }
      }
    } else if (item.kind === "workout_delete") {
      for (const id of (p.session_ids as string[]) ?? []) {
        const i = live(id);
        if (i === -1) continue;
        toTrash(item, workouts.splice(i, 1)[0]!, "deleted");
        pendingChanges++;
      }
    } else if (item.kind === "workout_update") {
      const i = live(p.session_id);
      if (i === -1) continue;
      const current = workouts[i]!;
      const next = applyChanges(current, p.changes ?? {}, timezone);
      if (sameWorkout(current, next)) continue;
      toTrash(item, current, "edited");
      workouts[i] = { ...next, pending: current.pending === "logged" ? "logged" : "edited" };
      pendingChanges++;
    } else if (item.kind === "workout_restore") {
      for (const id of (p.session_ids as string[]) ?? []) {
        const t = trash.findIndex((e) => e.workout.session_id === id);
        if (t === -1) continue;
        const entry = trash[t]!;
        const i = live(id);
        if (entry.reason === "deleted" && i !== -1) continue; // already back
        trash.splice(t, 1);
        const restored: ViewWorkout = { ...entry.workout, pending: "restored" };
        if (i === -1) workouts.push(restored);
        else {
          toTrash(item, workouts[i]!, "edited");
          workouts[i] = restored;
        }
        pendingChanges++;
      }
    }
  }
  return { as_of: doc.as_of, workouts, trash, pendingLogs, pendingChanges };
}

/** A workout by session id, or by external id (a workout logged from chat keeps it once synced). */
export function findWorkout(view: HistoryView, id: string): ViewWorkout | undefined {
  return view.workouts.find((w) => w.session_id === id) ?? view.workouts.find((w) => w.external_id === id);
}

export function trashFor(view: HistoryView, id: string): ViewDeleted[] {
  return view.trash.filter((t) => t.workout.session_id === id || (t.workout.external_id !== undefined && t.workout.external_id === id));
}

// ── Rendering for the assistant ────────────────────────────────────────────

export interface RenderContext {
  gyms: Gyms;
  custom: Exercise[];
  units: { load: "kg" | "lb"; distance: "km" | "mi"; swim_distance: "m" | "yd" };
}

const KG_TO_LB = 2.20462;
const round = (n: number, step: number) => Math.round(n / step) * step;
const fmt = (n: number, digits: number) => String(Number(n.toFixed(digits)));

export function formatLoad(kg: number, unit: "kg" | "lb"): string {
  return unit === "lb" ? `${fmt(round(kg * KG_TO_LB, 0.1), 1)} lb` : `${fmt(kg, 2)} kg`;
}

/** Distance as the user reads it: swims in the swim unit, rowing and skiing in meters. */
export function formatDistance(meters: number, modality: string, units: RenderContext["units"]): string {
  if (modality === "swim") return units.swim_distance === "yd" ? `${Math.round(meters / 0.9144)} yd` : `${Math.round(meters)} m`;
  if (modality === "row" || modality === "ski_erg") return `${Math.round(meters)} m`;
  return units.distance === "mi" ? `${fmt(meters / 1609.344, 2)} mi` : `${fmt(meters / 1000, 2)} km`;
}

export function workoutMinutes(w: WorkoutRecord): number | undefined {
  if (w.ended_at) {
    const ms = Date.parse(w.ended_at) - Date.parse(w.started_at) - (w.paused_s ?? 0) * 1000;
    return Math.max(0, Math.round(ms / 60_000));
  }
  const cardio = w.cardio.reduce((n, c) => n + c.duration_s, 0);
  return cardio ? Math.round(cardio / 60) : undefined;
}

const exerciseName = (id: string, custom: Exercise[]) => getExercise(id, custom)?.name ?? id;
const gymName = (id: string | undefined, gyms: Gyms) => (id ? (gyms.gyms.find((g) => g.id === id)?.name ?? "a gym no longer in the app") : undefined);

/** "level 8" on an elliptical, bike or stair climber; "damper 6" on a rower or ski erg. */
export function resistanceWords(modality: string, resistance: number): string {
  return `${RESISTANCE_KIND[modality] === "damper" ? "damper" : "level"} ${resistance}`;
}

/** A sortable difficulty: higher is harder. Unknown shapes sort last, in the order given. */
export function climbDifficulty(c: Pick<WorkoutClimb, "grade" | "scale" | "rank">): number {
  // The phone writes a typographic minus (5.10−): read it as a hyphen.
  const g = c.grade.trim().toLowerCase().replace(/\u2212/g, "-");
  const plusMinus = (m: string | undefined) => (m === "+" ? 0.3 : m === "-" ? -0.3 : 0);
  switch (c.scale) {
    case "colors":
      return c.rank ?? -Infinity;
    case "v":
    case "vrange": {
      // A range sorts by its top grade: "V2–V4" → 4. VB is below V0.
      const grades = [...g.matchAll(/v?(b|\d+)([+-])?/g)].map((m) => (m[1] === "b" ? -1 : Number(m[1])) + plusMinus(m[2]));
      return grades.length ? Math.max(...grades) : -Infinity;
    }
    case "font":
    case "french": {
      const m = g.match(/^(\d)([abc])?(\+)?/);
      return m ? Number(m[1]) * 10 + (m[2] ? "abc".indexOf(m[2]) * 3 : 0) + (m[3] ? 1.5 : 0) : -Infinity;
    }
    case "yds":
    case "ydspm": {
      const m = g.match(/^5\.(\d+)([abcd]|[+-])?/);
      if (!m) return -Infinity;
      const mod = m[2];
      const step = !mod ? 0 : "abcd".includes(mod) ? ("abcd".indexOf(mod) - 1.5) / 4 : plusMinus(mod);
      return Number(m[1]) + step;
    }
  }
}

/** "boulders: V5 6 tries 0 sent, V4 5 tries 2 sent; ropes: 5.10c 3 tries 1 sent", hardest first within each kind. */
export function climbsSummary(climbs: WorkoutClimb[]): string | undefined {
  const parts = CLIMB_KINDS.flatMap((kind) => {
    const list = climbs
      .map((c, i) => ({ c, i, d: climbDifficulty(c) }))
      .filter(({ c }) => c.kind === kind)
      .sort((a, b) => (b.d === a.d ? a.i - b.i : b.d - a.d))
      .map(({ c }) => {
        const grade = c.scale === "colors" && c.rank !== undefined ? `${c.grade} (${c.rank} of the gym's circuit)` : c.grade;
        return `${grade} ${c.tries} ${c.tries === 1 ? "try" : "tries"} ${c.sent} sent`;
      });
    return list.length ? [`${kind === "boulder" ? "boulders" : "ropes"}: ${list.join(", ")}`] : [];
  });
  return parts.length ? parts.join("; ") : undefined;
}

function cardioSummary(w: WorkoutRecord, units: RenderContext["units"]): string | undefined {
  if (!w.cardio.length) return undefined;
  return w.cardio
    .map((c) => [c.modality, `${Math.round(c.duration_s / 60)} min`, c.distance_m ? formatDistance(c.distance_m, c.modality, units) : undefined,
      c.incline_pct !== undefined ? `at ${c.incline_pct}% incline` : undefined,
      c.resistance !== undefined ? resistanceWords(c.modality, c.resistance) : undefined,
      c.climbs?.length ? `— ${climbsSummary(c.climbs)}` : undefined].filter(Boolean).join(" "))
    .join("; ");
}

/** One compact list_workouts row. */
export function workoutRow(w: ViewWorkout, rc: RenderContext, deleted?: ViewDeleted) {
  return {
    session_id: w.session_id,
    date: w.local_date,
    ...(w.name ? { name: w.name } : {}),
    ...(w.gym_id ? { gym: gymName(w.gym_id, rc.gyms) } : {}),
    ...(workoutMinutes(w) !== undefined ? { minutes: workoutMinutes(w) } : {}),
    exercises: w.exercises.map((e) => exerciseName(e.exercise_id, rc.custom)),
    sets: w.exercises.reduce((n, e) => n + e.sets.length, 0),
    ...(cardioSummary(w, rc.units) ? { cardio: cardioSummary(w, rc.units) } : {}),
    ...(w.active_kcal !== undefined ? { kcal: w.active_kcal, ...(w.active_kcal_measured ? { kcal_measured: true } : {}) } : {}),
    source: w.source,
    ...(deleted ? { deleted: { at: deleted.deleted_at, by: deleted.deleted_by } } : {}),
    ...((deleted?.pending ?? w.pending) ? { pending: deleted?.pending ?? w.pending } : {}),
  };
}

/** One workout in full: loads in kg and, as `load`, in the user's units. */
export function workoutDetail(w: ViewWorkout, rc: RenderContext) {
  const { exercises, cardio, gym_id, pending, ...rest } = w;
  return {
    ...rest,
    ...(gym_id ? { gym_id, gym: gymName(gym_id, rc.gyms) } : {}),
    ...(workoutMinutes(w) !== undefined ? { minutes: workoutMinutes(w) } : {}),
    exercises: exercises.map((e) => ({
      exercise_id: e.exercise_id,
      name: exerciseName(e.exercise_id, rc.custom),
      ...(e.substituted_for ? { substituted_for: e.substituted_for } : {}),
      sets: e.sets.map((s) => ({ ...s, ...(s.load_kg !== undefined ? { load: formatLoad(s.load_kg, rc.units.load) } : {}) })),
    })),
    cardio: cardio.map((c) => ({ ...c, ...(c.distance_m ? { distance: formatDistance(c.distance_m, c.modality, rc.units) } : {}) })),
    ...(pending ? { pending } : {}),
  };
}
