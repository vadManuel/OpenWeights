import { type Exercise, canDo, catalogByNameOf, catalogNamesake, getExercise } from "./catalog";
import type { Constraint } from "./manage";
import { type Block, type HistoryImport, MAX_HISTORY_SETS, type NewExercise, type ProgramPlan, type SessionPlan, type WorkoutPlan } from "./plan";
import { type Gym, type Gyms, type Snapshot, gymEquipment, resolveGym } from "./snapshot";

export interface Issue {
  path: string;
  message: string;
}

export interface ValidationResult {
  errors: Issue[];
  warnings: Issue[];
}

export interface ValidationState {
  snapshot: Snapshot;
  gyms: Gyms; // stored gyms with pending changes applied
  constraints: Constraint[]; // stored constraints with pending changes applied
  custom: Exercise[]; // the user's custom exercises
  today: string; // YYYY-MM-DD
  /** Lines of encouragement the user has had lately (synced, and waiting to sync). */
  recentEncouragement?: string[];
  /** Lines of the plan or program being replaced: a resave may keep them. */
  keepEncouragement?: string[];
}

export function formatIssues(issues: Issue[]): string {
  return issues.map((i) => `- ${i.path ? `${i.path}: ` : ""}${i.message}`).join("\n");
}

const LIMITS = { rationale: 600, intent: 280, newExerciseInstructions: 600 };

/** Truncates long free text in place and reports it, instead of rejecting the plan. */
function truncate(obj: Record<string, unknown>, key: string, max: number, path: string, warnings: Issue[]) {
  const v = obj[key];
  if (typeof v === "string" && v.length > max) {
    obj[key] = v.slice(0, max - 1).trimEnd() + "…";
    warnings.push({ path, message: `shortened to ${max} characters` });
  }
}

function newExercisesToCatalog(list: NewExercise[] | undefined): Exercise[] {
  return (list ?? []).map((n) => ({
    ...n,
    aliases: [],
    staple: false,
    category: "strength",
    secondary_muscles: n.secondary_muscles ?? [],
    equipment_alternatives: n.equipment_alternatives ?? [],
    instructions: n.instructions,
    custom: true,
  }));
}

function* prescriptions(blocks: Block[], base: string) {
  for (const [i, b] of blocks.entries()) {
    for (const [j, p] of (b.exercises ?? []).entries()) yield { p, path: `${base}[${i}].exercises[${j}]` };
  }
}

/** Moves done both ways in a warm-up: one without the other is usually an oversight (#6). */
const PAIRED_MOVES: [string, string, string][] = [
  ["leg_swing", "lateral_leg_swing", "leg swings go front-to-back and side-to-side"],
];

function checkPairs(s: { blocks: Block[] }, sp: string, out: ValidationResult) {
  const ids = new Set([...prescriptions(s.blocks, `${sp}.blocks`)].map(({ p }) => p.exercise_id));
  for (const [a, b, why] of PAIRED_MOVES) {
    const [has, missing] = ids.has(a) && !ids.has(b) ? [a, b] : ids.has(b) && !ids.has(a) ? [b, a] : [];
    if (has && missing) out.warnings.push({ path: sp, message: `${has} without ${missing}: ${why}. Add ${missing} unless that's on purpose.` });
  }
}

function activeConstraints(list: Constraint[], date: string): Constraint[] {
  return list.filter((c) => (!c.since || c.since <= date) && (!c.until || c.until >= date));
}

