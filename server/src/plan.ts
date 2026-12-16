/**
 * Input schemas for plans, programs, and gym changes (docs/plan-schema.md).
 *
 * Structural rules live here, so the MCP SDK rejects malformed input with
 * "message at path" errors the assistant can act on. Rules that need context
 * (catalog, gyms, constraints, recovery) live in validate.ts.
 */
import { z } from "zod";
import {
  CARDIO_MODALITIES,
  EQUIPMENT,
  EQUIPMENT_CHOICES,
  EQUIPMENT_COVERAGE,
  LEGACY_MACHINE_IDS,
  MACHINE_IDS,
  MEASURES,
  MUSCLES,
  PATTERNS,
  normalizeEquipment,
} from "./catalog";

// Equipment and pattern ids are plain strings in the published schema (the full
// lists would be repeated in every tool definition) and checked here instead.
const EQUIPMENT_SET = new Set<string>(EQUIPMENT);
const PATTERN_SET = new Set<string>(PATTERNS);
const MEASURE_SET = new Set<string>(MEASURES);

const Day = z.enum(["mon", "tue", "wed", "thu", "fri", "sat", "sun"]);
const EquipmentId = z.string().transform(normalizeEquipment).superRefine((v, ctx) => {
  if (!EQUIPMENT_SET.has(v)) {
    ctx.addIssue({ code: "custom", message: `unknown equipment "${v}". Valid ids: ${EQUIPMENT_CHOICES.join(", ")}` });
  }
});
const MuscleGroup = z.enum(MUSCLES);
const IsoDate = z.iso.date();
const int = (min: number, max: number) => z.number().int().min(min).max(max);

const defined = (o: Record<string, unknown>, keys: string[]) => keys.filter((k) => o[k] !== undefined);

// ── Lifting ────────────────────────────────────────────────────────────────

const LOAD_KEYS = ["rpe", "pct_e1rm", "pct_of_top", "load"];

export const Intensity = z
  .strictObject({
    rpe: z.number().min(5).max(10).optional().describe("Target RPE, 5–10. Preferred for working sets."),
    pct_e1rm: z.number().min(0.5).max(1).optional().describe("Fraction of estimated 1RM, e.g. 0.8."),
    pct_of_top: z.number().min(0.5).max(1).optional().describe("Back-off sets: fraction of today's top set."),
    load: z.number().min(-500).max(2000).optional().describe("A weight in the user's units: with progression fixed, the weight every time (suggested for warm-up and cool-down blocks instead of rpe); with progression double, the starting weight."),
    bodyweight: z.boolean().optional().describe("No external load. rpe optional."),
    assisted: z.boolean().optional().describe("App picks the assistance. Needs rpe."),
  })
  .describe("Set exactly one of rpe, pct_e1rm, pct_of_top, load; bodyweight and assisted combine with rpe.")
  .superRefine((v, ctx) => {
    const set = defined(v, LOAD_KEYS);
    if (set.length > 1 || (set.length === 0 && !v.bodyweight)) {
      ctx.addIssue({
        code: "custom",
        message: `set exactly one of rpe, pct_e1rm, pct_of_top, load (got ${set.length ? set.join(" and ") : "none"})`,
      });
    }
    if (v.assisted && v.rpe === undefined) ctx.addIssue({ code: "custom", message: "assisted needs rpe" });
    if ((v.bodyweight || v.assisted) && set.some((k) => k !== "rpe")) {
      ctx.addIssue({ code: "custom", message: "bodyweight/assisted combine only with rpe" });
    }
  });

const Reps = z.union([
  int(1, 50),
  z
    .tuple([int(1, 50), int(1, 50)])
    .refine(([a, b]) => a <= b, "rep range must be [low, high]"),
]);

export const SetGroup = z
  .strictObject({
    count: int(1, 10).describe("Number of sets in this group."),
    kind: z.enum(["working", "top", "backoff", "amrap", "drop"]).optional(),
    reps: Reps.optional().describe("Reps, or a range [low, high]. Per side if per_side."),
    time_s: int(5, 3600).optional().describe("For timed work, and for a hold on exercises search_exercises marks hold: true (time_s instead of reps)."),
    distance_m: z.number().min(1).max(5000).optional().describe("For carries and sled work."),
    intensity: Intensity,
  })
  .superRefine((v, ctx) => {
    if (v.reps === undefined && v.time_s === undefined && v.distance_m === undefined) {
      ctx.addIssue({ code: "custom", message: "set reps, time_s, or distance_m" });
    }
  });

