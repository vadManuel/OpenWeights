import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { EQUIPMENT_COVERAGE, type Exercise, MEASURES, MUSCLES, PATTERNS, getExercise, searchExercises, summarize } from "./catalog";
import { type Account, open, seal } from "./crypto";
import { applyGymChange } from "./gyms";
import {
  HISTORY_KIND,
  HISTORY_RECORD,
  type BodyEntry,
  HistoryDoc,
  type HistoryView,
  type RenderContext,
  type ViewDeleted,
  type ViewWorkout,
  applyChanges,
  findWorkout,
  localDate,
  overlayBody,
  overlayHistory,
  sameWorkout,
  trashFor,
  workoutDetail,
  workoutRow,
} from "./history";
import { MAX_IMPORT_CHARS, encodeImport } from "./importlink";
import {
  BodyMetricKeys,
  BodyMetricUpdates,
  BodyMetrics,
  METRIC_TYPES,
  type Constraint,
  ConstraintInput,
  MAX_DELETE,
  NoteInput,
  SettingsChange,
  WorkoutChanges,
  applyConstraint,
  applySettings,
  checkConstraint,
  checkMetrics,
  compactSettings,
  mergeConstraint,
  unknownExercises,
} from "./manage";
import { GymChange, HistoryImport, HistorySession, MAX_HISTORY_SESSIONS, MAX_HISTORY_SETS, ProgramPlan, WorkoutPlan } from "./plan";
import {
  type Gyms,
  SECTION_KEYS,
  Snapshot,
  customExercises,
  gymEquipment,
  resolveGym,
  selectSections,
  staleness,
} from "./snapshot";
import { MAX_OUTBOX_ITEMS } from "./limits";
import type { OutboxItem, Store } from "./store";
import { ulid } from "./ulid";
import { type Issue, type ValidationState, formatIssues, validateHistory, validatePlan, validateProgram } from "./validate";

export const SERVER_NAME = "openweights";
export const SERVER_VERSION = "0.2.0";
/** AGPL-3.0 §13: users of a hosted copy can find the source. Forks: point this at yours. */
export const SOURCE_URL = "https://github.com/vadManuel/open-weights";
const OUTBOX_TTL_DAYS = 30;

/**
 * Domain rules, not scripts: say what matters and leave the coaching to the model
 * (docs/plan-schema.md → Model support).
 */
export const INSTRUCTIONS = `OpenWeights is the user's workout tracker. Their training history lives on their phone; this server holds the latest summary the phone synced.

- Call get_training_context before advising or planning. Respect every entry in constraints (injuries, exercises to avoid). If the data is stale, say so.
- Each workout happens at one of the user's gyms: the one the user names, else a temporary gym whose dates cover the day (a trip), else gyms.by_day for that weekday, else gyms.default_gym_id. Pass that gym's id to search_exercises on every search, and only use exercises it returns.
- Some equipment covers other items (${EQUIPMENT_COVERAGE}); search_exercises already accounts for this.
- Use exact exercise ids from search_exercises. Prefer staples unless the user wants variety.
- Prescribe sets, reps or rep ranges, and effort (RPE). Do not prescribe weights for working sets: the app works them out from the user's current strength and the gym's equipment.
- Warm-up and cool-down blocks are the exception: give their loaded moves a fixed weight (intensity.load with progression "fixed"), or bodyweight, instead of RPE. They're meant to stay light, and the app doesn't ask how hard they felt.
- Stretch sessions are their own session: only stretches (search_exercises with pattern mobility), each a timed set (time_s, intensity bodyweight), named "Stretch: …" (e.g. "Stretch: hips and hamstrings"). The app runs them back to back and does one-side stretches left, then right, for time_s each, so give time_s per side. A stretch session isn't a workout day: it doesn't count toward the weekly target or streaks (schedule.stretch_sessions_last_28d counts them; recent_sessions marks them kind "stretch"). It can share a day with a workout (an evening stretch) or stand alone.
- Cardio has no weights. Its targets (zone, pace, power or RPE) are shown as written. To make cardio grow in a program, set week cardio_scale, or progression "auto" on the block with a max_minutes or max_distance ceiling: the app adds about 10% after sessions the user finished and didn't find hard (program.cardio_growth in the training context shows how far each has grown). Walk/run intervals are a repeat segment with a number of rounds.
- Explain the reasoning briefly, in terms of the user's goals, recovery, and recent training.
- To give the user a workout, save it with save_workout_plan (one or a few sessions) or save_program (a multi-week block). If those tools aren't available to you, call prepare_import and show the user the link it returns. When a tool reports errors, fix them and call it again.
- Gym changes the user mentions ("I bought a pull-up bar", "I'm at a hotel this week") go through save_gym, or in the gyms field of prepare_import. If the user shares a photo of their equipment, read the list back and get their OK before saving.
- Workout history from another app (Fitbod, Strong, Hevy… export) or an OpenWeights export goes through import_history, in batches. Show the user your exercise name → id mapping for anything you weren't sure of before the first call.
- list_workouts and get_workout read the user's full workout history, including changes you saved in this chat. A workout the user did but didn't record goes through log_workout.
- Before update_workout, delete_workouts, restore_workouts, update_body_metrics or delete_body_metrics, tell the user exactly what will change and get their OK. Changes reach the phone within seconds if the app is open (else the next time it opens), and the user can undo them for 30 days in Recently deleted.
- Profile, goals, units and schedule go through update_profile; injuries and exercises to avoid through save_constraint (it limits the next plan right away); journal entries through save_note; weight, sleep, body-fat scans and the like through log_body_metrics (list_body_metrics reads them back; update_body_metrics changes a value or its date; delete_body_metrics removes a wrong one); for body fat, quote body.body_fat (this week's estimate from every method, corrected by the latest scan, with its margin) rather than one reading; the user's answer to a proposed program through respond_to_program. You can't change what the user shares with you; only the app can.
- Every workout you save carries a line of encouragement, shown full screen as it starts. Write it like a friend who knows why they train, not like a coach giving cues: feeling, not instructions (those go in intent). Lines for later weeks must still be true on the day they're read.`;

export interface ToolContext {
  account: Account;
  store: Store;
  now: () => Date;
  importBase: string; // e.g. https://example.com/import
  /** Called when a tool queues something for the phone (app.ts tells an open app to sync). */
  onQueued?: () => void;
}

interface PendingItem extends OutboxItem {
  payload: Record<string, any>;
}

interface State extends ValidationState {
  outbox: PendingItem[];
  /** Changes saved from chat that the phone hasn't picked up, already overlaid. */
  pending: { gyms: number; constraints: number; settings: number; other: number };
  /** Recent lines of encouragement by the plan or program they came with (synced, and waiting to sync). */
  encouragementByPlan: Map<string, string[]>;
  units: "lb" | "kg";
}

/** The state with the replaced plans' own lines allowed again: a resave may keep them. */
function withoutLinesOf(state: State, ids: string[]): State {
  const own = ids.flatMap((id) => state.encouragementByPlan.get(id) ?? []);
  return own.length ? { ...state, keepEncouragement: own } : state;
}

type Loaded = { ok: true; state: State } | { ok: false; result: CallToolResult };

function text(value: unknown): CallToolResult {
  return { content: [{ type: "text", text: typeof value === "string" ? value : JSON.stringify(value) }] };
}

function error(message: string): CallToolResult {
  return { content: [{ type: "text", text: message }], isError: true };
}

function rejected(what: string, errors: Issue[]): CallToolResult {
  return error(`${what} not saved. Fix these and call again:\n${formatIssues(errors)}`);
}