function checkSession(
  s: Omit<SessionPlan, "date" | "encouragement"> & { date?: string },
  sp: string,
  state: ValidationState,
  extra: Exercise[],
  out: ValidationResult,
  isFirst: boolean,
) {
  const date = s.date ?? state.today;
  let gym: Gym | undefined;
  if (s.gym_id) {
    gym = state.gyms.gyms.find((g) => g.id === s.gym_id);
    if (!gym) {
      const ids = state.gyms.gyms.map((g) => `${g.id} (${g.name})`).join(", ");
      out.errors.push({ path: `${sp}.gym_id`, message: `unknown gym "${s.gym_id}". The user's gyms are: ${ids}` });
      return;
    }
  } else {
    gym = resolveGym(state.gyms, undefined, date);
  }
  const gymName = gym?.name ?? "bodyweight only";
  const owned = gymEquipment(gym);
  const custom = [...extra, ...state.custom];
  const constraints = activeConstraints(state.constraints, date);
  const setsByMuscle = new Map<string, number>();

  truncate(s as Record<string, unknown>, "intent", LIMITS.intent, `${sp}.intent`, out.warnings);
  checkPairs(s, sp, out);

  for (const [i, b] of s.blocks.entries()) {
    if (b.type !== "superset" || b.rounds === undefined) continue;
    const counts = (b.exercises ?? []).map((p) => p.sets.reduce((n, g) => n + g.count, 0));
    if (counts.some((c) => c !== b.rounds)) {
      out.warnings.push({ path: `${sp}.blocks[${i}].rounds`, message: `rounds ${b.rounds} doesn't match the set counts (${counts.join(", ")}); the app follows the set counts` });
    }
  }

  {
    for (const { p, path } of prescriptions(s.blocks, `${sp}.blocks`)) {
      const ex = getExercise(p.exercise_id, custom);
      if (!ex) {
        out.errors.push({
          path: `${path}.exercise_id`,
          message: `unknown exercise "${p.exercise_id}". Use an id from search_exercises, or define it in new_exercises.`,
        });
        continue;
      }
      const alternates: Exercise[] = [];
      for (const [k, id] of (p.alternates ?? []).entries()) {
        const alt = getExercise(id, custom);
        if (alt) alternates.push(alt);
        else out.errors.push({ path: `${path}.alternates[${k}]`, message: `unknown exercise "${id}"` });
      }

      // Sets must match how the exercise is measured.
      let hasTop = false;
      for (const [k, g] of p.sets.entries()) {
        const gp = `${path}.sets[${k}]`;
        // hold: true exercises take either reps or time_s (a timed hold), set group by set group.
        const asHold = ex.hold === true && g.time_s !== undefined && g.reps === undefined;
        if ((ex.measure === "time" || ex.measure === "load_time") && g.time_s === undefined) {
          out.errors.push({ path: gp, message: `${ex.name} is measured in time: set time_s` });
        } else if (ex.measure === "load_distance" && g.distance_m === undefined) {
          out.errors.push({ path: gp, message: `${ex.name} is measured by distance: set distance_m` });
        } else if (["load_reps", "bodyweight", "reps"].includes(ex.measure) && g.reps === undefined && !asHold) {
          out.errors.push({
            path: gp,
            message: ex.hold
              ? `${ex.name} is measured in reps or, as a hold, in seconds: set reps or time_s`
              : g.time_s !== undefined
                ? `${ex.name} can't be done as a hold: set reps (exercises with hold: true take time_s)`
                : `${ex.name} is measured in reps: set reps`,
          });
        }
        if (g.intensity.pct_e1rm !== undefined && (ex.measure !== "load_reps" || asHold)) {
          out.errors.push({ path: `${gp}.intensity`, message: `pct_e1rm only works for loaded exercises; use rpe for ${ex.name}` });
        }
        if (g.intensity.pct_of_top !== undefined && !hasTop) {
          out.errors.push({ path: `${gp}.intensity`, message: `pct_of_top needs an earlier set group with kind "top"` });
        }
        if (g.kind === "top") hasTop = true;
        // Stretches aren't hard sets: they don't count against a muscle's recovery.
        if ((k === 0 || g.kind !== "drop") && ex.pattern !== "mobility") {
          for (const m of ex.primary_muscles) setsByMuscle.set(m, (setsByMuscle.get(m) ?? 0) + g.count);
        }
      }
      if (p.progression === "fixed" && !p.sets.every((g) => g.intensity.load !== undefined || g.intensity.bodyweight)) {
        out.warnings.push({ path: `${path}.progression`, message: "progression fixed is meant for sets with a fixed load" });
      }
      if (p.progression === "double" && !p.sets.some((g) => Array.isArray(g.reps))) {
        out.warnings.push({ path: `${path}.progression`, message: "progression double needs a rep range (e.g. [10, 12]): the weight goes up once every set reaches the top" });
      }

      // The gym must be able to do it, or one of the alternates.
      if (!canDo(ex, owned)) {
        const fit = alternates.find((a) => canDo(a, owned));
        const missing = ex.equipment.filter((i) => !owned.has(i));
        if (fit) {
          out.warnings.push({
            path: `${path}.exercise_id`,
            message: `${gymName} has no ${missing.join(", ")}; the app will use the alternate ${fit.name}`,
          });
        } else {
          out.errors.push({
            path: `${path}.exercise_id`,
            message: `${gymName} can't do ${ex.name} (needs ${missing.join(", ")}). Pick an exercise from search_exercises with gym_id "${gym?.id ?? ""}", or add an alternate the gym can do.`,
          });
        }
      }

      // Constraints: injuries and avoid lists.
      for (const c of constraints) {
        const byId = c.exercise_ids?.includes(ex.id) ?? false;
        // A stretch for an injured area is usually what the constraint wants (a daily hip routine):
        // it conflicts only when the constraint names that stretch.
        const byMuscle = ex.pattern !== "mobility" && (c.muscles ?? []).some((m) => ex.primary_muscles.includes(m));
        if (!byId && !byMuscle) continue;
        const label = c.description ? `"${c.description}"` : `${c.kind} constraint`;
        const blocking =
          (byId && (c.kind === "avoid_exercise" || c.kind === "avoid_movement" || c.kind === "injury")) ||
          (c.kind === "injury" && c.severity === "severe");
        const issue = { path: `${path}.exercise_id`, message: `${ex.name} conflicts with ${label}` };
        if (blocking) out.errors.push({ ...issue, message: `${issue.message}. Choose a different exercise.` });
        else out.warnings.push({ ...issue, message: `${issue.message}. Keep it conservative and tell the user why it's included.` });
      }
    }
  }

  // Recovery: only meaningful for the next session.
  if (isFirst) {
    const recovery = (state.snapshot.recovery as { muscle: string; recovery_pct: number }[] | undefined) ?? [];
    for (const r of recovery) {
      const sets = setsByMuscle.get(r.muscle) ?? 0;
      if (r.recovery_pct < 40 && sets >= 3) {
        out.warnings.push({
          path: sp,
          message: `${sets} hard sets for ${r.muscle}, which is only ${r.recovery_pct}% recovered`,
        });
      }
    }
  }

  const target = (state.snapshot.schedule as { session_minutes?: number } | undefined)?.session_minutes;
  if (target && s.estimated_minutes > target * 1.25) {
    out.warnings.push({
      path: `${sp}.estimated_minutes`,
      message: `${s.estimated_minutes} min is well over the user's usual ${target} min`,
    });
  }
}