export const Prescription = z.strictObject({
  exercise_id: z.string().min(1).describe("Exact id from search_exercises, or a custom:<slug> from new_exercises."),
  name: z.string().min(1).max(80).describe("The exercise's plain name. No numbering like \"1a.\" or \"A1:\": blocks set the order and supersets."),
  sets: z.array(SetGroup).min(1).max(6),
  rest_s: int(0, 600).optional(),
  alternates: z
    .array(z.string())
    .max(3)
    .optional()
    .describe("Pre-approved swaps, best first. The app uses one if the gym can't do the main exercise."),
  tempo: z
    .string()
    .regex(/^[0-9X]-[0-9X]-[0-9X]-[0-9X]$/, 'tempo looks like "3-1-1-0"')
    .optional(),
  per_side: z.boolean().optional(),
  progression: z.enum(["auto", "double", "fixed"]).optional().describe(
    "auto (default): the app sets the weight from rpe and the user's current strength, and raises it as they get stronger. " +
      "double: give a rep range and a starting weight (load) or rpe; the app keeps last time's weight until every set reaches the top of the range, then goes up one step on the gym's equipment (counted within a program from its start). " +
      "fixed: load every time (warm-ups, cool-downs, rehab, tests).",
  ),
  cue: z.string().max(140).optional(),
});

// ── Cardio ─────────────────────────────────────────────────────────────────

const TARGET_KEYS = ["zone", "zone_range", "pace", "power_w", "rpe"];

export const CardioTarget = z
  .strictObject({
    zone: int(1, 5).optional(),
    zone_range: z.tuple([int(1, 5), int(1, 5)]).optional(),
    pace: z
      .string()
      .regex(/^\d{1,2}:\d{2}\/(mi|km|500m|100m|100yd)$/, 'pace looks like "8:00/mi", "1:55/500m"')
      .optional(),
    power_w: z.number().min(20).max(1500).optional(),
    rpe: z.number().min(1).max(10).optional(),
  })
  .describe("Set exactly one of zone, zone_range, pace, power_w, rpe.")
  .superRefine((v, ctx) => {
    const set = defined(v, TARGET_KEYS);
    if (set.length !== 1) {
      ctx.addIssue({
        code: "custom",
        message: `set exactly one of zone, zone_range, pace, power_w, rpe (got ${set.length ? set.join(" and ") : "none"})`,
      });
    }
  });

/** Cardio modalities with a machine resistance: the level, or a rower's or ski erg's damper. */
export const RESISTANCE_KIND: Record<string, "level" | "damper"> = {
  elliptical: "level",
  bike: "level",
  stair: "level",
  row: "damper",
  ski_erg: "damper",
};
const RESISTANCE_MODALITIES = Object.keys(RESISTANCE_KIND).join(", ");

export const Resistance = z.number().min(0).max(100);

/**
 * Why resistance doesn't fit a modality, or undefined when it does. Levels run 0–100
 * (most machines 1–20); dampers 1–10. A bike outdoors has no level.
 */
export function resistanceIssue(modality: string | undefined, indoor: boolean | undefined, resistance: number): string | undefined {
  const kind = modality ? RESISTANCE_KIND[modality] : undefined;
  if (!kind) return `resistance is for ${RESISTANCE_MODALITIES} (not ${modality ?? "this modality"})`;
  if (modality === "bike" && indoor === false) return "resistance is for an indoor bike";
  if (kind === "damper" && (resistance < 1 || resistance > 10)) return `the damper on a ${modality === "row" ? "rower" : "ski erg"} runs 1–10 (got ${resistance})`;
  return undefined;
}

export const CLIMB_KINDS = ["boulder", "rope"] as const;
export const CLIMB_SCALES = ["v", "font", "vrange", "yds", "ydspm", "french", "colors"] as const;
export const MAX_CLIMBS = 60;

/** One problem or route the user worked on in a climbing session. */
export const Climb = z
  .strictObject({
    kind: z.enum(CLIMB_KINDS),
    grade: z.string().trim().min(1).max(16).describe('As the gym writes it: "V4", "6B+", "V2–V4", "5.10c", "5.10+", "6b+", or a color like "Blue".'),
    scale: z
      .enum(CLIMB_SCALES)
      .describe("v: V grades. font: Fontainebleau (6B+). vrange: a V range (V2–V4). yds: 5.10c. ydspm: 5.10+ / 5.10-. french: sport 6b+. colors: the gym's color circuit."),
    rank: int(1, 100).optional().describe("colors: the color's place in the gym's circuit, 1 = easiest."),
    tries: int(1, 1000),
    sent: int(0, 1000).describe("How many of the tries were sends (≤ tries)."),
  })
  .superRefine((c, ctx) => {
    if (c.sent > c.tries) ctx.addIssue({ code: "custom", path: ["sent"], message: `sent (${c.sent}) can't be more than tries (${c.tries})` });
  });

