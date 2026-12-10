import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { EQUIPMENT_COVERAGE, type Exercise, MEASURES, MUSCLES, PATTERNS, getExercise, searchExercises, summarize } from "./catalog";
import { type Account, open, seal } from "./crypto";
import { applyGymChange } from "./gyms";
import { MAX_IMPORT_CHARS, encodeImport } from "./importlink";
import { GymChange, HistoryImport, MAX_HISTORY_SESSIONS, MAX_HISTORY_SETS, ProgramPlan, WorkoutPlan } from "./plan";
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
export const SOURCE_URL = "https://github.com/vadManuel/OpenWeights";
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
- Prescribe sets, reps or rep ranges, and effort (RPE). Do not prescribe weights: the app works them out from the user's current strength and the gym's equipment.
- Explain the reasoning briefly, in terms of the user's goals, recovery, and recent training.
- To give the user a workout, save it with save_workout_plan (one or a few sessions) or save_program (a multi-week block). If those tools aren't available to you, call prepare_import and show the user the link it returns. When a tool reports errors, fix them and call it again.
- Gym changes the user mentions ("I bought a pull-up bar", "I'm at a hotel this week") go through save_gym, or in the gyms field of prepare_import. If the user shares a photo of their equipment, read the list back and get their OK before saving.
- Workout history from another app (Fitbod, Strong, Hevy… export) or an OpenWeights export goes through import_history, in batches. Show the user your exercise name → id mapping for anything you weren't sure of before the first call.`;

export interface ToolContext {
  account: Account;
  store: Store;
  now: () => Date;
  importBase: string; // e.g. https://example.com/import
}

interface PendingItem extends OutboxItem {
  payload: Record<string, any>;
}

interface State extends ValidationState {
  outbox: PendingItem[];
  pendingGymChanges: number;
  units: "lb" | "kg";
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

function localDate(now: Date, timezone: string): string {
  try {
    return new Intl.DateTimeFormat("en-CA", { timeZone: timezone }).format(now);
  } catch {
    return now.toISOString().slice(0, 10);
  }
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
  const snapshot = parsed.data as Snapshot;
  const units = ((snapshot.units as { load?: string } | undefined)?.load === "lb" ? "lb" : "kg") as "lb" | "kg";

  const outbox: PendingItem[] = [];
  for (const item of await ctx.store.listOutbox(ctx.account.accountId, ctx.now().toISOString())) {
    try {
      outbox.push({ ...item, payload: await open(ctx.account, item.kind, item.id, item.envelope) });
    } catch {
      // An item we can't read is useless to everyone; skip it.
    }
  }
  let gyms = snapshot.gyms;
  const gymItems = outbox.filter((i) => i.kind === "gym");
  for (const item of gymItems) gyms = replayGymChange(gyms, item.payload, units);

  return {
    ok: true,
    state: {
      snapshot,
      gyms,
      custom: customExercises(snapshot),
      today: localDate(ctx.now(), snapshot.timezone),
      outbox,
      pendingGymChanges: gymItems.length,
      units,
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
      if (state.pendingGymChanges) {
        notes.push(`gyms includes ${state.pendingGymChanges} change(s) saved from chat that the phone hasn't picked up yet.`);
      }
      const body = selectSections({ ...state.snapshot, gyms: state.gyms } as Snapshot, sections);
      return text({ ...(notes.length ? { note: notes.join(" ") } : {}), today: state.today, ...body });
    },
  );

  server.registerTool(
    "search_exercises",
    {
      title: "Search exercises",
      description:
        "Find exercises in the catalog and the user's custom exercises. Results only include exercises the given gym can do, counting equipment that covers other items (e.g. a cable machine covers lat pulldowns). Always pass gym_id for the gym the workout is at; without it, results are for the gym in use today. Pass \"any\" to ignore equipment. Staples rank first. Returns ids to use in plans, with pattern, measure, muscles, and equipment.",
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
        "Validates a workout plan, a program, and/or gym changes, and returns a link that opens them in the user's OpenWeights app for review. Stores nothing. Use this when save_workout_plan / save_program / save_gym aren't available to you. New gyms need an id like \"new:hotel\", which sessions can use as gym_id. Show the user the import_url.",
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
        "Group rows into sessions (one per workout; Fitbod: rows sharing a Date). Map each exercise name with search_exercises (gym_id \"any\"); use new_exercises only when nothing fits, and keep a name → id table so every call uses the same ids. Cardio rows (time/distance, no reps) go in cardio with a modality; climbing and bouldering are climb.",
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
          ? "These replace the imported sessions with the same external_id the next time the app opens (new ones are added)."
          : "These appear in the app's History the next time it opens. Sessions the phone already has (same external_id) are skipped.",
      });
    },
  );

  server.registerTool(
    "save_workout_plan",
    {
      title: "Save workout plan",
      description:
        "Saves one to seven workout sessions to the user's OpenWeights app. Each session is a list of blocks (straight sets, supersets, circuits, cardio) prescribing sets, reps, and effort; the app picks the weights. The server checks exercises, gym equipment, injuries, and recovery: errors mean nothing was saved, warnings are worth mentioning to the user.",
      inputSchema: WorkoutPlan,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    async (plan) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const { state } = loaded;
      const v = validatePlan(plan, state);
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
        note: "It will appear in the user's OpenWeights app the next time the app opens.",
      });
    },
  );

  server.registerTool(
    "save_program",
    {
      title: "Save program",
      description:
        "Saves a multi-week program to the user's OpenWeights app: session templates, a weekly rotation, and one row per week (phase, RPE offset, volume scale). The app generates each week from these and picks the weights. Use save_workout_plan with program_id to override a single upcoming session.",
      inputSchema: ProgramPlan,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    async (program) => {
      const loaded = await loadState(ctx);
      if (!loaded.ok) return loaded.result;
      const v = validateProgram(program, loaded.state);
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
        note: "It will appear in the user's OpenWeights app the next time the app opens.",
      });
    },
  );

  server.registerTool(
    "save_gym",
    {
      title: "Save gym",
      description:
        "Creates or updates one of the user's gyms (where they train and what equipment it has). Omit id to create; give a preset to start from a template (commercial_gym, functional_gym, home_rack, dumbbells_only, kettlebells_home, bands_and_bar, hotel_gym, outdoor_park, bodyweight). For updates, prefer add_items/remove_items. For trips, set temporary_from and temporary_until: the gym is then the default on those dates. The change applies immediately for planning in this chat, and the app shows it with an undo.",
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

  return server;
}
