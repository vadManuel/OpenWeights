/**
 * Input schemas and checks for managing what the app holds: workouts, settings,
 * constraints, notes, body metrics, program responses. Payloads follow the phone
 * contract (docs/plan-schema.md → Managing workouts, profile and more) field for field.
 */
import { z } from "zod";
import { type Exercise, MUSCLES, getExercise } from "./catalog";
import { HistoryCardio, HistoryExercise } from "./plan";
import type { Issue } from "./validate";

const Day = z.enum(["mon", "tue", "wed", "thu", "fri", "sat", "sun"]);
const IsoDate = z.iso.date();
const Datetime = z.iso.datetime({ offset: true });
const int = (min: number, max: number) => z.number().int().min(min).max(max);

export const MAX_DELETE = 50;

// ── Workouts ───────────────────────────────────────────────────────────────

export const WorkoutChanges = z
  .strictObject({
    started_at: Datetime.optional().describe("ISO 8601 with offset."),
    ended_at: Datetime.optional(),
    name: z.string().min(1).max(80).optional(),
    gym_id: z.string().optional().describe("A gym id from get_training_context."),
    session_rpe: z.number().min(1).max(10).optional(),
    notes: z.string().max(1000).optional().describe('Replaces the notes; "" clears them.'),
    exercises: z
      .array(HistoryExercise.extend({ substituted_for: z.string().optional() }))
      .max(40)
      .optional()
      .describe("Replaces the whole list: send every exercise and set from get_workout, changed or not. Loads in kg (load_kg)."),
    cardio: z.array(HistoryCardio).max(10).optional().describe("Replaces the whole list. Distances in meters."),
  })
  .refine((c) => Object.values(c).some((v) => v !== undefined), "give at least one field to change");
export type WorkoutChanges = z.infer<typeof WorkoutChanges>;

/** Exercise ids that are neither in the catalog nor the user's custom exercises. */
export function unknownExercises(ids: { id: string; path: string }[], custom: Exercise[]): Issue[] {
  return ids
    .filter(({ id }) => !getExercise(id, custom))
    .map(({ id, path }) => ({ path, message: `unknown exercise "${id}". Use an id from search_exercises.` }));
}

// ── Settings ───────────────────────────────────────────────────────────────

const GOALS = ["strength", "hypertrophy", "general_fitness", "endurance", "fat_loss"] as const;

export const SettingsChange = z.strictObject({
  units: z
    .strictObject({
      load: z.enum(["kg", "lb"]).optional(),
      body_weight: z.enum(["kg", "lb"]).optional(),
      distance: z.enum(["km", "mi"]).optional(),
      swim_distance: z.enum(["m", "yd"]).optional(),
    })
    .optional(),
  profile: z
    .strictObject({
      experience: z.enum(["beginner", "intermediate", "advanced"]).optional(),
      birth_year: int(1900, 2100).optional(),
      sex: z.enum(["female", "male"]).optional(),
      height_cm: z.number().min(90).max(250).optional(),
      training_age_years: z.number().min(0).max(80).optional(),
      cardio_experience: z.enum(["none", "recreational", "trained"]).optional(),
    })
    .optional(),
  goals: z
    .strictObject({
      primary: z.enum(GOALS).optional(),
      secondary: z.array(z.enum(GOALS)).max(4).optional().describe("Replaces the list."),
      focus_muscles: z.array(z.enum(MUSCLES)).max(8).optional().describe("Replaces the list."),
      notes: z.string().max(500).optional(),
    })
    .optional(),
  schedule: z
    .strictObject({
      target_sessions_per_week: int(1, 14).optional(),
      preferred_days: z.array(Day).max(7).optional().describe("Replaces the list."),
      session_minutes: int(10, 240).optional(),
    })
    .optional(),
});
export type SettingsChange = z.infer<typeof SettingsChange>;