function checkCommon(
  based_on: string,
  newExercises: NewExercise[] | undefined,
  state: ValidationState,
  out: ValidationResult,
): Exercise[] {
  if (based_on !== state.snapshot.snapshot_id) {
    out.warnings.push({
      path: "based_on_snapshot_id",
      message: `the latest data is ${state.snapshot.snapshot_id} (as of ${state.snapshot.as_of}); call get_training_context again if recent training matters`,
    });
  }
  for (const [i, n] of (newExercises ?? []).entries()) {
    if (getExercise(n.id, state.custom)) {
      out.errors.push({ path: `new_exercises[${i}].id`, message: `"${n.id}" already exists; use it directly` });
      continue;
    }
    // A custom copy of a catalog exercise splits the user's history and hides its hold and
    // swap options: use the catalog one (#6).
    const same = catalogByNameOf(n.name);
    const near = same ?? catalogNamesake(n);
    if (near) {
      const ex = getExercise(near)!;
      const hold = ex.hold ? " It can be a timed hold too: set time_s instead of reps." : "";
      if (same) {
        out.errors.push({
          path: `new_exercises[${i}]`,
          message: `"${n.name}" is already in the catalog as ${ex.id} (${ex.name}). Use that id and drop this entry.${hold}`,
        });
      } else {
        out.warnings.push({
          path: `new_exercises[${i}].id`,
          message: `"${n.id}" looks like the catalog's ${ex.id} (${ex.name}). If it's the same move, use that id instead.${hold}`,
        });
      }
    }
    truncate(n as Record<string, unknown>, "instructions", LIMITS.newExerciseInstructions, `new_exercises[${i}].instructions`, out.warnings);
  }
  return newExercisesToCatalog(newExercises);
}