const segmentFields = {
  duration_s: int(10, 6 * 3600).optional(),
  distance: z
    .number()
    .positive()
    .max(200_000)
    .optional()
    .describe("In the user's distance unit; meters for row/ski; the swim unit for swims."),
  target: CardioTarget.optional(),
  incline_pct: z
    .number()
    .min(-5)
    .max(40)
    .optional()
    .describe("Treadmill incline in % for this segment (walks, runs, hikes on a treadmill), e.g. 12. Not an intensity target: set it beside target."),
};
const SEGMENT_KINDS = ["warmup", "steady", "work", "recover", "cooldown"] as const;

export const PlainSegment = z
  .strictObject({ kind: z.enum(SEGMENT_KINDS), ...segmentFields })
  .superRefine((v, ctx) => {
    if (v.duration_s === undefined && v.distance === undefined) {
      ctx.addIssue({ code: "custom", message: "set duration_s or distance" });
    }
  });

export const Segment = z
  .strictObject({
    kind: z.enum([...SEGMENT_KINDS, "repeat"]),
    ...segmentFields,
    times: int(2, 30).optional().describe("repeat only."),
    segments: z.array(PlainSegment).min(1).max(6).optional().describe("repeat only: the segments to repeat."),
  })
  .superRefine((v, ctx) => {
    if (v.kind === "repeat") {
      if (v.times === undefined || !v.segments?.length) {
        ctx.addIssue({ code: "custom", message: "repeat needs times and segments" });
      }
    } else {
      if (v.times !== undefined || v.segments !== undefined) {
        ctx.addIssue({ code: "custom", message: "times and segments are only for kind: repeat" });
      }
      if (v.duration_s === undefined && v.distance === undefined) {
        ctx.addIssue({ code: "custom", message: "set duration_s or distance" });
      }
    }
  });

// ── Blocks and sessions ────────────────────────────────────────────────────

const BLOCK_RULES: Record<string, [number, number]> = { straight: [1, 1], superset: [2, 4], circuit: [1, 10] };