/** Drops empty groups; returns null if nothing is left to change. */
export function compactSettings(s: SettingsChange): SettingsChange | null {
  const out: Record<string, Record<string, unknown>> = {};
  for (const [group, fields] of Object.entries(s)) {
    const kept = Object.fromEntries(Object.entries(fields ?? {}).filter(([, v]) => v !== undefined));
    if (Object.keys(kept).length) out[group] = kept;
  }
  return Object.keys(out).length ? (out as SettingsChange) : null;
}

/**
 * Merges a pending settings change into the snapshot's profile, goals and schedule, field
 * by field, like the phone. Not units: every load and distance in the snapshot is in the
 * old units until the phone converts them and syncs.
 */
export function applySettings<T extends Record<string, unknown>>(snapshot: T, change: Record<string, any>): T {
  const next: Record<string, unknown> = { ...snapshot };
  for (const group of ["profile", "goals", "schedule"]) {
    if (change[group]) next[group] = { ...((snapshot[group] as object | undefined) ?? {}), ...change[group] };
  }
  return next as T;
}

// ── Constraints ────────────────────────────────────────────────────────────

const CONSTRAINT_KINDS = ["injury", "avoid_exercise", "avoid_movement", "preference"] as const;

export interface Constraint {
  id?: string;
  kind?: string;
  description?: string;
  muscles?: string[];
  exercise_ids?: string[];
  severity?: string;
  since?: string;
  until?: string;
}

export const ConstraintInput = z.strictObject({
  id: z.string().optional().describe("Existing constraint id (from get_training_context) to update or remove. Omit to create."),
  remove: z.boolean().optional().describe("Remove the constraint with this id."),
  kind: z
    .enum(CONSTRAINT_KINDS)
    .optional()
    .describe("Required to create. avoid_exercise / avoid_movement block exercise_ids; a severe injury blocks its muscles."),
  description: z.string().min(1).max(280).optional().describe('Required to create, e.g. "Left knee sprain, no deep knee flexion".'),
  muscles: z.array(z.enum(MUSCLES)).max(10).optional(),
  exercise_ids: z.array(z.string()).max(20).optional().describe("Exact ids from search_exercises."),
  severity: z.enum(["mild", "moderate", "severe"]).optional(),
  since: IsoDate.optional(),
  until: IsoDate.optional().describe("Last day it applies. Omit for ongoing."),
});
export type ConstraintInput = z.infer<typeof ConstraintInput>;

/** Replays a pending constraint item: create/replace by id, or remove. */
export function applyConstraint(list: Constraint[], payload: Record<string, any>): Constraint[] {
  if (payload.remove_id) return list.filter((c) => c.id !== payload.remove_id);
  const c = payload.constraint as Constraint | undefined;
  if (!c) return list;
  return list.some((x) => x.id === c.id) ? list.map((x) => (x.id === c.id ? c : x)) : [...list, c];
}

const CONSTRAINT_FIELDS = ["kind", "description", "muscles", "exercise_ids", "severity", "since", "until"] as const;

/** The full constraint to send: the given fields over the existing one (on update). */
export function mergeConstraint(id: string, input: ConstraintInput, existing: Constraint | undefined): Constraint {
  const out: Constraint = { id };
  for (const k of CONSTRAINT_FIELDS) {
    const v = input[k] ?? existing?.[k];
    if (v !== undefined) (out as Record<string, unknown>)[k] = v;
  }
  return out;
}

export function checkConstraint(c: Constraint, custom: Exercise[]): Issue[] {
  const errors: Issue[] = [];
  if (!c.kind) errors.push({ path: "kind", message: "kind is required when creating a constraint" });
  if (!c.description) errors.push({ path: "description", message: "description is required when creating a constraint" });
  if (c.since && c.until && c.until < c.since) errors.push({ path: "until", message: "until is before since" });
  if ((c.kind === "avoid_exercise" || c.kind === "avoid_movement") && !c.exercise_ids?.length && !c.muscles?.length) {
    errors.push({ path: "exercise_ids", message: `${c.kind} needs exercise_ids (or muscles) so plans can respect it` });
  }
  errors.push(...unknownExercises((c.exercise_ids ?? []).map((id, i) => ({ id, path: `exercise_ids[${i}]` })), custom));
  return errors;
}