/**
 * An exercise name without the numbering some plans put in front ("1a. Bench Press",
 * "A1: Row", "B2) Curl", "A1 Bench Press"): blocks already set the order and supersets.
 * Leaves names like "T-Bar Row" or "21s" alone.
 */
export function plainExerciseName(name: string): string {
  const cleaned = name
    .replace(/^\s*[A-Za-z]?\d{1,2}[A-Za-z]?\s*[.):\u2013\u2014-]\s+/, "")
    .replace(/^\s*[A-Za-z]\d{1,2}[a-z]?\s+(?=[A-Z])/, "");
  return cleaned.trim() || name.trim();
}

/** Drops numbering from every exercise name in a plan's sessions and new exercises. */
function plainNames(sessions: { blocks: { exercises?: { name: string }[] }[] }[], newExercises?: { name: string }[]) {
  for (const s of sessions) for (const b of s.blocks) for (const e of b.exercises ?? []) e.name = plainExerciseName(e.name);
  for (const n of newExercises ?? []) n.name = plainExerciseName(n.name);
}

/** "You've got this!" and "you've got this" are the same line. */
export function normalizeLine(s: string): string {
  return s.toLowerCase().normalize("NFKD").replace(/[^\p{L}\p{N}]+/gu, " ").trim();
}

/** The same line, or one that only changes its ending (same first five words). */
function sameLine(a: string, b: string): boolean {
  if (a === b) return true;
  const wa = a.split(" "), wb = b.split(" ");
  return wa.length >= 6 && wb.length >= 6 && wa.slice(0, 5).join(" ") === wb.slice(0, 5).join(" ");
}

/**
 * Signs a line is an instruction, not encouragement: a number with a unit ("40 lb", "20 min",
 * "3 x 10"), a pain score, RPE, or a warm-up. Words like reps and sets stay: they make good wordplay.
 */
const INSTRUCTION_SIGNS: [RegExp, string][] = [
  [/\b\d+(?:\.\d+)?\s*(?:lbs?|kg|kgs|min|mins|minutes?|secs?|seconds?|mi|miles?|km|%)(?![\p{L}])/iu, "a load, time or distance"],
  [/\b\d+\s*[x×]\s*\d+\b/i, "a set scheme"],
  [/\b\d+\s*\/\s*10\b/, "a pain or effort score"],
  [/\brpe\b/i, "RPE"],
  [/\b(?:warm|cool)[\s-]?(?:up|down)s?\b/i, "a warm-up or cool-down"],
];

/** Every workout gets a line of its own (#20): none repeats a recent one or another in the call. */
function checkEncouragement(lines: { text: string; path: string }[], state: ValidationState, out: ValidationResult) {
  const recent = (state.recentEncouragement ?? []).map(normalizeLine);
  const keep = (state.keepEncouragement ?? []).map(normalizeLine);
  const seen: string[] = [];
  for (const l of lines) {
    const n = normalizeLine(l.text);
    if (!keep.some((k) => sameLine(k, n)) && recent.some((r) => sameLine(r, n))) {
      out.errors.push({ path: l.path, message: `"${l.text}" repeats a recent line of encouragement; write a new one` });
    } else if (seen.some((r) => sameLine(r, n))) {
      out.errors.push({ path: l.path, message: "repeats another line in this call; each workout gets its own" });
    }
    const sign = INSTRUCTION_SIGNS.find(([re]) => re.test(l.text));
    if (sign) {
      out.warnings.push({
        path: l.path,
        message: `reads like an instruction (${sign[1]}). Loads, times and warm-ups belong in intent; keep this line about why the workout matters to them`,
      });
    }
    seen.push(n);
  }
}