/** Replays a pending save_gym change. Safe if the phone has already applied it. */
function replayGymChange(gyms: Gyms, payload: Record<string, any>, units: "lb" | "kg"): Gyms {
  const exists = gyms.gyms.some((g) => g.id === payload.gym_id);
  const change = payload.created && !exists ? payload.change : { ...payload.change, id: payload.gym_id, preset: undefined };
  const r = applyGymChange(gyms, change, { newId: payload.gym_id, now: payload.created_at, units });
  return r.ok ? r.gyms : gyms;
}

async function loadState(ctx: ToolContext): Promise<Loaded> {
  const row = await ctx.store.getAccount(ctx.account.accountId);
  if (!row || !row.snapshot) {
    return {
      ok: false,
      result: error("No training data has been synced yet. Ask the user to open the OpenWeights app once so it can sync, then try again."),
    };
  }
  let raw: unknown;
  try {
    raw = await open(ctx.account, "snapshot", row.snapshot.snapshotId, row.snapshot.envelope);
  } catch {
    return { ok: false, result: error("The synced data could not be decrypted. Ask the user to reconnect OpenWeights from the app.") };
  }
  const parsed = Snapshot.safeParse(raw);
  if (!parsed.success) {
    return { ok: false, result: error("The synced data is malformed. Ask the user to update the OpenWeights app and sync again.") };
  }
  let snapshot = parsed.data as Snapshot;
  const units = ((snapshot.units as { load?: string } | undefined)?.load === "lb" ? "lb" : "kg") as "lb" | "kg";

  const outbox: PendingItem[] = [];
  for (const item of await ctx.store.listOutbox(ctx.account.accountId, ctx.now().toISOString())) {
    try {
      outbox.push({ ...item, payload: await open(ctx.account, item.kind, item.id, item.envelope) });
    } catch {
      // An item we can't read is useless to everyone; skip it.
    }
  }
  const pendingOf = (kind: OutboxItem["kind"]) => outbox.filter((i) => i.kind === kind);
  let gyms = snapshot.gyms;
  for (const item of pendingOf("gym")) gyms = replayGymChange(gyms, item.payload, units);
  // Pending constraints count for planning right away, like pending gyms: a new injury
  // limits the very next plan.
  let constraints = (snapshot.constraints as Constraint[] | undefined) ?? [];
  for (const item of pendingOf("constraint")) constraints = applyConstraint(constraints, item.payload);
  for (const item of pendingOf("settings")) snapshot = applySettings(snapshot, item.payload);
  const recentEncouragement = [
    ...((snapshot.recent_encouragement as unknown[] | undefined) ?? []).filter((l): l is string => typeof l === "string"),
    ...outbox.flatMap((i) =>
      i.kind === "plan"
        ? (i.payload.plan?.sessions ?? []).map((s: { encouragement?: string }) => s.encouragement)
        : i.kind === "program"
          ? (i.payload.program?.weeks ?? []).flatMap((w: { encouragement?: string[] }) => w.encouragement ?? [])
          : [],
    ).filter((l): l is string => typeof l === "string"),
  ];

  const encouragementByPlan = new Map<string, string[]>();
  for (const e of (snapshot.recent_encouragement_plans as { plan_id?: unknown; lines?: unknown }[] | undefined) ?? []) {
    if (typeof e?.plan_id === "string" && Array.isArray(e.lines)) {
      encouragementByPlan.set(e.plan_id, e.lines.filter((l): l is string => typeof l === "string"));
    }
  }
  for (const i of outbox) {
    const lines = i.kind === "plan"
      ? (i.payload.plan?.sessions ?? []).map((s: { encouragement?: string }) => s.encouragement)
      : i.kind === "program"
        ? (i.payload.program?.weeks ?? []).flatMap((w: { encouragement?: string[] }) => w.encouragement ?? [])
        : [];
    if (lines.length) encouragementByPlan.set(i.id, lines.filter((l: unknown): l is string => typeof l === "string"));
  }
  const handled = new Set(["gym", "constraint", "settings", "plan", "program", "cancel", "program_response"]);

  return {
    ok: true,
    state: {
      snapshot,
      gyms,
      constraints,
      custom: customExercises(snapshot),
      today: localDate(ctx.now(), snapshot.timezone),
      recentEncouragement,
      outbox,
      pending: {
        gyms: pendingOf("gym").length, constraints: pendingOf("constraint").length, settings: pendingOf("settings").length,
        other: outbox.filter((i) => !handled.has(i.kind)).length,
      },
      encouragementByPlan,
      units,
    },
  };
}

const NO_HISTORY = "No workout history has synced yet. Tell the user: Open the app to sync your full history.";

type HistoryLoaded = { ok: true; view: HistoryView; rc: RenderContext; body?: BodyEntry[] } | { ok: false; result: CallToolResult };

/** The full workout history with this chat's pending changes on top (src/history.ts). */
async function loadHistory(ctx: ToolContext, state: State): Promise<HistoryLoaded> {
  const stored = await ctx.store.getHistoryDoc(ctx.account.accountId);
  if (!stored) return { ok: false, result: error(NO_HISTORY) };
  let raw: unknown;
  try {
    raw = await open(ctx.account, HISTORY_KIND, HISTORY_RECORD, stored.envelope);
  } catch {
    return { ok: false, result: error("The synced history could not be decrypted. Ask the user to reconnect OpenWeights from the app.") };
  }
  const parsed = HistoryDoc.safeParse(raw);
  if (!parsed.success) {
    return { ok: false, result: error("The synced history is malformed. Ask the user to update the OpenWeights app and sync again.") };
  }
  const view = overlayHistory(parsed.data, state.outbox, state.snapshot.timezone);
  const body = parsed.data.body_metrics ? overlayBody(parsed.data.body_metrics, state.outbox) : undefined;
  return { ok: true, view, rc: renderContext(state), body };
}

function renderContext(state: State): RenderContext {
  const u = (state.snapshot.units ?? {}) as { distance?: string; swim_distance?: string };
  const metric = state.units === "kg";
  return {
    gyms: state.gyms,
    custom: state.custom,
    units: {
      load: state.units,
      distance: u.distance === "km" || u.distance === "mi" ? u.distance : metric ? "km" : "mi",
      swim_distance: u.swim_distance === "m" || u.swim_distance === "yd" ? u.swim_distance : metric ? "m" : "yd",
    },
  };
}

class OutboxFull extends Error {}

async function enqueue(ctx: ToolContext, kind: OutboxItem["kind"], id: string, payload: unknown) {
  const now = ctx.now();
  if ((await ctx.store.countOutbox(ctx.account.accountId, now.toISOString())) >= MAX_OUTBOX_ITEMS) {
    throw new OutboxFull(
      `${MAX_OUTBOX_ITEMS} items are already waiting for the phone. Ask the user to open the OpenWeights app so it can pick them up, then try again.`,
    );
  }
  await ctx.store.addOutbox(ctx.account.accountId, {
    id,
    kind,
    createdAt: now.toISOString(),
    expiresAt: new Date(now.getTime() + OUTBOX_TTL_DAYS * 86_400_000).toISOString(),
    envelope: await seal(ctx.account, kind, id, payload),
  });
  ctx.onQueued?.();
}

function countExercises(session: { blocks: WorkoutPlan["sessions"][number]["blocks"] }): number {
  return session.blocks.reduce((n, b) => n + (b.type === "cardio" ? 1 : (b.exercises?.length ?? 0)), 0);
}

