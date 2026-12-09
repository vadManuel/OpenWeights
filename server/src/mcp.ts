import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { MEASURES, MUSCLES, PATTERNS, getExercise, searchExercises, summarize } from "./catalog";
import { type Account, open } from "./crypto";
import {
  SECTION_KEYS,
  Snapshot,
  customExercises,
  gymEquipment,
  resolveGym,
  selectSections,
  staleness,
} from "./snapshot";
import type { Store } from "./store";

export const SERVER_NAME = "clout";
export const SERVER_VERSION = "0.1.0";

/**
 * Domain rules, not scripts: say what matters and leave the coaching to the model
 * (docs/plan-schema.md → Model support).
 */
export const INSTRUCTIONS = `Clout is the user's workout tracker. Their training history lives on their phone; this server holds the latest summary the phone synced.

- Call get_training_context before advising or planning. Respect every entry in constraints (injuries, exercises to avoid). If the data is stale, say so.
- Each workout happens at one of the user's gyms: the one the user names, else gyms.by_day for that weekday, else gyms.default_gym_id. Pass that gym's id to search_exercises on every search, and only use exercises it returns.
- Use exact exercise ids from search_exercises. Prefer staples unless the user wants variety.
- Prescribe sets, reps or rep ranges, and effort (RPE). Do not prescribe weights: the app works them out from the user's current strength and the gym's equipment.
- Explain the reasoning briefly, in terms of the user's goals, recovery, and recent training.`;

export interface ToolContext {
  account: Account;
  store: Store;
  now: () => Date;
}

type Loaded = { ok: true; snapshot: Snapshot } | { ok: false; result: CallToolResult };

function text(value: unknown): CallToolResult {
  return { content: [{ type: "text", text: typeof value === "string" ? value : JSON.stringify(value) }] };
}

function error(message: string): CallToolResult {
  return { content: [{ type: "text", text: message }], isError: true };
}

async function loadSnapshot(ctx: ToolContext): Promise<Loaded> {
  const row = await ctx.store.getAccount(ctx.account.accountId);
  if (!row || !row.snapshot) {
    return {
      ok: false,
      result: error(
        "No training data has been synced yet. Ask the user to open the Clout app once so it can sync, then try again.",
      ),
    };
  }
  let raw: unknown;
  try {
    raw = await open(ctx.account, "snapshot", row.snapshot.snapshotId, row.snapshot.envelope);
  } catch {
    return { ok: false, result: error("The synced data could not be decrypted. Ask the user to reconnect Clout from the app.") };
  }
  const parsed = Snapshot.safeParse(raw);
  if (!parsed.success) {
    return { ok: false, result: error("The synced data is malformed. Ask the user to update the Clout app and sync again.") };
  }
  return { ok: true, snapshot: parsed.data as Snapshot };
}

export function buildMcpServer(ctx: ToolContext): McpServer {
  const server = new McpServer({ name: SERVER_NAME, version: SERVER_VERSION }, { instructions: INSTRUCTIONS });

  server.registerTool(
    "get_training_context",
    {
      title: "Get training context",
      description:
        "The user's training summary: profile, goals, constraints (injuries and exercises to avoid), gyms and their equipment, schedule, per-muscle recovery, training load, recent sessions, per-exercise strength stats, conditioning, long-term trends, current program, how recent plans went, and notes. Loads are in the user's units. Call this first. Pass `sections` to limit the optional parts; the core (profile, goals, constraints, gyms, schedule, recovery, training load, program, plan outcomes) is always included.",
      inputSchema: {
        sections: z
          .array(z.enum(SECTION_KEYS))
          .optional()
          .describe("Optional sections to include. Omit for everything."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ sections }) => {
      const loaded = await loadSnapshot(ctx);
      if (!loaded.ok) return loaded.result;
      const stale = staleness(loaded.snapshot.as_of, ctx.now());
      const body = selectSections(loaded.snapshot, sections);
      return text(stale.note ? { note: stale.note, ...body } : body);
    },
  );

  server.registerTool(
    "search_exercises",
    {
      title: "Search exercises",
      description:
        "Find exercises in the catalog and the user's custom exercises. Results only include exercises the given gym can do. Always pass gym_id for the gym the workout is at (check gyms.by_day for the weekday); without it, results are for the default gym only. Pass \"any\" to ignore equipment. Staples rank first. Returns ids to use in plans, with pattern, measure, muscles, and equipment.",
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
      const loaded = await loadSnapshot(ctx);
      if (!loaded.ok) return loaded.result;
      const snap = loaded.snapshot;
      let owned: Set<string> | null = null;
      let gymName = "any equipment";
      if (gym_id !== "any") {
        const gym = resolveGym(snap.gyms, gym_id);
        if (gym_id && !gym) {
          const ids = snap.gyms.gyms.map((g) => `${g.id} (${g.name})`).join(", ");
          return error(`Unknown gym_id "${gym_id}". The user's gyms are: ${ids}. Or pass "any".`);
        }
        owned = gymEquipment(gym);
        gymName = gym ? gym.name : "bodyweight only";
      }
      const results = searchExercises({ query, muscles, pattern, measure, owned, limit }, customExercises(snap));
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
      let custom: ReturnType<typeof customExercises> = [];
      if (id.startsWith("custom:")) {
        const loaded = await loadSnapshot(ctx);
        if (!loaded.ok) return loaded.result;
        custom = customExercises(loaded.snapshot);
      }
      const ex = getExercise(id, custom);
      if (!ex) return error(`No exercise with id "${id}". Use search_exercises to find valid ids.`);
      const { images, ...rest } = ex;
      return text({ ...rest, ...(images?.length ? { image: images[0] } : {}) });
    },
  );

  return server;
}
