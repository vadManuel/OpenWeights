import presetsJson from "../../catalog/gym-presets.json";
import type { GymChange } from "./plan";
import type { Gym, Gyms } from "./snapshot";

interface Preset {
  id: string;
  name: string;
  items: string[];
  notes?: string;
  default_weights?: Partial<Record<"lb" | "kg", Record<string, unknown>>>;
}

export const PRESETS = (presetsJson as unknown as { presets: Preset[] }).presets;
const DAYS = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"] as const;

export interface ApplyOptions {
  /** Id for a created gym: a ULID from save_gym, or the payload's "new:<slug>" in imports. */
  newId: string;
  now: string;
  units: "lb" | "kg";
}

export type ApplyResult = { ok: true; gyms: Gyms; gym: Gym | null } | { ok: false; error: string };

const listGyms = (gyms: Gyms) => gyms.gyms.map((g) => `${g.id} (${g.name})`).join(", ");

/**
 * Applies one change to a copy of the gyms. Used three ways: by save_gym, by
 * prepare_import for gyms carried in a link, and to overlay pending save_gym
 * changes on the stored snapshot until the phone picks them up.
 */
export function applyGymChange(current: Gyms, change: GymChange, opts: ApplyOptions): ApplyResult {
  const gyms: Gyms = structuredClone(current);
  const creating = !change.id || change.id.startsWith("new:") && !gyms.gyms.some((g) => g.id === change.id);
  let gym: Gym;

  if (creating) {
    if (!change.name) return { ok: false, error: "name is required when creating a gym" };
    if (change.archive) return { ok: false, error: "can't archive a gym that doesn't exist yet" };
    gym = { id: opts.newId, name: change.name, items: [], updated_by: "assistant", updated_at: opts.now };
    if (change.preset) {
      const preset = PRESETS.find((p) => p.id === change.preset);
      if (!preset) return { ok: false, error: `unknown preset "${change.preset}". Presets: ${PRESETS.map((p) => p.id).join(", ")}` };
      gym.items = [...preset.items] as Gym["items"];
      if (preset.notes) gym.notes = preset.notes;
      const w = preset.default_weights?.[opts.units];
      if (w) gym.weights = structuredClone(w);
    }
    gyms.gyms.push(gym);
  } else {
    const found = gyms.gyms.find((g) => g.id === change.id);
    if (!found) return { ok: false, error: `unknown gym id "${change.id}". The user's gyms are: ${listGyms(gyms)}` };
    if (change.preset) return { ok: false, error: "preset only applies when creating a gym" };
    gym = found;
    if (change.name) gym.name = change.name;
    gym.updated_by = "assistant";
    gym.updated_at = opts.now;
  }

  if (change.items) gym.items = [...new Set(change.items)] as Gym["items"];
  if (change.add_items) gym.items = [...new Set([...gym.items, ...change.add_items])] as Gym["items"];
  if (change.remove_items) gym.items = gym.items.filter((i) => !change.remove_items!.includes(i));
  if (change.weights) {
    const before = (gym.weights ?? {}) as Record<string, unknown>;
    gym.weights = { ...before, ...change.weights };
    // Machine by machine, as the phone merges them: an entry replaces that machine's.
    if (change.weights.machines) {
      gym.weights.machines = { ...((before.machines as Record<string, unknown> | undefined) ?? {}), ...change.weights.machines };
    }
  }
  if (change.notes !== undefined) gym.notes = change.notes;
  if (change.temporary_from) gym.temporary_from = change.temporary_from;
  if (change.temporary_until) gym.temporary_until = change.temporary_until;
  if (change.make_default) gyms.default_gym_id = gym.id;
  if (change.set_days?.length) {
    gyms.by_day = { ...(gyms.by_day ?? {}) };
    for (const d of change.set_days) gyms.by_day[d] = gym.id;
  }

  if (change.archive) {
    if (gyms.default_gym_id === gym.id) {
      return { ok: false, error: "can't archive the default gym; make another gym the default first (make_default)" };
    }
    gyms.gyms = gyms.gyms.filter((g) => g.id !== gym.id);
    if (gyms.by_day) {
      for (const d of DAYS) if (gyms.by_day[d] === gym.id) delete gyms.by_day[d];
    }
    return { ok: true, gyms, gym: null };
  }
  return { ok: true, gyms, gym };
}