function describeSessions(sessions: WorkoutPlan["sessions"], gyms: Gyms, today?: string) {
  return sessions.map((s) => {
    const gym = s.gym_id ? gyms.gyms.find((g) => g.id === s.gym_id) : resolveGym(gyms, undefined, s.date ?? today);
    return {
      ref: s.ref,
      name: s.name,
      date: s.date ?? null,
      gym: gym?.name ?? "bodyweight only",
      items: countExercises(s),
      estimated_minutes: s.estimated_minutes,
    };
  });
}

/** Programs the user could accept or decline: in the snapshot, or saved from chat and not yet picked up. */
function programIds(state: State): Set<string> {
  const ids = new Set<string>();
  const snap = state.snapshot as Record<string, any>;
  if (snap.program?.id) ids.add(snap.program.id);
  for (const key of ["programs", "pending_programs"]) {
    for (const p of Array.isArray(snap[key]) ? snap[key] : []) if (p?.id ?? p?.program_id) ids.add(p.id ?? p.program_id);
  }
  for (const i of state.outbox) if (i.kind === "program") ids.add(i.id);
  return ids;
}

const warningsOut = (w: Issue[]) => (w.length ? { warnings: w.map((i) => (i.path ? `${i.path}: ${i.message}` : i.message)) } : {});