/** One flat block shape: which fields apply depends on `type`. */
export const Block = z
  .strictObject({
    type: z.enum(["straight", "superset", "circuit", "cardio"]).describe(
      "straight: 1 exercise, all sets. superset: 2–4 exercises alternated. circuit: rounds/amrap/emom. cardio: segments.",
    ),
    phase: z.enum(["warmup", "main", "cooldown"]).optional().describe(
      "Default main. warmup/cooldown blocks are optional rounds the user can skip in one tap; the app runs them first/last whatever their order. Leave them out unless useful. Give their loaded moves a fixed load (progression: fixed) or bodyweight, not rpe. Mobility moves: search_exercises with pattern mobility.",
    ),
    exercises: z.array(Prescription).max(10).optional().describe("straight, superset, circuit."),
    rest_between_s: int(0, 300).optional().describe("superset: rest between exercises in a round."),
    format: z.enum(["rounds", "amrap", "emom"]).optional().describe("circuit only."),
    rounds: int(1, 20).optional().describe("circuit rounds. On a superset, optional and should match each exercise's set count."),
    time_cap_s: int(60, 3600).optional().describe("circuit amrap/emom."),
    rest_between_rounds_s: int(0, 600).optional(),
    modality: z.enum(CARDIO_MODALITIES).optional().describe("cardio only."),
    indoor: z.boolean().optional(),
    segments: z.array(Segment).max(30).optional().describe("cardio only."),
    resistance: Resistance.optional().describe(
      "Machine resistance for the whole block: the level on an elliptical, indoor bike or stair climber; the damper (1–10) on a rower or ski erg. The app pre-fills it; the user changes it on the day.",
    ),
    progression: z.enum(["auto", "fixed"]).optional().describe(
      "cardio only. fixed (default): as planned every time (a program's week cardio_scale still applies). auto (in a program): after each session the user finished and called easy or about right, the main part grows about 10% next time (longer steady and work pieces, one more interval round); hard keeps it, hard twice backs off a little. Warm-up and cool-down pieces never change. Set max_minutes or max_distance as the ceiling.",
    ),
    max_minutes: z.number().min(5).max(600).optional().describe("cardio auto: the most the whole block may grow to, in minutes."),
    max_distance: z.number().positive().max(200_000).optional().describe("cardio auto: the most the block's distance may grow to, in the segments' distance unit."),
  })
  .superRefine((b, ctx) => {
    const issue = (message: string) => ctx.addIssue({ code: "custom", message });
    if (b.type === "cardio") {
      if (!b.modality || !b.segments?.length) issue("cardio blocks need modality and segments");
      if (b.exercises) issue("cardio blocks don't take exercises");
      if (b.resistance !== undefined && b.modality) {
        const why = resistanceIssue(b.modality, b.indoor, b.resistance);
        if (why) issue(why);
      }
      return;
    }
    if (b.resistance !== undefined) issue("resistance is for cardio blocks");
    if (b.progression || b.max_minutes !== undefined || b.max_distance !== undefined) issue("progression, max_minutes and max_distance on a block are for cardio blocks");
    const [min, max] = BLOCK_RULES[b.type]!;
    const n = b.exercises?.length ?? 0;
    if (n < min || n > max) issue(`${b.type} blocks take ${min === max ? min : `${min}–${max}`} exercise${max > 1 ? "s" : ""} (got ${n})`);
    if (b.segments || b.modality) issue("segments and modality are for cardio blocks");
    if (b.type === "circuit") {
      if (!b.format) issue("circuit blocks need format");
      else if (b.format === "rounds" && b.rounds === undefined) issue("format rounds needs rounds");
      else if (b.format !== "rounds" && b.time_cap_s === undefined) issue(`format ${b.format} needs time_cap_s`);
    } else if (b.type === "superset") {
      // "3 rounds" is how people describe supersets; accept it (format "rounds" too).
      if ((b.format && b.format !== "rounds") || b.time_cap_s) issue("a timed superset is a circuit: use type circuit with format amrap or emom");
    } else if (b.format || b.rounds || b.time_cap_s) {
      issue("format, rounds, and time_cap_s are for circuit blocks");
    }
  });
export type Block = z.infer<typeof Block>;

/** Titles fit the app's headline and Start button (#19). */
export const SESSION_NAME_MAX = 24;
export const PROGRAM_NAME_MAX = 32;
export const ENCOURAGEMENT_MAX = 140;

/** What the line is for and how to write it (#20). The assistant reads only this, so it carries examples. */
export const ENCOURAGEMENT_HOW = [
  "Words of support, shown full screen for a few seconds as the workout starts: the one line that makes this user glad they came.",
  "Its job is feeling, not instructions. No loads, paces, times, warm-ups, injury cautions or form cues: those go in intent.",
  "Draw on what matters to this user: their goals in their own words, their history, people and events they've mentioned, why today's work matters to them.",
  "One idea, about 60–100 characters (140 at most), second person, plain and warm. Vary the kind of line: belief, a callback to something they said or did, " +
    "the long game, light humour, gratitude, a nudge on a hard day. Wordplay is welcome, reps and sets included.",
  "Lines for days or weeks ahead are read on that day: say only what will still be true then. No streak counts, assumed progress, or numbers that may change.",
  "Never a generic slogan or guilt.",
  'Like: "Every rep today is a vote for the person you said you want to be in October." / "Slow miles now, so the knee says yes to fast ones later." / ' +
    '"You missed your old grip. It missed you too. Go get reacquainted."',
  'Not like: "Knee warm-up first, then 20 easy minutes." (instructions: intent) / "Seven weeks in a row!" (written ahead, may not be true) / "No pain, no gain!" (a slogan).',
  `Each line must be new: not a repeat of the snapshot's recent_encouragement or of another line in this call.`,
].join(" ");
export const Encouragement = z
  .string()
  .trim()
  .min(8, "write a sentence of encouragement")
  .max(ENCOURAGEMENT_MAX, `keep encouragement to ${ENCOURAGEMENT_MAX} characters`);