// ── Notes ──────────────────────────────────────────────────────────────────

export const NoteInput = z.strictObject({
  id: z.string().optional().describe("Existing note id (from get_training_context) to update or remove. Omit to create."),
  remove: z.boolean().optional(),
  date: IsoDate.optional().describe("Default: today."),
  text: z.string().min(1).max(1000).optional().describe("Required to create."),
  tags: z.array(z.string().min(1).max(30)).max(10).optional().describe('e.g. ["pain"], ["sleep"].'),
});
export type NoteInput = z.infer<typeof NoteInput>;

// ── Body metrics ───────────────────────────────────────────────────────────

const METRIC_RANGES = {
  weight_kg: [20, 400],
  body_fat_pct: [2, 75],
  neck_cm: [20, 80],
  waist_cm: [40, 250],
  hips_cm: [50, 250],
  chest_mm: [2, 80],
  midaxillary_mm: [2, 80],
  subscapular_mm: [2, 80],
  abdomen_mm: [2, 80],
  thigh_mm: [2, 80],
  triceps_mm: [2, 80],
  suprailiac_mm: [2, 80],
  resting_hr: [25, 150],
  hrv_ms: [1, 300],
  sleep_hours: [0, 24],
  vo2max: [10, 100],
} as const;
export const METRIC_TYPES = Object.keys(METRIC_RANGES) as [keyof typeof METRIC_RANGES, ...(keyof typeof METRIC_RANGES)[]];

export const SCAN_KINDS = ["dexa", "bod_pod", "underwater"] as const;
const Source = z
  .string()
  .max(20)
  .optional()
  .describe('Only the value from this source, as list_body_metrics shows it (e.g. "dexa", "tape"). Leave out for every value of the type that day.');

export const BodyMetrics = z
  .array(
    z.strictObject({
      type: z.enum(METRIC_TYPES),
      date: IsoDate,
      value: z.number(),
      scan: z
        .enum(SCAN_KINDS)
        .optional()
        .describe("Only with body_fat_pct: the value is from a DEXA, Bod Pod or underwater-weighing scan. The app uses it to correct tape and caliper estimates."),
    }),
  )
  .min(1)
  .max(60)
  .describe("weight_kg is kilograms: convert from pounds (lb ÷ 2.2046).");

export const BodyMetricKeys = z
  .array(z.strictObject({ type: z.enum(METRIC_TYPES), date: IsoDate, source: Source }))
  .min(1)
  .max(60)
  .describe("Which values to delete: type and date, and source to delete only one of that day's values.");

export const BodyMetricUpdates = z
  .array(
    z.strictObject({
      type: z.enum(METRIC_TYPES),
      date: IsoDate.describe("The entry's date now."),
      new_date: IsoDate.optional().describe("Move it to this day (replaces a value of that type there)."),
      value: z.number().optional().describe("New value, in the type's unit (kg, cm, mm, …). Leave out to keep it."),
      source: Source,
    }),
  )
  .min(1)
  .max(60);

export function checkMetrics(metrics: z.infer<typeof BodyMetrics>, today: string): Issue[] {
  const errors: Issue[] = [];
  metrics.forEach((m, i) => {
    const [min, max] = METRIC_RANGES[m.type];
    if (m.value < min || m.value > max) {
      const hint = m.type === "weight_kg" && m.value > max / 2 ? " (pounds? weight_kg is kilograms)" : "";
      errors.push({ path: `metrics[${i}].value`, message: `${m.type} ${m.value} is outside ${min}–${max}${hint}` });
    }
    if (m.date > today) errors.push({ path: `metrics[${i}].date`, message: `${m.date} is in the future` });
    if ("scan" in m && m.scan && m.type !== "body_fat_pct") errors.push({ path: `metrics[${i}].scan`, message: "scan goes only with body_fat_pct" });
  });
  return errors;
}