/** Validates (and lightly normalizes, in place) a workout plan. */
export function validatePlan(plan: WorkoutPlan, state: ValidationState): ValidationResult {
  const out: ValidationResult = { errors: [], warnings: [] };
  plainNames(plan.sessions, plan.new_exercises);
  truncate(plan as Record<string, unknown>, "rationale", LIMITS.rationale, "rationale", out.warnings);
  const extra = checkCommon(plan.based_on_snapshot_id, plan.new_exercises, state, out);
  const order = plan.sessions
    .map((s, i) => ({ s, i }))
    .sort((a, b) => (a.s.date ?? "9999").localeCompare(b.s.date ?? "9999") || a.i - b.i);
  for (const { s, i } of order) {
    checkSession(s, `sessions[${i}]`, state, extra, out, i === order[0]!.i);
  }
  checkEncouragement(plan.sessions.map((s, i) => ({ text: s.encouragement, path: `sessions[${i}].encouragement` })), state, out);
  plan.sessions.forEach((s, i) =>
    s.blocks.forEach((b, k) => {
      if (b.progression === "auto") {
        out.warnings.push({ path: `sessions[${i}].blocks[${k}].progression`, message: "cardio progression auto grows across a program's weeks; in a one-off workout it stays as planned" });
      }
    }),
  );
  return out;
}

/** Validates (and lightly normalizes, in place) a multi-week program. */
export function validateProgram(program: ProgramPlan, state: ValidationState): ValidationResult {
  const out: ValidationResult = { errors: [], warnings: [] };
  plainNames(program.templates, program.new_exercises);
  truncate(program as Record<string, unknown>, "intent", LIMITS.rationale, "intent", out.warnings);
  const extra = checkCommon(program.based_on_snapshot_id, program.new_exercises, state, out);
  program.templates.forEach((t, i) => checkSession(t, `templates[${i}]`, state, extra, out, false));
  checkEncouragement(
    program.weeks.flatMap((w, i) => w.encouragement.map((text, k) => ({ text, path: `weeks[${i}].encouragement[${k}]` }))),
    state,
    out,
  );
  program.templates.forEach((t, i) =>
    t.blocks.forEach((b, k) => {
      if (b.progression === "auto" && b.max_minutes === undefined && b.max_distance === undefined) {
        out.warnings.push({ path: `templates[${i}].blocks[${k}]`, message: "cardio progression auto with no max_minutes or max_distance keeps growing about 10% a session; set a ceiling" });
      }
    }),
  );
  if (program.days && program.days.length !== program.rotation.length) {
    out.warnings.push({ path: "days", message: `${program.days.length} days but ${program.rotation.length} sessions in the rotation` });
  }
  return out;
}


/** Checks a history import: known exercises, something in every session, unique ids. */
export function validateHistory(h: HistoryImport, state: ValidationState): ValidationResult {
  const out: ValidationResult = { errors: [], warnings: [] };
  for (const [i, n] of (h.new_exercises ?? []).entries()) {
    if (getExercise(n.id, state.custom)) out.warnings.push({ path: `new_exercises[${i}].id`, message: `"${n.id}" already exists; kept as is` });
  }
  const extra = newExercisesToCatalog((h.new_exercises ?? []).filter((n) => !getExercise(n.id, state.custom)));
  const seen = new Set<string>();
  let sets = 0;
  h.sessions.forEach((s, i) => {
    const path = `sessions[${i}]`;
    if (seen.has(s.external_id)) out.errors.push({ path: `${path}.external_id`, message: `"${s.external_id}" appears twice` });
    seen.add(s.external_id);
    if (!s.exercises?.length && !s.cardio?.length) out.errors.push({ path, message: "a session needs exercises or cardio" });
    if (s.ended_at && s.ended_at < s.started_at) out.errors.push({ path: `${path}.ended_at`, message: "ends before it starts" });
    s.exercises?.forEach((e, j) => {
      sets += e.sets.length;
      if (!getExercise(e.exercise_id, [...state.custom, ...extra])) {
        out.errors.push({
          path: `${path}.exercises[${j}].exercise_id`,
          message: `unknown exercise "${e.exercise_id}": use search_exercises, or add it to new_exercises`,
        });
      }
    });
  });
  if (sets > MAX_HISTORY_SETS) out.errors.push({ path: "sessions", message: `${sets} sets in one call; send at most ${MAX_HISTORY_SETS} (fewer sessions per call)` });
  return out;
}