export const SessionPlan = z.strictObject({
  ref: z.string().regex(/^[A-Za-z0-9_-]{1,8}$/, 'ref is a short id like "A"'),
  name: z
    .string()
    .min(1)
    .max(SESSION_NAME_MAX, `session names are at most ${SESSION_NAME_MAX} characters ("Upper A", "Lower B: Heavy"); put the rest in intent`)
    .describe(`Short title, ≤ ${SESSION_NAME_MAX} characters, e.g. "Upper A". Details go in intent.`),
  date: IsoDate.optional().describe("Suggested date (YYYY-MM-DD). The user can move it."),
  gym_id: z.string().optional().describe("Gym id. Default: gyms.by_day for the date, else the default gym."),
  estimated_minutes: int(5, 240),
  intent: z.string().max(1000).optional().describe("Coach note shown at the start, ≤ 280 chars."),
  warmup: z.enum(["auto", "none"]).optional().describe("Reserved; the app adds no warm-up by itself. Plan one as phase: warmup blocks (ramp-up sets included) if wanted."),
  encouragement: Encouragement.describe(ENCOURAGEMENT_HOW),
  blocks: z.array(Block).min(1).max(16),
});
export type SessionPlan = z.infer<typeof SessionPlan>;

export const NewExercise = z.strictObject({
  id: z.string().regex(/^custom:[a-z0-9_]{2,60}$/, 'new exercise ids look like "custom:half_kneeling_cable_press"'),
  name: z.string().min(1).max(80),
  pattern: z.string().refine((v) => PATTERN_SET.has(v), { message: `unknown pattern. Valid: ${PATTERNS.join(", ")}` }),
  measure: z.string().refine((v) => MEASURE_SET.has(v), { message: `unknown measure. Valid: ${MEASURES.join(", ")}` }),
  primary_muscles: z.array(MuscleGroup).min(1).max(4),
  secondary_muscles: z.array(MuscleGroup).max(6).optional(),
  equipment: z.array(EquipmentId).max(6),
  equipment_alternatives: z.array(z.array(EquipmentId).max(6)).max(4).optional(),
  instructions: z.string().min(1).max(1200),
});
export type NewExercise = z.infer<typeof NewExercise>;

const uniqueRefs = (sessions: { ref: string }[], ctx: z.RefinementCtx, field: string) => {
  const seen = new Set<string>();
  sessions.forEach((s, i) => {
    if (seen.has(s.ref)) ctx.addIssue({ code: "custom", path: [field, i, "ref"], message: `duplicate ref "${s.ref}"` });
    seen.add(s.ref);
  });
};

export const WorkoutPlan = z
  .strictObject({
    schema_version: z.literal("1.0").optional(),
    based_on_snapshot_id: z.string().min(1).describe("snapshot_id from get_training_context."),
    program_id: z.string().optional().describe("Set when these sessions belong to the current program."),
    supersedes: z.array(z.string()).max(10).optional().describe("plan_ids this replaces."),
    rationale: z.string().min(1).max(3000).describe("Why this plan, ≤ 600 chars. Shown to the user."),
    sessions: z.array(SessionPlan).min(1).max(7),
    new_exercises: z
      .array(NewExercise)
      .max(10)
      .optional()
      .describe("Only for moves search_exercises doesn't have. Never a copy of a catalog exercise (the plan is refused); one exercise per move, not two directions in one."),
  })
  .superRefine((v, ctx) => uniqueRefs(v.sessions, ctx, "sessions"));
export type WorkoutPlan = z.infer<typeof WorkoutPlan>;

