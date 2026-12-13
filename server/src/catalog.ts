import catalogJson from "../../catalog/exercises.json";
import vocabJson from "../../catalog/vocab.json";

export interface Exercise {
  id: string;
  name: string;
  aliases: string[];
  staple: boolean;
  category: string;
  pattern: string;
  measure: string;
  mechanic?: string | null;
  level?: string;
  unilateral?: boolean;
  primary_muscles: string[];
  secondary_muscles: string[];
  equipment: string[];
  equipment_alternatives: string[][];
  instructions: string[] | string;
  images?: string[];
  /** Can also be done as a timed hold, set by set: plan time_s instead of reps. */
  hold?: boolean;
  custom?: boolean;
}

interface Vocab {
  cardio_modalities: { id: string }[];
  muscle_groups: { id: string }[];
  /** legacy: still accepted (old gyms and plans), never offered as a choice. */
  equipment: { id: string; satisfies?: string[]; aliases?: string[]; legacy?: boolean }[];
  patterns: { id: string }[];
  measures: { id: string }[];
}

const vocab = vocabJson as unknown as Vocab;
const catalog = catalogJson as unknown as {
  version: number;
  exercises: Exercise[];
  deprecated: { id: string; replaced_by: string }[];
};

export const MUSCLES = vocab.muscle_groups.map((m) => m.id) as [string, ...string[]];
export const PATTERNS = vocab.patterns.map((p) => p.id) as [string, ...string[]];
export const MEASURES = vocab.measures.map((m) => m.id) as [string, ...string[]];
/** Every equipment id the server accepts, legacy ids included. */
export const EQUIPMENT = vocab.equipment.map((e) => e.id) as [string, ...string[]];
/**
 * The ids offered to the assistant: no legacy ids (climbing_wall is now bouldering_wall and rope_wall;
 * machines, specialty and strongman_implements are now the items they name one by one).
 */
export const EQUIPMENT_CHOICES = vocab.equipment.filter((e) => !e.legacy).map((e) => e.id) as [string, ...string[]];
export const CARDIO_MODALITIES = vocab.cardio_modalities.map((m) => m.id) as [string, ...string[]];
/**
 * Equipment that loads through a stack or horns, the keys of a gym's weights.machines
 * (the phone's LoadResolver.machineIds). The legacy "machines" is accepted, never offered.
 */
export const MACHINE_IDS = [
  "cable_machine", "lat_pulldown", "leg_press", "hack_squat_machine", "leg_extension_machine", "leg_curl_machine",
  "hip_abductor_machine", "hip_adductor_machine", "calf_raise_machine", "chest_press_machine", "shoulder_press_machine",
  "pec_deck_machine", "row_machine", "t_bar_row_machine", "assisted_pull_up_machine", "biceps_curl_machine",
  "triceps_extension_machine", "seated_dip_machine", "ab_crunch_machine",
] as const;
export const LEGACY_MACHINE_IDS = ["machines"] as const;
export const CATALOG_VERSION = catalog.version;

const equipmentIds = new Set(vocab.equipment.map((e) => e.id));
const equipmentAliases = new Map(vocab.equipment.flatMap((e) => (e.aliases ?? []).map((a) => [a, e.id] as const)));

/** Maps what people (and models) call equipment to catalog ids: "Adjustable bench" → incline_bench. */
export function normalizeEquipment(raw: string): string {
  const key = raw.trim().toLowerCase().replace(/[\s-]+/g, "_");
  if (equipmentIds.has(key)) return key;
  if (equipmentAliases.has(key)) return equipmentAliases.get(key)!;
  for (const variant of [key.replace(/s$/, ""), `${key}s`]) {
    if (equipmentIds.has(variant)) return variant;
    const alias = equipmentAliases.get(variant);
    if (alias) return alias;
  }
  return key; // unknown: validation reports it with the list of valid ids
}

/** "cable_machine covers lat_pulldown; …" for tool descriptions (legacy ids left out). */
export const EQUIPMENT_COVERAGE = vocab.equipment
  .filter((e) => e.satisfies?.length && !e.legacy)
  .map((e) => `${e.id} covers ${e.satisfies!.join(", ")}`)
  .join("; ");

const byId = new Map(catalog.exercises.map((e) => [e.id, e]));
const deprecated = new Map(catalog.deprecated.map((d) => [d.id, d.replaced_by]));
const satisfies = new Map(vocab.equipment.map((e) => [e.id, e.satisfies ?? []]));

/** Everything a set of items covers, following `satisfies` transitively. */
export function ownedEquipment(items: string[]): Set<string> {
  const owned = new Set<string>();
  const stack = [...items];
  while (stack.length) {
    const item = stack.pop()!;
    if (owned.has(item)) continue;
    owned.add(item);
    stack.push(...(satisfies.get(item) ?? []));
  }
  return owned;
}