export function buildMcpServer(ctx: ToolContext): McpServer {
  const server = new McpServer({ name: SERVER_NAME, version: SERVER_VERSION }, { instructions: INSTRUCTIONS });
  const nowIso = () => ctx.now().toISOString();

  // ── Read ────────────────────────────────────────────────────────────────

  server.registerTool(
    "get_training_context",
    {
      title: "Get training context",
      description:
        "The user's training summary: profile, goals, constraints (injuries and exercises to avoid), gyms and their equipment, schedule, per-muscle recovery, training load, recent sessions, per-exercise strength stats, conditioning, long-term trends, current program, how recent plans went, and notes. Loads are in the user's units. Call this first. Pass `sections` to limit the optional parts; the core (profile, goals, constraints, gyms, schedule, recovery, training load, program, plan outcomes) is always included.",
      inputSchema: {
        sections: z.array(z.enum(SECTION_KEYS)).optional().describe("Optional sections to include. Omit for everything."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ sections }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const stale = staleness(state.snapshot.as_of, ctx.now());
      const notes: string[] = [];
      if (stale.note) notes.push(stale.note);
      if (state.pending.gyms) {
        notes.push(`gyms includes ${state.pending.gyms} change(s) saved from chat that the phone hasn't picked up yet.`);
      }
      if (state.pending.constraints) {
        notes.push(`constraints includes ${state.pending.constraints} change(s) saved from chat that the phone hasn't picked up yet.`);
      }
      if (state.pending.settings) {
        notes.push("profile, goals and schedule include changes saved from chat; a units change shows after the phone syncs.");
      }
      if (state.pending.other) {
        notes.push(
          `${state.pending.other} other change(s) saved from chat (body measurements, workout edits, notes) aren't in this summary yet, ` +
            "nor anything the phone works out from them (like the body-fat estimate): they arrive when the phone syncs, within seconds if the app is open.",
        );
      }
      const { recent_encouragement_plans: _byPlan, ...snapshotOut } = state.snapshot;
      const body = selectSections({ ...snapshotOut, gyms: state.gyms, constraints: state.constraints } as Snapshot, sections);
      // When the phone last synced, always: values it works out only change when it syncs.
      return text({ ...(notes.length ? { note: notes.join(" ") } : {}), today: state.today, synced_hours_ago: Math.round(stale.hours * 10) / 10, ...body });
    },
  );

  server.registerTool(
    "search_exercises",
    {
      title: "Search exercises",
      description:
        "Find exercises in the catalog and the user's custom exercises. Results only include exercises the given gym can do, counting equipment that covers other items (e.g. a cable machine covers lat pulldowns). Always pass gym_id for the gym the workout is at; without it, results are for the gym in use today. Pass \"any\" to ignore equipment. Staples rank first. Returns ids to use in plans, with pattern, measure, muscles, and equipment. hold: true means a set group can be a timed hold instead (time_s, no reps), e.g. tibialis raise or a palms-down wrist curl held still; prefer these to defining a custom hold.",
      inputSchema: {
        query: z.string().optional().describe('Name or keywords, e.g. "romanian deadlift" or "lateral raise".'),
        gym_id: z.string().optional().describe('A gym id from get_training_context, or "any".'),
        muscles: z.array(z.enum(MUSCLES)).optional().describe("Match exercises that train any of these."),
        pattern: z.enum(PATTERNS).optional(),
        measure: z.enum(MEASURES).optional(),
        limit: z.number().int().min(1).max(50).optional().describe("Default 20."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ query, gym_id, muscles, pattern, measure, limit }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      let owned: Set<string> | null = null;
      let gymName = "any equipment";
      if (gym_id !== "any") {
        const gym = resolveGym(state.gyms, gym_id, gym_id ? undefined : state.today);
        if (gym_id && !gym) {
          const ids = state.gyms.gyms.map((g) => `${g.id} (${g.name})`).join(", ");
          return error(`Unknown gym_id "${gym_id}". The user's gyms are: ${ids}. Or pass "any".`);
        }
        owned = gymEquipment(gym);
        gymName = gym ? gym.name : "bodyweight only";
      }
      const results = searchExercises({ query, muscles, pattern, measure, owned, limit }, state.custom);
      return text({ gym: gymName, count: results.length, exercises: results.map(summarize) });
    },
  );

  server.registerTool(
    "get_exercise",
    {
      title: "Get exercise",
      description: "Full details for one exercise id: muscles, equipment, and step-by-step instructions.",
      inputSchema: { id: z.string().describe("Exercise id from search_exercises.") },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ id }) => {
      let custom: Exercise[] = [];
      if (id.startsWith("custom:")) {
        const loaded = await loadState(ctx);
        if (!loaded.ok) return loaded.result;
        custom = loaded.state.custom;
      }
      const ex = getExercise(id, custom);
      if (!ex) return error(`No exercise with id "${id}". Use search_exercises to find valid ids.`);
      const { images, ...rest } = ex;
      return text({ ...rest, ...(images?.length ? { image: images[0] } : {}) });
    },
  );

  server.registerTool(
    "list_plans",
    {
      title: "List plans",
      description:
        "Plans and programs saved from chat that the phone hasn't picked up yet, plus how recent plans went (from the app). Check this before saving, to avoid duplicates and to find plan ids to supersede or cancel.",
      inputSchema: {},
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async () => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const pending = state.outbox
        .filter((i) => i.kind === "plan" || i.kind === "program")
        .map((i) =>
          i.kind === "plan"
            ? { plan_id: i.id, kind: "plan", saved_at: i.createdAt, status: "waiting for the app", sessions: describeSessions(i.payload.plan.sessions, state.gyms, state.today) }
            : { plan_id: i.id, kind: "program", saved_at: i.createdAt, status: "waiting for the app", name: i.payload.program.name, start_date: i.payload.program.start_date },
        );
      return text({ pending, recent: state.snapshot.plan_outcomes ?? [], current_program: state.snapshot.program ?? null });
    },
  );

  // ── Import links (read-only: nothing is stored) ─────────────────────────

  server.registerTool(
    "prepare_import",
    {
      title: "Prepare import link",
      description:
        "Validates a workout plan, a program, and/or gym changes, and returns a link that opens them in the user's OpenWeights app for review. Stores nothing. Use this when save_workout_plan / save_program / save_gym aren't available to you. New gyms need an id like \"new:hotel\", which sessions can use as gym_id; gyms take the same fields as save_gym (machines named one by one, their numbers in weights.machines). Show the user the import_url.",
      inputSchema: z
        .strictObject({
          gyms: z.array(GymChange).max(5).optional(),
          plan: WorkoutPlan.optional(),
          program: ProgramPlan.optional(),
        })
        .refine((v) => v.gyms || v.plan || v.program, "provide plan, program, or gyms"),
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async (input) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const state = { ...loaded.state };
      const errors: Issue[] = [];
      const warnings: Issue[] = [];

      for (const [i, change] of (input.gyms ?? []).entries()) {
        const isNew = !change.id || change.id.startsWith("new:");
        if (isNew && !change.id?.match(/^new:[a-z0-9_-]{1,40}$/)) {
          errors.push({ path: `gyms[${i}].id`, message: 'new gyms need an id like "new:hotel" so sessions can refer to it' });
          continue;
        }
        const r = applyGymChange(state.gyms, change, { newId: change.id!, now: nowIso(), units: state.units });
        if (r.ok) state.gyms = r.gyms;
        else errors.push({ path: `gyms[${i}]`, message: r.error });
      }
      if (input.plan) {
        const v = validatePlan(input.plan, state);
        errors.push(...v.errors.map((e) => ({ ...e, path: `plan.${e.path}` })));
        warnings.push(...v.warnings.map((e) => ({ ...e, path: `plan.${e.path}` })));
      }
      if (input.program) {
        const v = validateProgram(input.program, state);
        errors.push(...v.errors.map((e) => ({ ...e, path: `program.${e.path}` })));
        warnings.push(...v.warnings.map((e) => ({ ...e, path: `program.${e.path}` })));
      }
      if (errors.length) return error(`Link not created. Fix these and call again:\n${formatIssues(errors)}`);

      const payload = {
        v: 1,
        created_at: nowIso(),
        based_on_snapshot_id: input.plan?.based_on_snapshot_id ?? input.program?.based_on_snapshot_id ?? state.snapshot.snapshot_id,
        ...input,
      };
      const fragment = await encodeImport(payload);
      if (fragment.length > MAX_IMPORT_CHARS) {
        return error(
          `The link would be ${fragment.length} characters (limit ${MAX_IMPORT_CHARS}). Shorten the plan (fewer sessions or templates, shorter notes) or split it into two links.`,
        );
      }
      const summary: Record<string, unknown> = {};
      if (input.plan) summary.sessions = describeSessions(input.plan.sessions, state.gyms, state.today);
      if (input.program) summary.program = { name: input.program.name, start_date: input.program.start_date, weeks: input.program.weeks.length };
      if (input.gyms) summary.gyms = input.gyms.map((g) => g.name ?? g.id);
      return text({
        import_url: `${ctx.importBase}#${fragment}`,
        summary,
        ...warningsOut(warnings),
        note: "Show the user this link. Opening it on their iPhone loads it into OpenWeights to review and save.",
      });
    },
  );

  // ── Write (outbox) ──────────────────────────────────────────────────────

  server.registerTool(
    "import_history",
    {
      title: "Import workout history",
      description: [
        "Adds past workouts to the user's OpenWeights history, e.g. from a Fitbod, Strong or Hevy export the user shares, or an OpenWeights export (its history field is already in this shape).",
        "Group rows into sessions (one per workout; Fitbod: rows sharing a Date). Map each exercise name with search_exercises (gym_id \"any\"); use new_exercises only when nothing fits, and keep a name → id table so every call uses the same ids. Cardio rows (time/distance, no reps) go in cardio with a modality; climbing and bouldering are climb, with each problem or route in climbs.",
        `Send at most ${MAX_HISTORY_SESSIONS} sessions and ${MAX_HISTORY_SETS} sets per call, oldest first, and keep calling until done; tell the user how far along you are. external_id must be stable (source + start time) so a repeat import skips what's already there.`,
        "Weights are kg. Nothing is saved if there are errors; fix them and call again.",
        "To fix workouts imported earlier (a wrong exercise or cardio type, a missing set), send the corrected sessions with the same external_id and replace: true.",
      ].join(" "),
      inputSchema: HistoryImport,
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    },
    async (history) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const v = validateHistory(history, loaded.state);
      if (v.errors.length) return rejected("History", v.errors);
      const importId = ulid(ctx.now().getTime());
      await enqueue(ctx, "history", importId, { import_id: importId, created_at: nowIso(), history });
      const sets = history.sessions.reduce((n, s) => n + (s.exercises ?? []).reduce((m, e) => m + e.sets.length, 0), 0);
      const dates = history.sessions.map((s) => s.started_at).sort();
      return text({
        import_id: importId,
        status: "saved",
        sessions: history.sessions.length,
        sets,
        from: dates[0]!.slice(0, 10),
        to: dates[dates.length - 1]!.slice(0, 10),
        ...warningsOut(v.warnings),
        note: history.replace
          ? "These replace the imported sessions with the same external_id once the phone syncs: within seconds if the app is open, else the next time it opens (new ones are added)."
          : "These appear in the app's History the next time it opens. Sessions the phone already has (same external_id) are skipped.",
      });
    },
  );

  server.registerTool(
    "save_workout_plan",
    {
      title: "Save workout plan",
      description:
        "Saves one to seven workout sessions to the user's OpenWeights app. Each session is a list of blocks (straight sets, supersets, circuits, cardio) prescribing sets, reps, and effort; the app picks the weights. Treadmill walks, runs and hikes can set incline_pct on each cardio segment; elliptical, indoor bike, stair, row and ski erg blocks can set resistance (the level, or the damper 1–10). Every session needs a short name (≤ 24 characters) and its own line of encouragement, new each time (see recent_encouragement in get_training_context). To change a plan already saved (one session or all of them), save the whole plan again with supersedes: [its plan_id] (list_plans has the ids): the phone replaces the old plan instead of adding a duplicate, and its lines of encouragement may be kept. Before saving, check warm-ups for paired moves (leg swings front-to-back and side-to-side, both sides of one-sided moves). The server checks exercises, gym equipment, injuries, and recovery: errors mean nothing was saved, warnings are worth mentioning to the user.",
      inputSchema: WorkoutPlan,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    async (plan) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      // A resave (supersedes) may keep the replaced plan's lines of encouragement.
      const v = validatePlan(plan, withoutLinesOf(state, plan.supersedes ?? []));
      if (v.errors.length) return rejected("Plan", v.errors);

      const planId = ulid(ctx.now().getTime());
      const replaced: string[] = [];
      const pendingPlans = state.outbox.filter((i) => i.kind === "plan").map((i) => i.id);
      const stillPending = (plan.supersedes ?? []).filter((id) => pendingPlans.includes(id));
      if (stillPending.length) {
        await ctx.store.deleteOutbox(ctx.account.accountId, stillPending);
        replaced.push(...stillPending);
      }
      await enqueue(ctx, "plan", planId, { plan_id: planId, created_at: nowIso(), plan });
      return text({
        plan_id: planId,
        status: "saved",
        sessions: describeSessions(plan.sessions, state.gyms, state.today),
        ...(replaced.length ? { replaced } : {}),
        ...warningsOut(v.warnings),
        note: "It will appear in the user's OpenWeights app within seconds if the app is open, else the next time it opens.",
      });
    },
  );

  server.registerTool(
    "save_program",
    {
      title: "Save program",
      description:
        "Saves a multi-week program to the user's OpenWeights app: session templates, a weekly rotation, and one row per week (phase, RPE offset, volume scale). The app generates each week from these and picks the weights. Each week carries one line of encouragement per workout, all different and none a repeat of recent_encouragement, except that a new version of the current program may keep its own lines. Check warm-ups for paired moves (leg swings front-to-back and side-to-side) before saving. Cardio blocks take incline_pct per segment and resistance per block, as in save_workout_plan. Use save_workout_plan with program_id to override a single upcoming session.",
      inputSchema: ProgramPlan,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    async (program) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      // A new version of the program (or of one still waiting) may keep its lines of encouragement.
      const current = (loaded.state.snapshot.program as { id?: string } | undefined)?.id;
      const pendingPrograms = loaded.state.outbox.filter((i) => i.kind === "program").map((i) => i.id);
      const v = validateProgram(program, withoutLinesOf(loaded.state, [...(current ? [current] : []), ...pendingPrograms]));
      if (v.errors.length) return rejected("Program", v.errors);
      const programId = ulid(ctx.now().getTime());
      await enqueue(ctx, "program", programId, { program_id: programId, created_at: nowIso(), program });
      return text({
        program_id: programId,
        status: "saved",
        name: program.name,
        start_date: program.start_date,
        weeks: program.weeks.length,
        ...warningsOut(v.warnings),
        note: "It will appear in the user's OpenWeights app within seconds if the app is open, else the next time it opens.",
      });
    },
  );

  server.registerTool(
    "save_gym",
    {
      title: "Save gym",
      description:
        "Creates or updates one of the user's gyms (where they train and what equipment it has). Omit id to create; give a preset to start from a template (commercial_gym, functional_gym, home_rack, dumbbells_only, kettlebells_home, bands_and_bar, hotel_gym, outdoor_park, bodyweight). For updates, prefer add_items/remove_items. Name each machine (chest_press_machine, leg_curl_machine…), never the old catch-all machines. What a machine's stack says (its unit, step or uneven pins, add-ons, plates on horns) goes in weights.machines under its id; ask the user rather than assume. For trips, set temporary_from and temporary_until: the gym is then the default on those dates. The change applies immediately for planning in this chat, and the app shows it with an undo.",
      inputSchema: GymChange,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    async (change) => {
      if (change.id?.startsWith("new:")) {
        return error('"new:" ids are only for prepare_import. To create a gym here, omit id.');
      }
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const gymId = change.id ?? ulid(ctx.now().getTime());
      const r = applyGymChange(state.gyms, change, { newId: gymId, now: nowIso(), units: state.units });
      if (!r.ok) return error(`Gym not saved: ${r.error}`);
      const changeId = ulid(ctx.now().getTime());
      await enqueue(ctx, "gym", changeId, { change_id: changeId, created_at: nowIso(), created: !change.id, gym_id: gymId, change });
      return text({
        gym_id: gymId,
        status: change.archive ? "archived" : "saved",
        gym: r.gym,
        default_gym_id: r.gyms.default_gym_id,
        by_day: r.gyms.by_day ?? {},
      });
    },
  );

  server.registerTool(
    "cancel_plan",
    {
      title: "Cancel plan",
      description: "Cancels a plan or program saved from chat. Removed right away if the app hasn't picked it up; otherwise the app removes it on its next sync, unless the user has already started it.",
      inputSchema: { plan_id: z.string().describe("plan_id or program_id from list_plans or a save tool.") },
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    },
    async ({ plan_id }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const pending = state.outbox.find((i) => i.id === plan_id && (i.kind === "plan" || i.kind === "program"));
      if (pending) {
        await ctx.store.deleteOutbox(ctx.account.accountId, [plan_id]);
        return text({ plan_id, status: "cancelled", note: "Removed before the app picked it up." });
      }
      const outcome = (state.snapshot.plan_outcomes as { plan_id: string; status: string }[] | undefined)?.find(
        (o) => o.plan_id === plan_id,
      );
      if (outcome && ["completed", "partial"].includes(outcome.status)) {
        return error(`Plan ${plan_id} is already ${outcome.status}; there is nothing to cancel.`);
      }
      if (state.outbox.some((i) => i.kind === "cancel" && i.payload.plan_id === plan_id)) {
        return text({ plan_id, status: "cancel requested", note: "Already requested; the app removes it on its next sync." });
      }
      await enqueue(ctx, "cancel", ulid(ctx.now().getTime()), { plan_id, created_at: nowIso() });
      return text({
        plan_id,
        status: "cancel requested",
        note: outcome ? "The app removes it on its next sync, unless the user has started it." : "Not found in recent plans; the app will remove it if it has it.",
      });
    },
  );

  // ── Workout history ─────────────────────────────────────────────────────

  const IsoDate = z.iso.date();
  const SessionIds = z.array(z.string().min(1)).min(1).max(MAX_DELETE);
  const brief = (w: ViewWorkout) => ({ session_id: w.session_id, date: w.local_date, ...(w.name ? { name: w.name } : {}) });

  /** Loads the snapshot state and the history view, or the error to return. */
  async function loadBoth(): Promise<
    { ok: true; state: State; view: HistoryView; rc: RenderContext; body?: BodyEntry[] } | { ok: false; result: CallToolResult }
  > {
    const loaded = await loadState(ctx);
    if (!loaded.ok) return loaded;
    const h = await loadHistory(ctx, loaded.state);
    if (!h.ok) return h;
    return { ok: true, state: loaded.state, view: h.view, rc: h.rc, body: h.body };
  }

  function historyNote(view: HistoryView): string | undefined {
    const notes: string[] = [];
    const stale = staleness(view.as_of, ctx.now());
    if (stale.note) notes.push(stale.note);
    if (view.pendingChanges) {
      notes.push(`Includes ${view.pendingChanges} change(s) saved from chat that the phone hasn't applied yet (marked pending).`);
    }
    return notes.length ? notes.join(" ") : undefined;
  }

  server.registerTool(
    "list_workouts",
    {
      title: "List workouts",
      description:
        "The user's logged workouts, newest first, from their full history: date, name, gym, minutes, exercises, set count, cardio, active calories (kcal; kcal_measured when an Apple Watch measured them, else the app's estimate), source. Includes changes saved from this chat (marked pending). Filter by dates, exercise or name; page with cursor. Use get_workout for sets and loads.",
      inputSchema: {
        from: IsoDate.optional().describe("First day, YYYY-MM-DD (the user's local date)."),
        to: IsoDate.optional().describe("Last day."),
        exercise_id: z.string().optional().describe("Only workouts with this exercise (id from search_exercises)."),
        query: z.string().max(80).optional().describe("Matches the workout name."),
        include_deleted: z.boolean().optional().describe("Also list workouts in Recently deleted (last 30 days)."),
        limit: z.number().int().min(1).max(100).optional().describe("Default 30."),
        cursor: z.string().optional().describe("next_cursor from the previous page."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ from, to, exercise_id, query, include_deleted, limit, cursor }) => {
      const loaded = await loadBoth();
      if (!loaded.ok) return loaded.result;
      const { view, rc } = loaded;
      type Entry = { w: ViewWorkout; deleted?: ViewDeleted };
      const entries: Entry[] = view.workouts.map((w) => ({ w }));
      if (include_deleted) {
        const seen = new Set(view.workouts.map((w) => w.session_id));
        for (const t of view.trash) {
          if (t.reason !== "deleted" || seen.has(t.workout.session_id)) continue;
          seen.add(t.workout.session_id);
          entries.push({ w: t.workout, deleted: t });
        }
      }
      const ids = exercise_id ? new Set([exercise_id, getExercise(exercise_id, rc.custom)?.id ?? exercise_id]) : null;
      const q = query?.trim().toLowerCase();
      const key = (e: Entry) => ({ t: Date.parse(e.w.started_at), id: e.w.session_id });
      const after = (e: Entry, c: { t: number; id: string }) => {
        const k = key(e);
        return k.t < c.t || (k.t === c.t && k.id < c.id);
      };
      const matching = entries
        .filter(({ w }) => (!from || w.local_date >= from) && (!to || w.local_date <= to))
        .filter(({ w }) => !ids || w.exercises.some((e) => ids.has(e.exercise_id)))
        .filter(({ w }) => !q || (w.name ?? "").toLowerCase().includes(q))
        .sort((a, b) => key(b).t - key(a).t || (key(b).id < key(a).id ? -1 : 1));

      let start = matching;
      if (cursor) {
        const dot = cursor.indexOf(".");
        const c = { t: Number(cursor.slice(0, dot)), id: cursor.slice(dot + 1) };
        if (dot < 1 || !Number.isFinite(c.t)) return error("Invalid cursor. Call list_workouts again without it.");
        start = matching.filter((e) => after(e, c));
      }
      const n = limit ?? 30;
      const page = start.slice(0, n);
      const last = page[page.length - 1];
      const note = historyNote(view);
      return text({
        ...(note ? { note } : {}),
        as_of: view.as_of,
        total: matching.length,
        count: page.length,
        workouts: page.map((e) => workoutRow(e.w, rc, e.deleted)),
        ...(start.length > n && last ? { next_cursor: `${key(last).t}.${key(last).id}` } : {}),
      });
    },
  );

  server.registerTool(
    "get_workout",
    {
      title: "Get workout",
      description:
        "One workout in full: every exercise and set, cardio, notes, gym. Loads are load_kg, plus load in the user's units. trash lists earlier versions (edited) kept in Recently deleted. Includes changes saved from this chat.",
      inputSchema: { session_id: z.string().describe("session_id from list_workouts.") },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ session_id }) => {
      const loaded = await loadBoth();
      if (!loaded.ok) return loaded.result;
      const { view, rc } = loaded;
      const w = findWorkout(view, session_id);
      const trash = trashFor(view, w?.session_id ?? session_id);
      if (!w && !trash.length) {
        return error(`No workout "${session_id}". Use list_workouts (include_deleted for Recently deleted) to find session ids.`);
      }
      const entry = (t: ViewDeleted) => ({
        trash_id: t.trash_id,
        reason: t.reason,
        deleted_at: t.deleted_at,
        deleted_by: t.deleted_by,
        ...(t.pending ? { pending: t.pending } : {}),
        workout: workoutDetail(t.workout, rc),
      });
      const note = historyNote(view);
      return text({
        ...(note ? { note } : {}),
        status: w ? "live" : "in Recently deleted",
        workout: workoutDetail(w ?? trash[0]!.workout, rc),
        trash: (w ? trash : trash.slice(1)).map(entry),
      });
    },
  );

  const UNDO_NOTE = "The phone applies it within seconds if the app is open, else the next time it opens; undoable for 30 days in Recently deleted.";
  const APPLY_NOTE = "The phone applies it within seconds if the app is open, else the next time it opens.";

  server.registerTool(
    "log_workout",
    {
      title: "Log workout",
      description:
        "Adds one workout the user did but didn't record in the app (\"I ran 5 km yesterday\", \"log today's push day\"). Same shape as an import_history session, without external_id. Weights are kg. For a file from another app, use import_history instead.",
      inputSchema: HistorySession.omit({ external_id: true }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    async (session) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const externalId = `assistant:${ulid(ctx.now().getTime())}`;
      const history: HistoryImport = { source: "assistant", sessions: [{ external_id: externalId, ...session }] };
      const v = validateHistory(history, state);
      if (Date.parse(session.started_at) > ctx.now().getTime()) {
        v.errors.push({ path: "started_at", message: "that's in the future; to plan a workout, use save_workout_plan" });
      }
      if (v.errors.length) return rejected("Workout", v.errors.map((e) => ({ ...e, path: e.path.replace(/^sessions\[0\]\.?/, "") })));

      const date = localDate(new Date(session.started_at), state.snapshot.timezone);
      const h = await loadHistory(ctx, state);
      if (h.ok) {
        const same = h.view.workouts.filter((w) => w.local_date === date);
        if (same.length) {
          const list = same.map((w) => `${w.name ?? "workout"} (${w.session_id})`).join(", ");
          v.warnings.push({ path: "", message: `the history already has ${list} on ${date}; make sure this isn't a duplicate` });
        }
      }
      const importId = ulid(ctx.now().getTime());
      await enqueue(ctx, "history", importId, { import_id: importId, created_at: nowIso(), history });
      return text({
        session_id: externalId,
        status: "queued",
        date,
        sets: (session.exercises ?? []).reduce((n, e) => n + e.sets.length, 0),
        ...warningsOut(v.warnings),
        note: `${APPLY_NOTE} Until then list_workouts shows it with this session_id.`,
      });
    },
  );

  server.registerTool(
    "update_workout",
    {
      title: "Update workout",
      description:
        "Corrects a logged workout: times, name, gym, RPE, notes, exercises and sets, cardio. Only the fields in changes change; exercises and cardio replace the whole list, so start from get_workout. Loads in kg. The old version goes to Recently deleted. Confirm the change with the user first.",
      inputSchema: {
        session_id: z.string().describe("session_id from list_workouts."),
        changes: WorkoutChanges,
      },
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
    },
    async ({ session_id, changes }) => {
      const loaded = await loadBoth();
      if (!loaded.ok) return loaded.result;
      const { state, view } = loaded;
      const w = findWorkout(view, session_id);
      if (!w) {
        return error(
          trashFor(view, session_id).length
            ? `Workout ${session_id} is in Recently deleted. Restore it with restore_workouts first.`
            : `No workout "${session_id}". Use list_workouts to find session ids.`,
        );
      }
      if (w.pending === "logged") {
        return error("This workout was logged from chat and the phone hasn't picked it up yet. Delete it with delete_workouts (removed right away) and log it again with the fix.");
      }
      const errors: Issue[] = [];
      if (changes.gym_id && !state.gyms.gyms.some((g) => g.id === changes.gym_id)) {
        const ids = state.gyms.gyms.map((g) => `${g.id} (${g.name})`).join(", ");
        errors.push({ path: "changes.gym_id", message: `unknown gym "${changes.gym_id}". The user's gyms are: ${ids}` });
      }
      const exerciseIds = (changes.exercises ?? []).flatMap((e, i) => [
        { id: e.exercise_id, path: `changes.exercises[${i}].exercise_id` },
        ...(e.substituted_for ? [{ id: e.substituted_for, path: `changes.exercises[${i}].substituted_for` }] : []),
      ]);
      errors.push(...unknownExercises(exerciseIds, state.custom));
      if (changes.notes !== undefined && (state.snapshot.sharing as { notes?: boolean } | undefined)?.notes === false) {
        errors.push({ path: "changes.notes", message: "the user doesn't share workout notes with you, so you can't edit them" });
      }
      const next = applyChanges(w, changes, state.snapshot.timezone);
      if (next.ended_at && Date.parse(next.ended_at) < Date.parse(next.started_at)) {
        errors.push({ path: "changes.ended_at", message: "ends before it starts" });
      }
      if (Date.parse(next.started_at) > ctx.now().getTime()) errors.push({ path: "changes.started_at", message: "that's in the future" });
      if (!next.exercises.length && !next.cardio.length) errors.push({ path: "changes", message: "a workout needs exercises or cardio" });
      if (errors.length) return rejected("Change", errors);
      if (sameWorkout(w, next)) return text({ session_id: w.session_id, status: "unchanged", note: "The workout already looks like that; nothing was queued." });

      await enqueue(ctx, "workout_update", ulid(ctx.now().getTime()), { session_id: w.session_id, changes });
      return text({
        ...brief(next),
        status: "queued",
        changed: Object.keys(changes).filter((k) => (changes as Record<string, unknown>)[k] !== undefined),
        note: `${UNDO_NOTE} The current version is kept there.`,
      });
    },
  );

  server.registerTool(
    "delete_workouts",
    {
      title: "Delete workouts",
      description: `Moves up to ${MAX_DELETE} workouts to Recently deleted, where the user can restore them for 30 days. Confirm with the user first, naming each workout (date and name).`,
      inputSchema: { session_ids: SessionIds.describe("session_ids from list_workouts.") },
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    },
    async ({ session_ids }) => {
      const loaded = await loadBoth();
      if (!loaded.ok) return loaded.result;
      const { view } = loaded;
      const errors: Issue[] = [];
      const live: ViewWorkout[] = [];
      const unsent: { w: ViewWorkout; itemId: string }[] = [];
      [...new Set(session_ids)].forEach((id, i) => {
        const path = `session_ids[${i}]`;
        const w = findWorkout(view, id);
        if (!w) {
          errors.push({ path, message: trashFor(view, id).length ? `${id} is already in Recently deleted` : `no workout "${id}"; use list_workouts` });
          return;
        }
        const log = w.pending === "logged" ? view.pendingLogs.get(w.external_id ?? "") : undefined;
        if (!log) live.push(w);
        else if (log.sessions === 1) unsent.push({ w, itemId: log.itemId });
        else errors.push({ path, message: `${id} is part of an import of ${log.sessions} workouts the phone hasn't picked up yet; delete it after the app has synced` });
      });
      if (errors.length) return rejected("Deletion", errors);

      if (unsent.length) await ctx.store.deleteOutbox(ctx.account.accountId, unsent.map((u) => u.itemId));
      if (live.length) {
        await enqueue(ctx, "workout_delete", ulid(ctx.now().getTime()), { session_ids: live.map((w) => w.session_id) });
      }
      return text({
        status: "queued",
        deleted: live.map(brief),
        ...(unsent.length ? { removed_before_sync: unsent.map((u) => brief(u.w)) } : {}),
        note: [live.length ? UNDO_NOTE : "", unsent.length ? "Workouts logged from chat that hadn't reached the phone were removed right away." : ""]
          .filter(Boolean)
          .join(" "),
      });
    },
  );

  server.registerTool(
    "restore_workouts",
    {
      title: "Restore workouts",
      description:
        "Brings workouts back from Recently deleted (last 30 days). For a workout that was edited, this restores the version before the newest edit, and the current version goes to Recently deleted. Confirm with the user first.",
      inputSchema: { session_ids: SessionIds.describe("session_ids from list_workouts with include_deleted, or get_workout's trash.") },
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
    },
    async ({ session_ids }) => {
      const loaded = await loadBoth();
      if (!loaded.ok) return loaded.result;
      const { view } = loaded;
      const errors: Issue[] = [];
      const restore: ViewDeleted[] = [];
      [...new Set(session_ids)].forEach((id, i) => {
        const newest = trashFor(view, id)[0];
        if (newest) restore.push(newest);
        else {
          const w = findWorkout(view, id);
          errors.push({
            path: `session_ids[${i}]`,
            message: w ? `${id} isn't in Recently deleted; there's nothing to restore` : `no workout "${id}" in Recently deleted; use list_workouts with include_deleted`,
          });
        }
      });
      if (errors.length) return rejected("Restore", errors);
      await enqueue(ctx, "workout_restore", ulid(ctx.now().getTime()), { session_ids: restore.map((t) => t.workout.session_id) });
      return text({
        status: "queued",
        restored: restore.map((t) => ({
          ...brief(t.workout),
          from: t.reason === "edited" ? "the version before the last edit (the current version goes to Recently deleted)" : "Recently deleted",
        })),
        note: APPLY_NOTE,
      });
    },
  );

  // ── Profile, constraints, notes, body metrics, programs ─────────────────

  server.registerTool(
    "update_profile",
    {
      title: "Update profile",
      description:
        "Changes the user's units, profile, goals or schedule. Only the fields given change; lists replace. It can't change sharing (what the user lets you see): only the user can, in the app.",
      inputSchema: SettingsChange,
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    },
    async (input) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const change = compactSettings(input);
      if (!change) return error("Nothing to change: give at least one field.");
      const year = Number(loaded.state.today.slice(0, 4));
      const by = change.profile?.birth_year;
      if (by !== undefined && (by > year - 5 || by < year - 110)) {
        return rejected("Profile", [{ path: "profile.birth_year", message: `${by} isn't a plausible birth year` }]);
      }
      await enqueue(ctx, "settings", ulid(ctx.now().getTime()), change);
      return text({
        status: "queued",
        changes: change,
        note: `${APPLY_NOTE} Profile, goals and schedule count for planning in this chat right away${change.units ? "; the units change shows after the phone syncs" : ""}.`,
      });
    },
  );

  server.registerTool(
    "save_constraint",
    {
      title: "Save constraint",
      description:
        "Creates, updates or removes an injury, an exercise or movement to avoid, or a preference. Omit id to create; give id to update (only the fields given change) or id with remove: true to remove. Plans saved from this chat respect it right away.",
      inputSchema: ConstraintInput,
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
    },
    async (input) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const existing = input.id ? state.constraints.find((c) => c.id === input.id) : undefined;
      if (input.id && !existing) {
        const ids = state.constraints.filter((c) => c.id).map((c) => `${c.id} (${c.description})`).join(", ") || "none have ids yet";
        return error(`Unknown constraint id "${input.id}". The user's constraints: ${ids}. Omit id to create one.`);
      }
      if (input.remove) {
        if (!input.id) return error("remove needs the id of the constraint to remove.");
        await enqueue(ctx, "constraint", ulid(ctx.now().getTime()), { remove_id: input.id });
        return text({ constraint_id: input.id, status: "queued", removed: existing!.description, note: APPLY_NOTE });
      }
      const constraint = mergeConstraint(input.id ?? ulid(ctx.now().getTime()), input, existing);
      const errors = checkConstraint(constraint, state.custom);
      if (errors.length) return rejected("Constraint", errors);
      await enqueue(ctx, "constraint", ulid(ctx.now().getTime()), { constraint });
      return text({
        constraint_id: constraint.id,
        status: "queued",
        constraint,
        note: `Plans saved from this chat respect it right away. ${APPLY_NOTE}`,
      });
    },
  );

  server.registerTool(
    "save_note",
    {
      title: "Save note",
      description:
        "Adds, updates or removes a note in the user's training journal (\"left knee sore after squats\"). Omit id to add; give id to update, or id with remove: true to remove.",
      inputSchema: NoteInput,
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
    },
    async (input) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      type Note = { id?: string; date?: string; text?: string; tags?: string[] };
      let notes = ((state.snapshot.notes as Note[] | undefined) ?? []).slice();
      for (const item of state.outbox.filter((i) => i.kind === "note")) {
        const p = item.payload;
        notes = p.remove_id ? notes.filter((n) => n.id !== p.remove_id) : [...notes.filter((n) => n.id !== p.note?.id), p.note];
      }
      const existing = input.id ? notes.find((n) => n.id === input.id) : undefined;
      if (input.id && !existing) return error(`Unknown note id "${input.id}". Note ids are in get_training_context (notes). Omit id to add a note.`);
      if (input.remove) {
        if (!input.id) return error("remove needs the id of the note to remove.");
        await enqueue(ctx, "note", ulid(ctx.now().getTime()), { remove_id: input.id });
        return text({ note_id: input.id, status: "queued", removed: true, note: APPLY_NOTE });
      }
      const text_ = input.text ?? existing?.text;
      if (!text_) return rejected("Note", [{ path: "text", message: "text is required when adding a note" }]);
      const date = input.date ?? existing?.date ?? state.today;
      const tags = input.tags ?? existing?.tags;
      const note = { id: input.id ?? ulid(ctx.now().getTime()), date, text: text_, ...(tags?.length ? { tags } : {}) };
      await enqueue(ctx, "note", ulid(ctx.now().getTime()), { note });
      return text({ note_id: note.id, status: "queued", saved: note, note: APPLY_NOTE });
    },
  );

  server.registerTool(
    "log_body_metrics",
    {
      title: "Log body metrics",
      description:
        "Records body weight (kg), body fat %, resting heart rate, HRV (ms), sleep (hours), VO2 max, or tape measurements in cm (neck_cm; waist_cm at the navel for men, at the narrowest point for women; hips_cm at the widest point, women), or caliper skinfolds in mm (Jackson-Pollock 3-site: men chest_mm, abdomen_mm, thigh_mm; women triceps_mm, suprailiac_mm, thigh_mm; or all seven sites, which adds midaxillary_mm, triceps_mm, subscapular_mm, suprailiac_mm for men and chest_mm, midaxillary_mm, subscapular_mm, abdomen_mm for women; all on the same date), or a body-fat scan (body_fat_pct with scan: dexa, bod_pod or underwater), one entry per type and date. A scan corrects the app's tape and caliper estimates for this person (body.body_fat in get_training_context). Convert pounds to kg and inches to cm (× 2.54) first. With sex and height set, the app turns neck, waist (and hips) into a body-fat estimate, and with sex, birth year, height and weight it estimates calories per workout (active_kcal in recent_sessions; Apple Watch's measured number replaces the estimate when Health has one, marked active_kcal_measured).",
      inputSchema: { metrics: BodyMetrics },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    },
    async ({ metrics }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const errors = checkMetrics(metrics, state.today);
      if (errors.length) return rejected("Metrics", errors);
      const warnings: Issue[] = [];
      // A weight far from the last one is usually pounds sent as kilograms.
      const body = state.snapshot.body as { weight?: { latest?: number } } | undefined;
      const unit = (state.snapshot.units as { body_weight?: string } | undefined)?.body_weight;
      const lastKg = body?.weight?.latest ? body.weight.latest / (unit === "lb" ? 2.20462 : 1) : undefined;
      metrics.forEach((m, i) => {
        if (m.type === "weight_kg" && lastKg && Math.abs(m.value - lastKg) / lastKg > 0.2) {
          warnings.push({ path: `metrics[${i}].value`, message: `${m.value} kg is far from the last weight (${lastKg.toFixed(1)} kg); check the unit with the user` });
        }
      });
      await enqueue(ctx, "body_metrics", ulid(ctx.now().getTime()), { metrics });
      return text({ status: "queued", metrics: metrics.length, ...warningsOut(warnings), note: APPLY_NOTE });
    },
  );

  server.registerTool(
    "list_body_metrics",
    {
      title: "List body metrics",
      description:
        "Reads the user's body values day by day, newest first: weight (kg), body fat %, tape (cm), caliper skinfolds (mm), resting heart rate, HRV, sleep, VO2 max, each with its source (you or the user, tape or caliper estimate, a dexa/bod_pod/underwater scan, Apple Health; a day can hold one per source). Body-fat readings after a scan also carry corrected: the value once the scan's correction is applied. Use it to find a wrong entry before fixing it with log_body_metrics (same type and date replaces it) or update_body_metrics / delete_body_metrics (pass source to touch only one of a day's values). Needs body data shared.",
      inputSchema: {
        type: z.enum(METRIC_TYPES).optional().describe("Only this type."),
        from: IsoDate.optional().describe("First day, YYYY-MM-DD."),
        to: IsoDate.optional().describe("Last day."),
        limit: z.number().int().min(1).max(500).optional().describe("Default 100."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ type, from, to, limit }) => {
      const loaded = await loadBoth();
      if (!loaded.ok) return loaded.result;
      const { view, body } = loaded;
      if (!body) {
        return text({ note: "The phone hasn't sent body history: the user may not share body data, or needs the latest OpenWeights app. Ask them to open the app.", entries: [] });
      }
      const matching = body
        .filter((e) => (!type || e.type === type) && (!from || e.date >= from) && (!to || e.date <= to));
      const n = limit ?? 100;
      const note = historyNote(view);
      return text({ ...(note ? { note } : {}), as_of: view.as_of, total: matching.length, entries: matching.slice(0, n) });
    },
  );

  server.registerTool(
    "update_body_metrics",
    {
      title: "Update body metrics",
      description:
        "Changes body values in one step: a new value, a new date (moving an entry onto a day replaces that day's value of the type), or both. Find entries with list_body_metrics first. Before calling, tell the user exactly what will change and get their OK. Tape and caliper changes work out that day's body fat again.",
      inputSchema: { changes: BodyMetricUpdates },
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    },
    async ({ changes }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const today = loaded.state.today;
      const errors: Issue[] = [];
      changes.forEach((c, i) => {
        if (c.new_date && c.new_date > today) errors.push({ path: `changes[${i}].new_date`, message: `${c.new_date} is in the future` });
        if (c.new_date === undefined && c.value === undefined) errors.push({ path: `changes[${i}]`, message: "give new_date, value or both" });
        if (c.value !== undefined) errors.push(...checkMetrics([{ type: c.type, date: c.new_date ?? c.date, value: c.value }], today).map((e) => ({ ...e, path: `changes[${i}].value` })));
      });
      if (errors.length) return rejected("Changes", errors);
      await enqueue(ctx, "body_metrics_update", ulid(ctx.now().getTime()), { changes });
      return text({ status: "queued", changed: changes.length, note: APPLY_NOTE });
    },
  );

  server.registerTool(
    "delete_body_metrics",
    {
      title: "Delete body metrics",
      description:
        "Deletes body values by type and date (a wrong weight, a mistyped measurement). Before calling, tell the user exactly which values will be deleted and get their OK: it can't be undone. Deleting a tape or caliper measurement also removes the body-fat estimate made from it that day. Values that came from Apple Health come back on the next read unless the user deletes them in Health too.",
      inputSchema: { metrics: BodyMetricKeys },
      annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    },
    async ({ metrics }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const future = metrics.flatMap((m, i) => (m.date > loaded.state.today ? [{ path: `metrics[${i}].date`, message: `${m.date} is in the future` }] : []));
      if (future.length) return rejected("Deletion", future);
      await enqueue(ctx, "body_metrics_delete", ulid(ctx.now().getTime()), { metrics });
      return text({ status: "queued", deleted: metrics.length, note: APPLY_NOTE });
    },
  );

  server.registerTool(
    "respond_to_program",
    {
      title: "Respond to program",
      description: "Accepts or declines a program waiting for the user's answer in the app, when the user tells you their decision.",
      inputSchema: {
        program_id: z.string().describe("program id from get_training_context (program) or save_program."),
        action: z.enum(["accept", "decline"]),
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    },
    async ({ program_id, action }) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const known = programIds(state);
      if (!known.has(program_id)) {
        return error(`Unknown program "${program_id}". Known programs: ${[...known].join(", ") || "none"}.`);
      }
      await enqueue(ctx, "program_response", ulid(ctx.now().getTime()), { program_id, action });
      return text({ program_id, status: "queued", action, note: APPLY_NOTE });
    },
  );

  return server;
}