export const ProgramPlan = z
  .strictObject({
    schema_version: z.literal("1.0").optional(),
    based_on_snapshot_id: z.string().min(1),
    replaces_program_id: z.string().optional(),
    name: z
      .string()
      .min(1)
      .max(PROGRAM_NAME_MAX, `program names are at most ${PROGRAM_NAME_MAX} characters; put the rest in intent`)
      .describe(`Short title, ≤ ${PROGRAM_NAME_MAX} characters.`),
    intent: z.string().min(1).max(3000).describe("Goal, split, and how it progresses, ≤ 600 chars."),
    start_date: IsoDate.describe(
      "First day of the program. Weeks run Monday to Sunday: week 1 is start_date to that Sunday (shorter if it starts mid-week), week 2 starts the next Monday.",
    ),
    split: z.string().min(1).max(80),
    days: z.array(Day).max(7).optional(),
    templates: z.array(SessionPlan.omit({ date: true, encouragement: true })).min(1).max(7),
    rotation: z.array(z.string()).min(1).max(14).describe('Weekly order of template refs, e.g. ["A","B","C","D"].'),
    weeks: z
      .array(
        z.strictObject({
          week: int(1, 16),
          phase: z.enum(["accumulation", "intensification", "realization", "deload", "test"]),
          rpe_offset: z.number().min(-2).max(1).optional(),
          volume_scale: z.number().min(0.4).max(1.3).optional(),
          cardio_scale: z
            .number()
            .min(0.4)
            .max(1.5)
            .optional()
            .describe("Multiplies this week's cardio: steady and work pieces get longer (or shorter), intervals get more (or fewer) rounds; warm-ups and cool-downs stay. E.g. 1, 1.1, 1.2, 0.7 for an easier week. With progression auto, use it mainly for easier weeks: the app already adds time as sessions go well."),
          note: z.string().max(280).optional(),
          encouragement: z
            .array(Encouragement)
            .min(1)
            .max(14)
            .describe(`One line per workout this week, in rotation order (as many as rotation has). ${ENCOURAGEMENT_HOW}`),
        }),
      )
      .min(1)
      .max(16),
    new_exercises: z
      .array(NewExercise)
      .max(10)
      .optional()
      .describe("Only for moves search_exercises doesn't have. Never a copy of a catalog exercise (the plan is refused); one exercise per move, not two directions in one."),
  })
  .superRefine((v, ctx) => {
    uniqueRefs(v.templates, ctx, "templates");
    v.weeks.forEach((w, i) => {
      if (w.encouragement.length !== v.rotation.length) {
        ctx.addIssue({
          code: "custom",
          path: ["weeks", i, "encouragement"],
          message: `week ${w.week} has ${w.encouragement.length} lines of encouragement for ${v.rotation.length} workouts; write one per workout`,
        });
      }
    });
    const refs = new Set(v.templates.map((t) => t.ref));
    v.rotation.forEach((r, i) => {
      if (!refs.has(r)) ctx.addIssue({ code: "custom", path: ["rotation", i], message: `"${r}" is not a template ref` });
    });
    v.weeks.forEach((w, i) => {
      if (w.week !== i + 1) ctx.addIssue({ code: "custom", path: ["weeks", i, "week"], message: `weeks must be numbered 1, 2, 3… in order` });
    });
  });
export type ProgramPlan = z.infer<typeof ProgramPlan>;

// ── Gyms ───────────────────────────────────────────────────────────────────

/** Every item can be listed once: a big commercial gym names a dozen machines and more. */
const MAX_ITEMS = EQUIPMENT.length;
const MACHINE_SET = new Set<string>([...MACHINE_IDS, ...LEGACY_MACHINE_IDS]);
const MachineLoad = z.number().positive().max(1000);

/** One machine's own numbers (docs/snapshot-schema.md → MachineWeights), in its unit. */
const MachineFields = {
    unit: z
      .enum(["lb", "kg"], { error: 'unit is "lb" or "kg"' })
      .optional()
      .describe("What's printed on the stack, when it differs from the user's load unit. Every number in this entry is in this unit."),
    plates: z.boolean().optional().describe("Loads with plates on horns instead of a pinned stack."),
    min: MachineLoad.optional().describe("Even stack: lightest pin."),
    step: z.number().positive().max(100).optional().describe("Even stack: the step between pins."),
    max: MachineLoad.optional().describe("Even stack: heaviest pin."),
    values: z
      .array(MachineLoad)
      .min(2)
      .max(60)
      .optional()
      .describe("Uneven stack: every pin's number, lightest first. Wins over min/step/max."),
    addons: z.array(z.number().positive().max(50)).max(6).optional().describe("Small weights that add to any pin, in any combination."),
    sled: MachineLoad.optional().describe("Plate-loaded: what the sled counts as. Omit if unknown."),
    stacks: int(1, 2).optional().describe("cable_machine: one stack or two."),
    name: z.string().trim().min(1).max(40).optional().describe("What the user calls this one, when the gym has more than one."),
};

function checkMachine(m: { min?: number; max?: number; values?: number[] }, ctx: z.RefinementCtx) {
  const issue = (path: string, message: string) => ctx.addIssue({ code: "custom", path: [path], message });
  if (m.min !== undefined && m.max !== undefined && m.min > m.max) issue("min", `min (${m.min}) is more than max (${m.max})`);
  if (m.values?.some((v, i) => i > 0 && v <= m.values![i - 1]!)) issue("values", "values go lightest first, each heavier than the last");
}

const OtherMachine = z.strictObject(MachineFields).superRefine(checkMachine);

export const MachineWeights = z
  .strictObject({
    ...MachineFields,
    others: z
      .array(OtherMachine)
      .max(5)
      .optional()
      .describe("More of the same machine with their own numbers (a second lat pulldown in kg), each with a name the user knows it by."),
  })
  .superRefine((m, ctx) => {
    checkMachine(m, ctx);
    // With plates: true any pin numbers are kept but unused (the phone keeps them so
    // switching back to the stack doesn't lose them).
  });