export function canDo(ex: Pick<Exercise, "equipment" | "equipment_alternatives">, owned: Set<string>): boolean {
  return [ex.equipment, ...(ex.equipment_alternatives ?? [])].some((req) => req.every((i) => owned.has(i)));
}

/** Catalog exercise by id, following deprecations; custom exercises come from the snapshot. */
export function getExercise(id: string, custom: Exercise[] = []): Exercise | undefined {
  const c = custom.find((e) => e.id === id);
  if (c) return c;
  return byId.get(deprecated.get(id) ?? id);
}

export interface SearchOptions {
  query?: string;
  muscles?: string[];
  pattern?: string;
  measure?: string;
  owned?: Set<string> | null; // null = no equipment filter
  limit?: number;
}

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();

/** A name as a key for spotting copies: no brackets, no plural s. "Leg Swings (front)" → "leg swing". */
const nameKey = (s: string) => norm(s.replace(/\([^)]*\)/g, " ")).replace(/(\w{3,})s\b/g, "$1");

/** Catalog exercise ids by name and alias, and by id, to spot custom copies of them. */
const catalogByName = new Map<string, string>();
const catalogBySlug = new Map<string, string>();
for (const ex of catalog.exercises) {
  for (const n of [ex.name, ...ex.aliases]) {
    const key = nameKey(n);
    if (key && !catalogByName.has(key)) catalogByName.set(key, ex.id);
  }
  catalogBySlug.set(nameKey(ex.id.replace(/_/g, " ")), ex.id);
}

/** The catalog exercise with the same name (or alias) as a custom one. */
export function catalogByNameOf(name: string): string | undefined {
  return catalogByName.get(nameKey(name));
}

/** The catalog exercise a custom one copies, by its name or its id's slug. */
export function catalogNamesake(ex: Pick<Exercise, "id" | "name">): string | undefined {
  return catalogByNameOf(ex.name) ?? catalogBySlug.get(nameKey(ex.id.replace(/^custom:/, "").replace(/_/g, " ")));
}

export function searchExercises(opts: SearchOptions, custom: Exercise[] = []): Exercise[] {
  const limit = Math.min(Math.max(opts.limit ?? 20, 1), 50);
  const q = opts.query ? norm(opts.query) : "";
  const qTokens = q ? q.split(" ") : [];
  const scored: { ex: Exercise; score: number }[] = [];

  for (const ex of [...custom, ...catalog.exercises]) {
    if (opts.pattern && ex.pattern !== opts.pattern) continue;
    if (opts.measure && ex.measure !== opts.measure) continue;
    if (opts.owned && !canDo(ex, opts.owned)) continue;
    let score = 0;
    if (opts.muscles?.length) {
      const prim = opts.muscles.filter((m) => ex.primary_muscles.includes(m)).length;
      const sec = opts.muscles.filter((m) => ex.secondary_muscles.includes(m)).length;
      if (prim + sec === 0) continue;
      score += prim * 30 + sec * 8;
    }
    if (qTokens.length) {
      const names = [ex.name, ...ex.aliases].map(norm);
      if (names.includes(q)) score += 200;
      else if (names.some((n) => n.startsWith(q))) score += 120;
      else {
        const hay = names.join(" ") + " " + ex.id.replace(/_/g, " ");
        const hits = qTokens.filter((t) => hay.includes(t)).length;
        if (hits === 0) continue;
        score += (hits / qTokens.length) * 80;
        if (hits < qTokens.length) score -= 20;
      }
    }
    if (ex.staple) score += 25;
    if (ex.custom) score += 10;
    if (ex.category === "mobility" && opts.pattern !== "mobility") score -= 15;
    scored.push({ ex, score });
  }
  // A custom copy of a catalog exercise never ranks above the catalog one.
  const catalogScore = new Map(scored.filter((s) => !s.ex.custom).map((s) => [s.ex.id, s.score]));
  for (const s of scored) {
    if (!s.ex.custom) continue;
    const namesake = catalogNamesake(s.ex);
    const best = namesake === undefined ? undefined : catalogScore.get(namesake);
    if (best !== undefined) s.score = Math.min(s.score, best - 1);
  }
  scored.sort((a, b) => b.score - a.score || a.ex.name.localeCompare(b.ex.name));
  return scored.slice(0, limit).map((s) => s.ex);
}

/** Compact form for search results: what the assistant needs to choose, not instructions or images. */
export function summarize(ex: Exercise) {
  return {
    id: ex.id,
    name: ex.name,
    pattern: ex.pattern,
    measure: ex.measure,
    primary_muscles: ex.primary_muscles,
    secondary_muscles: ex.secondary_muscles,
    equipment: ex.equipment,
    ...(ex.equipment_alternatives?.length ? { equipment_alternatives: ex.equipment_alternatives } : {}),
    ...(ex.unilateral ? { unilateral: true } : {}),
    ...(ex.hold ? { hold: true } : {}),
    ...(ex.staple ? { staple: true } : {}),
    ...(ex.custom ? { custom: true } : {}),
  };
}
