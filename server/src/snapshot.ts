import { z } from "zod";
import { EQUIPMENT, MEASURES, MUSCLES, PATTERNS, type Exercise, ownedEquipment } from "./catalog";

/**
 * The server only validates the parts of the snapshot it relies on (see
 * docs/snapshot-schema.md for the full shape). Everything else passes through to
 * the assistant untouched.
 */
const Day = z.enum(["mon", "tue", "wed", "thu", "fri", "sat", "sun"]);
const EquipmentId = z.enum(EQUIPMENT);
const MuscleGroup = z.enum(MUSCLES);

export const Gym = z.looseObject({
  id: z.string().min(1),
  name: z.string().min(1),
  items: z.array(EquipmentId),
  weights: z.looseObject({}).optional(),
  notes: z.string().optional(),
  temporary_from: z.string().optional(),
  temporary_until: z.string().optional(),
});
export type Gym = z.infer<typeof Gym>;

export const Gyms = z.object({
  default_gym_id: z.string(),
  by_day: z.partialRecord(Day, z.string()).optional(),
  gyms: z.array(Gym),
});
export type Gyms = z.infer<typeof Gyms>;

export const CustomExercise = z.looseObject({
  id: z.string().regex(/^custom:[a-z0-9_]+$/),
  name: z.string(),
  pattern: z.enum(PATTERNS),
  measure: z.enum(MEASURES),
  primary_muscles: z.array(MuscleGroup).min(1),
  secondary_muscles: z.array(MuscleGroup).optional(),
  equipment: z.array(EquipmentId),
  equipment_alternatives: z.array(z.array(EquipmentId)).optional(),
});

export const Snapshot = z.looseObject({
  schema_version: z.string(),
  snapshot_id: z.string(),
  as_of: z.string(),
  timezone: z.string(),
  gyms: Gyms,
  custom_exercises: z.array(CustomExercise).optional(),
});
export type Snapshot = z.infer<typeof Snapshot> & Record<string, unknown>;

export const SECTION_KEYS = [
  "profile",
  "body",
  "recent_sessions",
  "exercise_stats",
  "volume_history",
  "conditioning",
  "long_term",
  "notes",
] as const;
export type SectionKey = (typeof SECTION_KEYS)[number];

/** Always returned: enough to plan safely without anything else. */
const CORE_KEYS = [
  "schema_version",
  "snapshot_id",
  "as_of",
  "timezone",
  "units",
  "sharing",
  "profile",
  "goals",
  "constraints",
  "gyms",
  "schedule",
  "recovery",
  "training_load",
  "program",
  "plan_outcomes",
  "custom_exercises",
  "recent_encouragement",
];

export function selectSections(snapshot: Snapshot, sections?: SectionKey[]): Record<string, unknown> {
  if (!sections?.length) return snapshot;
  const keep = new Set<string>([...CORE_KEYS, ...sections]);
  return Object.fromEntries(Object.entries(snapshot).filter(([k]) => keep.has(k)));
}

export function staleness(asOf: string, now: Date): { hours: number; note?: string } {
  const hours = Math.max(0, (now.getTime() - Date.parse(asOf)) / 3_600_000);
  if (hours < 48) return { hours };
  const days = Math.floor(hours / 24);
  return {
    hours,
    note:
      `This data was last synced ${days} day${days === 1 ? "" : "s"} ago (${asOf}). ` +
      `Anything logged since then is missing; mention this to the user, and ask about recent training if it matters.`,
  };
}

const DAYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"] as const;

/**
 * The gym a session uses: explicit id, else a temporary gym whose dates cover the day
 * (a trip), else the by_day gym for the weekday, else the default.
 */
export function resolveGym(gyms: Gyms, gymId?: string, date?: string): Gym | undefined {
  if (gymId) return gyms.gyms.find((g) => g.id === gymId);
  if (date) {
    const trip = gyms.gyms.find((g) => g.temporary_until && g.temporary_until >= date && (g.temporary_from ?? "") <= date);
    if (trip) return trip;
  }
  if (date && gyms.by_day) {
    const day = DAYS[new Date(`${date}T12:00:00Z`).getUTCDay()]!;
    const id = gyms.by_day[day];
    const g = id && gyms.gyms.find((x) => x.id === id);
    if (g) return g;
  }
  return gyms.gyms.find((g) => g.id === gyms.default_gym_id) ?? gyms.gyms[0];
}

export function gymEquipment(gym: Gym | undefined): Set<string> {
  return ownedEquipment(gym?.items ?? []);
}

export function customExercises(snapshot: Snapshot): Exercise[] {
  return (snapshot.custom_exercises ?? []).map((c) => ({
    aliases: [],
    staple: false,
    category: "strength",
    secondary_muscles: [],
    equipment_alternatives: [],
    instructions: "",
    ...c,
    custom: true,
  })) as Exercise[];
}