/** Each machine's numbers by equipment id. Keys are normalized like items ("chest press" → chest_press_machine). */
const MachinesWeights = z
  .record(z.string(), MachineWeights)
  .transform((r) => Object.fromEntries(Object.entries(r).map(([k, v]) => [normalizeEquipment(k), v])))
  .superRefine((r, ctx) => {
    for (const [id, m] of Object.entries(r)) {
      if (!MACHINE_SET.has(id)) {
        ctx.addIssue({ code: "custom", path: [id], message: `"${id}" isn't a machine. Machine ids: ${MACHINE_IDS.join(", ")}` });
        continue;
      }
      // The leg press loads with plates unless it says otherwise.
      if (m.sled !== undefined && !(m.plates ?? id === "leg_press")) {
        ctx.addIssue({ code: "custom", path: [id, "sled"], message: "sled is for plate-loaded machines (plates: true)" });
      }
      if (m.stacks !== undefined && id !== "cable_machine") {
        ctx.addIssue({ code: "custom", path: [id, "stacks"], message: "stacks is for cable_machine" });
      }
    }
  });

export const AvailableWeights = z.strictObject({
  dumbbells: z
    .union([
      z.array(z.number().positive()).max(60),
      z.strictObject({ min: z.number().positive(), max: z.number().positive(), step: z.number().positive() }),
    ])
    .optional(),
  kettlebells: z.array(z.number().positive()).max(30).optional(),
  kettlebell_unit: z
    .enum(["lb", "kg"], { error: 'kettlebell_unit is "lb" or "kg"' })
    .optional()
    .describe("What's printed on the bells, when it isn't the user's load unit; kettlebells are then in this unit."),
  barbell: z.number().positive().optional(),
  plates: z.array(z.number().positive()).max(30).optional().describe("One per pair."),
  machine_step: z.number().positive().optional(),
  machine_max: z.number().positive().optional(),
  ez_bar: z.number().positive().optional().describe("EZ bar weight, when not the standard 25 lb / 10 kg."),
  trap_bar: z.number().positive().optional().describe("Trap bar weight, when not the standard 55 lb / 25 kg."),
  smith_bar: z.number().positive().optional().describe("Smith machine bar, as counted; defaults to the barbell weight."),
  machines: MachinesWeights.optional().describe(
    'Each machine\'s own numbers, by machine id: cable_machine, lat_pulldown, leg_press or a named machine like chest_press_machine (merged machine by machine; an entry replaces that machine\'s). Machines without one use machine_step. "My lat pulldown is a kg stack in 5s with a 2.5 add-on": { lat_pulldown: { unit: "kg", step: 5, addons: [2.5] } }. Uneven pins: values. Plates on horns: plates: true. Ask; don\'t guess.',
  ),
});

export const GymChange = z
  .strictObject({
    id: z.string().optional().describe("Existing gym id to update. Omit to create (in prepare_import, use \"new:<slug>\")."),
    preset: z.string().optional().describe("Create only: start from a preset id (commercial_gym, home_rack, hotel_gym, …)."),
    name: z.string().min(1).max(60).optional(),
    items: z
      .array(EquipmentId)
      .max(MAX_ITEMS)
      .optional()
      .describe(
        `Full replacement; prefer add_items/remove_items. Ids: ${EQUIPMENT_CHOICES.join(", ")}. Common names (e.g. "adjustable bench", "cables") are mapped to these. Name each machine the gym has (chest_press_machine, leg_curl_machine…); never the old catch-all machines. Coverage: ${EQUIPMENT_COVERAGE}.`,
      ),
    add_items: z.array(EquipmentId).max(MAX_ITEMS).optional().describe("Same ids as items."),
    remove_items: z.array(EquipmentId).max(MAX_ITEMS).optional().describe("Same ids as items."),
    weights: AvailableWeights.optional().describe("Merged field by field, in the user's load unit (a machine's entry can name its own)."),
    notes: z.string().max(280).optional(),
    temporary_from: IsoDate.optional().describe("Trips: first day. Between from and until this gym is the default."),
    temporary_until: IsoDate.optional().describe("Trips: last day. The gym archives itself after it."),
    make_default: z.boolean().optional(),
    set_days: z.array(Day).max(7).optional().describe("Make this the gym for these weekdays."),
    archive: z.boolean().optional(),
  })
  .superRefine((v, ctx) => {
    if (v.items && (v.add_items || v.remove_items)) {
      ctx.addIssue({ code: "custom", message: "use items, or add_items/remove_items, not both" });
    }
  });
export type GymChange = z.infer<typeof GymChange>;


// ── Workout history (import from another app, or an OpenWeights export) ─────────

export const HistorySet = z.strictObject({
  reps: int(0, 1000).optional(),
  load_kg: z
    .number()
    .min(-500)
    .max(1000)
    .optional()
    .describe(
      "Barbell: bar + plates. Dumbbells/kettlebells: ONE implement (Fitbod's Weight is already per dumbbell; ignore its multiplier). Machine: the stack. Bodyweight moves: added load (+) or assistance (−); omit if none.",
    ),
  time_s: int(0, 86_400).optional(),
  distance_m: z.number().min(0).max(1_000_000).optional(),
  rpe: z.number().min(1).max(10).optional(),
  warmup: z.boolean().optional().describe("Warm-up set: kept out of strength estimates."),
});

export const HistoryExercise = z.strictObject({
  exercise_id: z.string().describe("Id from search_exercises, or a new_exercises id."),
  sets: z.array(HistorySet).min(1).max(100),
});

export const HistoryCardio = z.strictObject({
  modality: z.enum(CARDIO_MODALITIES),
  indoor: z.boolean().optional(),
  duration_s: int(1, 86_400),
  distance_m: z.number().min(0).max(1_000_000).optional(),
  avg_hr: z.number().min(30).max(250).optional(),
  max_hr: z.number().min(30).max(250).optional(),
  avg_power_w: z.number().min(0).max(3000).optional(),
  incline_pct: z.number().min(-5).max(40).optional().describe("Treadmill incline in %, e.g. 12 or 2.5 (walks, runs and hikes on a treadmill)."),
  resistance: Resistance.optional().describe("The level on an elliptical, indoor bike or stair climber; the damper (1–10) on a rower or ski erg."),
  climbs: z
    .array(Climb)
    .max(MAX_CLIMBS)
    .optional()
    .describe("climb only: one entry per problem or route, with tries and sends."),
  rpe: z.number().min(1).max(10).optional(),
}).superRefine((c, ctx) => {
  if (c.resistance !== undefined) {
    const why = resistanceIssue(c.modality, c.indoor, c.resistance);
    if (why) ctx.addIssue({ code: "custom", path: ["resistance"], message: why });
  }
  if (c.climbs && c.modality !== "climb") ctx.addIssue({ code: "custom", path: ["climbs"], message: `climbs are for modality climb (not ${c.modality})` });
});

export const HistorySession = z.strictObject({
  external_id: z
    .string()
    .min(1)
    .max(120)
    .describe('Stable id from the source, e.g. "fitbod:2026-12-09T23:40:59Z". The phone skips ids it already has (unless replace), so re-importing is safe.'),
  started_at: z.iso.datetime({ offset: true }).describe("ISO 8601 with offset or Z. Only a date? Use local noon."),
  ended_at: z.iso.datetime({ offset: true }).optional(),
  name: z.string().min(1).max(80).optional(),
  notes: z.string().max(1000).optional(),
  session_rpe: z.number().min(1).max(10).optional(),
  exercises: z.array(HistoryExercise).max(40).optional(),
  cardio: z.array(HistoryCardio).max(10).optional(),
});
export type HistorySession = z.infer<typeof HistorySession>;

export const MAX_HISTORY_SESSIONS = 30;
export const MAX_HISTORY_SETS = 1500;

export const HistoryImport = z.strictObject({
  source: z.string().min(1).max(40).describe('Where it comes from: "fitbod", "strong", "hevy", "openweights", "csv"…'),
  sessions: z.array(HistorySession).min(1).max(MAX_HISTORY_SESSIONS),
  new_exercises: z
    .array(NewExercise)
    .max(20)
    .optional()
    .describe("Only for exercises search_exercises can't match. Reuse the same ids across calls; don't create one twice."),
  // Some clients send flags they don't have a schema for as text: accept "true"/"false".
  replace: z
    .preprocess((v) => (v === "true" ? true : v === "false" ? false : v), z.boolean())
    .optional()
    .describe(
      "Correct an earlier import: each session here replaces the imported session with the same external_id (exercises, sets and cardio included). Only when the user asks to fix imported workouts; sessions logged in the app are never touched.",
    ),
});
export type HistoryImport = z.infer<typeof HistoryImport>;
