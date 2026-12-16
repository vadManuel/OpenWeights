# Training Snapshot Schema — v1 (draft)

The snapshot is what the phone uploads after anything changes, and what the assistant
reads through `get_training_context`. The phone remains the source of truth; the
snapshot is a **derived, read-only, LLM-shaped summary**, never a backup.

"The assistant" means whichever MCP client the user connects (Claude, ChatGPT,
Gemini, a local model). Nothing in the schema is specific to one vendor.

## Design rules

1. **Pre-computed, not raw.** The assistant gets e1RMs, paces, zone time, recovery,
   training load, and weekly volume, never raw logs to do arithmetic over.
2. **Bounded size.** Target ≤ 30 KB JSON (~7k tokens). Every list has a cap.
3. **User's units.** The phone emits loads in the user's display unit, declared once
   in `units`. The assistant never converts.
4. **Stable IDs + names.** Every exercise carries its catalog `id` *and* `name`.
   The ID is for tools, the name is for reading.
5. **Absence is explicit.** If the user turned off a section, `sharing` says so,
   so a missing section reads as "not shared", not "zero".
6. **Data minimization.** Age instead of birthdate, no names, emails, or locations.
7. **Dates.** Calendar days are local `YYYY-MM-DD`; instants are ISO 8601 with offset.
8. **One vocabulary.** Muscle groups, equipment, movement patterns and measures are defined
   once in [`catalog/vocab.json`](../catalog/vocab.json). The types below mirror it.

## Top level

```ts
interface TrainingSnapshot {
  schema_version: "1.0";
  snapshot_id: string;          // ULID, sortable
  as_of: string;                // instant the phone built it
  timezone: string;             // IANA, e.g. "America/Chicago"
  app_version: string;
  units: {
    load: "kg" | "lb";
    body_weight: "kg" | "lb";
    distance: "km" | "mi";            // run/walk/bike/hike; pace is per this unit
    swim_distance: "m" | "yd";        // swim pace is per 100 of this unit
  };                                  // rowing / ski erg pace is always per 500 m
  sharing: Partial<Record<SectionKey, boolean>>; // false = user withheld section

  profile: Profile;
  goals: Goals;
  constraints: Constraint[];          // cap 20
  gyms: Gyms;                         // where they train and what each place has
  schedule: Schedule;
  body?: BodyMetrics;                 // HealthKit-derived; on by default, omitted if withheld
  recovery: MuscleRecovery[];         // one per MuscleGroup
  training_load: TrainingLoad;        // whole-body, lifting + cardio
  recent_sessions: SessionSummary[];  // last 14 days, cap 12
  exercise_stats: ExerciseStat[];     // performed in last 180 days, cap 60
  volume_history: WeeklyVolume[];     // last 12 weeks
  conditioning: ConditioningStats;
  long_term: LongTermStats;
  program: ActiveProgram | null;
  plan_outcomes: PlanOutcome[];       // last 10 plans the assistant made
  notes: CoachNote[];                 // last 15 user notes
  custom_exercises: CustomExercise[]; // user's own library additions, cap 100
  recent_encouragement: string[];     // last 40 lines of encouragement the phone received, newest first (#20)
}

interface CustomExercise {            // same shape as NewExercise in plan-schema.md
  id: string;                         // "custom:<slug>"
  name: string;
  pattern: PatternId;
  measure: Measure;
  primary_muscles: MuscleGroup[];
  secondary_muscles?: MuscleGroup[];
  equipment: EquipmentId[];
  equipment_alternatives?: EquipmentId[][];
  added_by: "user" | "assistant";
}

type Measure = "load_reps" | "bodyweight" | "reps" | "time" | "load_distance";
type PatternId = string;              // catalog/vocab.json patterns[].id

type SectionKey =
  | "profile" | "body" | "recent_sessions" | "exercise_stats"
  | "volume_history" | "conditioning" | "long_term" | "notes";
```

## Who the user is

```ts
interface Profile {
  age_years?: number;
  sex?: "female" | "male";            // optional; informs programming and norms
  height_cm?: number;
  experience: "beginner" | "intermediate" | "advanced";
  training_age_years?: number;        // consistent lifting, user-reported
  cardio_experience?: "none" | "recreational" | "trained";
  heart_rate?: HeartRateProfile;      // needed for zone-based cardio
}

interface HeartRateProfile {
  max_bpm: number;
  max_source: "measured" | "estimated"; // estimated = 208 − 0.7 × age (Tanaka)
  resting_bpm?: number;               // HealthKit 30-day average
  zone_model: "pct_max" | "hrr";      // hrr (Karvonen) when resting_bpm is known
  zones: [number, number, number, number, number]; // lower bpm bound of Z1–Z5
}

interface Goals {
  primary: "strength" | "hypertrophy" | "general_fitness" | "endurance" | "fat_loss";
  secondary?: Goals["primary"][];
  focus_muscles?: MuscleGroup[];      // "bring up my rear delts"
  target_lifts?: { exercise_id: string; name: string; target_e1rm: number; by?: string }[];
  target_events?: {                   // "half marathon Apr 12, sub 1:50"
    modality: CardioModality;
    description: string;
    distance?: number;                // in units.distance (or swim_distance)
    target_time_s?: number;
    date?: string;
  }[];
  notes?: string;                     // free text, ≤ 500 chars
}

interface Constraint {
  kind: "injury" | "avoid_exercise" | "avoid_movement" | "preference";
  description: string;                // "Left shoulder impingement, no overhead pressing"
  muscles?: MuscleGroup[];
  exercise_ids?: string[];
  severity?: "mild" | "moderate" | "severe";
  since?: string;                     // date
  until?: string;                     // date; absent = ongoing
}
```

## Where and when they train

```ts
type Day = "mon" | "tue" | "wed" | "thu" | "fri" | "sat" | "sun";

interface Gyms {
  default_gym_id: string;             // used when nothing else says otherwise
  by_day?: Partial<Record<Day, string>>; // "the Y on weekdays, home on weekends"
  gyms: Gym[];                        // cap 10, archived gyms excluded
}

interface Gym {
  id: string;                         // ULID; "new:<slug>" only inside an import payload
  name: string;                       // user's label: "Home garage", "Work gym", "Hotel"
  items: EquipmentId[];               // empty = bodyweight only
  weights?: AvailableWeights;         // omitted = generic defaults for units.load
  notes?: string;                     // ≤ 280 chars: "rack busy 5–7pm", "cables max 90 lb"
  temporary_from?: string;            // date; with until, the default gym on those dates (a trip)
  temporary_until?: string;           // date; travel gyms archive themselves after it
  updated_by: "user" | "assistant";
  updated_at: string;
}

// Used by the phone to round loads and by the assistant to respect limits.
// All values in units.load.
interface AvailableWeights {
  dumbbells?: number[] | { min: number; max: number; step: number };
  kettlebells?: number[];
  kettlebell_unit?: "lb" | "kg";       // printed on the bells when not the user's unit; kettlebells are then in it
  barbell?: number;                   // bar weight: 45 lb / 20 kg
  plates?: number[];                  // one per pair: [45, 35, 25, 10, 5, 2.5]
  machine_step?: number;              // stack increment for machines and cables
  ez_bar?: number;                    // EZ bar, when not the standard 25 lb / 10 kg
  trap_bar?: number;                  // trap bar, when not the standard 55 lb / 25 kg
  smith_bar?: number;                 // Smith bar as counted; defaults to barbell
  machine_max?: number;               // heaviest stack, if it limits anything
  machines?: { [id: EquipmentId]: MachineWeights }; // one machine's own numbers; a machine
                                      // without an entry uses machine_step / machine_max
}

// Keys of AvailableWeights.machines: cable_machine, lat_pulldown, leg_press and the named
// machines (chest_press_machine, leg_curl_machine, …; the legacy `machines` is accepted).
// A machine with no entry of its own uses the entry of an item that covers it
// (cable_machine's for lat_pulldown). Changes merge machine by machine: an entry replaces
// that machine's whole entry.
interface MachineWeights {
  unit?: "lb" | "kg";                 // what's printed on the stack; absent = units.load.
                                      // Every other number here is in this unit.
  plates?: boolean;                   // plates on horns instead of a pinned stack
                                      // (absent: true for leg_press, false otherwise)
  min?: number;                       // even stack: lightest pin (default: step)
  step?: number;                      // even stack: step between pins
  max?: number;                       // even stack: heaviest pin
  values?: number[];                  // uneven stack: every pin, lightest first, strictly
                                      // ascending; wins over min/step/max
  addons?: number[];                  // small weights that add to any pin, any combination
  sled?: number;                      // plate-loaded: what the sled counts as; absent = not counted
  stacks?: 1 | 2;                     // cable_machine: one stack or two
  name?: string;                      // what the user calls this one, when the gym has more than one
  others?: MachineWeights[];          // more of the same machine, each with its own numbers and name
}
// "My lat pulldown is a kg stack in 5s with a 2.5 add-on" →
//   machines: { lat_pulldown: { unit: "kg", step: 5, addons: [2.5] } }

// One of catalog/vocab.json equipment[].id (78 ids, 74 offered: barbell, squat_rack,
// dumbbells, cable_machine, lat_pulldown, leg_press, chest_press_machine, leg_curl_machine, …,
// pull_up_bar, ghd, atlas_stones, heavy_bag, … plus cardio: rower, treadmill, pool,
// bouldering_wall, rope_wall, …).
// Some items satisfy others (adjustable_dumbbells → dumbbells, cable_machine → lat_pulldown).
// Legacy ids (`legacy: true` in vocab.json) are still accepted in gyms and exercises but no
// longer offered; each satisfies the items that replaced it: machines → the 16 named machines
// plus back_extension_bench and ghd; specialty → chains, axle_bar, climbing_rope, …;
// strongman_implements → atlas_stones, log, yoke, …; climbing_wall → bouldering_wall, rope_wall.
// A profile with no items means bodyweight only.
type EquipmentId = string;

interface Schedule {
  target_sessions_per_week: number;
  preferred_days?: Day[];
  session_minutes: number;            // typical available time
  last_session_date?: string;
  sessions_last_7d: number;
  sessions_last_28d: number;
}
```

## Current state

```ts
type MuscleGroup =
  | "chest" | "front_delts" | "side_delts" | "rear_delts" | "biceps" | "triceps"
  | "forearms" | "lats" | "upper_back" | "traps" | "lower_back" | "abs"
  | "obliques" | "glutes" | "quads" | "hamstrings" | "adductors" | "abductors"
  | "calves" | "neck";

interface MuscleRecovery {
  muscle: MuscleGroup;
  recovery_pct: number;               // 0–100, phone's model; heuristic, not physiology
  last_trained?: string;              // date
  hard_sets_7d: number;               // working sets, primary = 1, secondary = 0.5
}
// Cardio feeds recovery too: running/cycling/rowing add load to the legs (and back
// for rowing) in proportion to duration × intensity, so a long run shows up as
// reduced quad/calf recovery before leg day.

interface TrainingLoad {              // session-RPE method: load = minutes × RPE
  acute_7d: number;
  chronic_28d: number;                // weekly average over 28 days
  ratio: number;                      // acute / chronic; > 1.5 = spiking
  strength_share_pct: number;         // share of acute load from lifting
  estimated_pct: number;              // share where RPE was inferred from HR
}
// Imported workouts with no RPE get one inferred from average HR zone
// (Z1→3, Z2→4, Z3→6, Z4→8, Z5→9). The app also asks "How hard was that?"
// after an import, and the user's answer replaces the inferred value.

interface BodyMetrics {               // each field independently optional
  weight?: { latest: number; date: string; change_30d?: number };
  body_fat?: {                       // this week's estimate from every method (Mon–Sun)
    estimate: number; plus_minus: number; week: string; // week = its Monday
    readings: { method: "tape" | "calipers" | "scale" | "other"; date: string; measured: number; corrected?: number }[];
    scan?: { kind: "dexa" | "bod_pod" | "underwater"; value: number; date: string; days_ago: number; offsets: Record<string, number> };
    apart?: number;                  // tape and calipers more than 10 points apart
  };
  body_fat_pct?: { latest: number; date: string; source?: string }; // newest single reading: "caliper" (Jackson-Pollock 3 or 7), "tape" (US Navy), "healthkit", a scan kind, or as logged
  neck_cm?: { latest: number; date: string };        // tape measurements
  waist_cm?: { latest: number; date: string };
  hips_cm?: { latest: number; date: string };
  resting_hr?: { avg_7d: number; baseline_30d: number };
  hrv_ms?: { avg_7d: number; baseline_30d: number };
  sleep_hours?: { last_night?: number; avg_7d: number };
}
```

Body fat (`body_fat`): a scan (DEXA ±1, Bod Pod or underwater ±2) sets each method's offset, the
scan minus that method's reading within 2 weeks of it; each reading uses the latest scan before
it, and readings before the first scan use the first. Each week combines each method's latest
reading by 1/margin² (tape ±4, calipers ±3.5, a smart scale's 2-week average of 3+ readings ±5;
once corrected ±2.5, ±2, ±3.5, each with the scan's own margin added in quadrature). The week of
a scan is the scan.

## What they've done

Sets are compact strings so the context stays small and readable:

| Measure        | Format             | Example        |
|----------------|--------------------|----------------|
| `load_reps`    | `LOADxREPS[@RPE]`  | `100x5@8`      |
| `bodyweight`   | `REPS[@RPE]`, `+LOADxREPS[@RPE]`, `-LOADxREPS[@RPE]` | `8@8`, `+20x6@8`, `-30x8` |
| `reps`         | `REPS[@RPE]`       | `12@9`         |
| `time`         | `SECONDSs`         | `45s`          |
| `load_distance`| `LOADxDIST` (m)    | `70x40` (carry)|

`bodyweight` is for pull-ups, dips, push-ups and the like: `+` is added load (belt, vest),
`-` is assistance (band, machine). Its e1RM uses body weight plus added load, when the
body weight is known. Warm-ups are excluded.
Steady cardio does not use sets; it goes in a session's `cardio` blocks (below).

```ts
interface SessionSummary {
  id: string;
  date: string;
  name?: string;                      // "Push A"
  duration_min: number;
  kind: "strength" | "cardio" | "mixed";
  source: "app" | "healthkit" | "import"; // healthkit = Apple Health; import = import_history
  plan_id?: string;                   // set if started from an assistant plan
  session_rpe?: number;               // 1–10, user-rated
  active_kcal?: number;               // active calories: Apple Watch's when measured, else estimated (needs sex, age, height, weight)
  active_kcal_measured?: true;        // set when active_kcal was measured by a wearable
  notes?: string;                     // ≤ 280 chars
  cardio?: CardioBlock[];
  exercises: {
    exercise_id: string;
    name: string;
    measure: Measure;
    sets: string[];                   // ["100x5@8", "100x5@8.5", "100x4@9.5"]
    substituted_for?: string;         // exercise_id from the plan
  }[];
}

interface ExerciseStat {
  exercise_id: string;
  name: string;
  primary_muscles: MuscleGroup[];
  measure: SessionSummary["exercises"][number]["measure"];
  last_performed: string;
  exposures_90d: number;              // sessions containing it
  e1rm?: number;                      // load_reps only; current estimate
  e1rm_change_8w_pct?: number;        // +4.2 = up 4.2%
  last_top_set: string;               // "100x5@8"
  best_set_180d: string;
  stalled: boolean;                   // no e1RM gain across last 4 exposures
  user_rating?: "liked" | "disliked";
}

## Conditioning

```ts
type CardioModality =
  | "run" | "walk" | "hike" | "bike" | "row" | "swim" | "elliptical"
  | "stair" | "ski_erg" | "jump_rope" | "climb" | "other";

interface CardioBlock {
  modality: CardioModality;
  indoor?: boolean;
  duration_s: number;
  distance?: number;                  // units.distance, swim_distance, or m for row/ski
  pace?: string;                      // "8:45/mi", "2:05/500m", "1:55/100m"
  avg_hr?: number;
  max_hr?: number;
  zone_minutes?: [number, number, number, number, number]; // Z1–Z5
  elevation_gain_m?: number;
  avg_power_w?: number;               // bike, row, ski erg
  incline_pct?: number;               // treadmill walks, runs, hikes
  rpe?: number;
  intervals?: string;                 // "6x400m @ 1:42, 90s jog"
}

interface ConditioningStats {
  weekly: {                           // last 12 weeks
    week_start: string;
    minutes_by_modality: Partial<Record<CardioModality, number>>;
    distance_by_modality?: Partial<Record<CardioModality, number>>;
    zone_minutes: [number, number, number, number, number];
  }[];
  by_modality: {                      // modalities done in last 180 days
    modality: CardioModality;
    sessions_28d: number;
    minutes_28d: number;
    longest_28d?: { duration_s: number; distance?: number; date: string };
    typical_easy_pace?: string;       // median pace of Z1–Z2 sessions, 8 weeks
    bests_180d?: {                    // standard efforts, from splits where possible
      label: string;                  // "1 mi", "5 km", "2000 m row", "20 min power"
      time_s?: number;
      pace?: string;
      watts?: number;
      date: string;
    }[];
  }[];
  vo2max?: { latest: number; date: string; change_90d?: number }; // Apple cardio fitness
}
```

The assistant gets paces and zone time, not GPS tracks or HR streams. Those stay on the phone.

```ts
interface WeeklyVolume {
  week_start: string;                 // Monday date
  sessions: number;
  hard_sets: number;
  sets_by_muscle: Partial<Record<MuscleGroup, number>>;
}

interface LongTermStats {
  first_session_date?: string;
  total_sessions: number;
  monthly: {                          // last 24 months, cap 24
    month: string;                    // "2026-03"
    sessions: number;
    top_e1rm: Record<string, number>; // exercise_id → best e1RM, for ≤ 8 key lifts
  }[];
  all_time_prs: {                     // cap 15
    exercise_id: string;
    name: string;
    e1rm: number;
    set: string;
    date: string;
  }[];
  score?: {                           // the app's score (Progress tab), whole history
    about: string;                    // one line on what it means, for the assistant
    now: number;                      // starts at 1,000; 1,100 = 10% better than at the start
    best: number;
    best_date: string;
    rank: string;                     // "Yellow plate": White 1,100 … Chrome 2,000, kept once reached
    change_28d: number;
    last_workout_change?: number;
  };
  awards?: {
    earned: number;                   // every tier counts
    total: number;
    recent: { award: string; tier: string; metal: string; date: string }[]; // last 60 days, cap 10
    closest: { award: string; next: string; progress: string }[];          // cap 3
  };
}
```

**e1RM method (decided):** RPE-adjusted Epley, computed on the phone:
`e1rm = load × (1 + (reps + (10 − rpe)) / 30)`; with no RPE, assume `rpe = 9`.
Only sets with ≤ 12 reps count.

## Closing the loop with the assistant

```ts
interface ActiveProgram {
  id: string;
  name: string;                       // "12-week strength block"
  created_by: "assistant" | "user";
  started: string;
  week: number;
  total_weeks?: number;
  phase?: "accumulation" | "intensification" | "realization" | "deload";
  split: string;                      // "Upper/Lower, 4x/week"
  intent?: string;                    // the assistant's own summary when it built the program
  cardio_growth?: {                   // cardio blocks with progression auto, as they stand now
    template: string; session: string; modality: string;
    factor: number;                   // 1.21 = 21% more than planned (before a week's cardio_scale)
    minutes_now?: number; max_minutes?: number;
    distance_now?: number; max_distance?: number;
  }[];
}

interface PlanOutcome {
  plan_id: string;
  created_at: string;
  name: string;
  status: "pending" | "delivered" | "completed" | "partial" | "skipped" | "expired";
  session_id?: string;
  completion_pct?: number;            // planned working sets done
  substitutions?: number;
  feedback?: string;                  // "too long", "loved the superset"
}

interface CoachNote {
  date: string;
  text: string;                       // ≤ 280 chars
  tags?: ("energy" | "pain" | "motivation" | "schedule" | "nutrition" | "other")[];
}
```

`plan_outcomes` lets the assistant see whether its plans were finished, shortened, or
skipped, which is the feedback it needs to calibrate.

## Example (abridged)

```json
{
  "schema_version": "1.0",
  "snapshot_id": "01JF3Q8Z7K2M4N5P6R7S8T9V0W",
  "as_of": "2026-12-09T18:42:10-06:00",
  "timezone": "America/Chicago",
  "app_version": "0.1.0",
  "units": { "load": "lb", "body_weight": "lb", "distance": "mi", "swim_distance": "yd" },
  "sharing": { "body": true, "notes": true },
  "profile": { "age_years": 34, "sex": "male", "experience": "intermediate",
    "training_age_years": 3, "cardio_experience": "recreational",
    "heart_rate": { "max_bpm": 186, "max_source": "estimated", "resting_bpm": 58,
      "zone_model": "hrr", "zones": [122, 135, 148, 160, 173] } },
  "goals": { "primary": "strength", "secondary": ["hypertrophy"], "focus_muscles": ["rear_delts"] },
  "constraints": [
    { "kind": "injury", "description": "Left shoulder impingement; no overhead pressing",
      "muscles": ["front_delts"], "severity": "mild", "since": "2026-11-20" }
  ],
  "gyms": {
    "default_gym_id": "01JF2A0000HOMEGYM0000000000",
    "by_day": { "tue": "01JF2A0000WORKGYM0000000000", "thu": "01JF2A0000WORKGYM0000000000" },
    "gyms": [
      { "id": "01JF2A0000HOMEGYM0000000000", "name": "Home garage",
        "items": ["barbell", "squat_rack", "incline_bench", "adjustable_dumbbells", "pull_up_bar", "resistance_bands"],
        "weights": { "dumbbells": { "min": 5, "max": 52.5, "step": 2.5 }, "barbell": 45,
          "plates": [45, 45, 25, 10, 5, 2.5] },
        "updated_by": "user", "updated_at": "2026-10-02T19:00:00-05:00" },
      { "id": "01JF2A0000WORKGYM0000000000", "name": "Work gym",
        "items": ["barbell", "squat_rack", "incline_bench", "dumbbells", "cable_machine", "leg_press", "chest_press_machine", "leg_curl_machine", "leg_extension_machine", "row_machine", "pull_up_bar", "dip_station", "rower", "treadmill"],
        "weights": { "dumbbells": { "min": 5, "max": 100, "step": 5 },
          "machines": { "cable_machine": { "step": 5, "max": 100, "stacks": 2 } } },
        "notes": "Squat racks busy 5–6pm",
        "updated_by": "assistant", "updated_at": "2026-11-12T12:30:00-06:00" }
    ]
  },
  "schedule": { "target_sessions_per_week": 4, "session_minutes": 60,
    "last_session_date": "2026-12-08", "sessions_last_7d": 3, "sessions_last_28d": 13 },
  "recovery": [
    { "muscle": "quads", "recovery_pct": 45, "last_trained": "2026-12-08", "hard_sets_7d": 12 },
    { "muscle": "chest", "recovery_pct": 95, "last_trained": "2026-12-06", "hard_sets_7d": 10 }
  ],
  "recent_sessions": [
    { "id": "s_482", "date": "2026-12-09", "duration_min": 42,
      "kind": "cardio", "source": "healthkit", "session_rpe": 4,
      "cardio": [{ "modality": "run", "indoor": false, "duration_s": 2520,
        "distance": 4.8, "pace": "8:45/mi", "avg_hr": 142,
        "zone_minutes": [4, 30, 8, 0, 0], "elevation_gain_m": 35 }],
      "exercises": [] },
    { "id": "s_481", "date": "2026-12-08", "name": "Lower A", "duration_min": 58,
      "kind": "strength", "source": "app", "plan_id": "p_112", "session_rpe": 8,
      "exercises": [
        { "exercise_id": "barbell_back_squat", "name": "Barbell Back Squat",
          "measure": "load_reps", "sets": ["275x5@7.5", "275x5@8", "275x5@8.5"] },
        { "exercise_id": "romanian_deadlift", "name": "Romanian Deadlift",
          "measure": "load_reps", "sets": ["205x8@8", "205x8@8.5"] }
      ] }
  ],
  "exercise_stats": [
    { "exercise_id": "barbell_back_squat", "name": "Barbell Back Squat",
      "primary_muscles": ["quads", "glutes"], "measure": "load_reps",
      "last_performed": "2026-12-08", "exposures_90d": 22, "e1rm": 337,
      "e1rm_change_8w_pct": 3.1, "last_top_set": "275x5@8.5",
      "best_set_180d": "285x5@9", "stalled": false }
  ],
  "training_load": { "acute_7d": 1290, "chronic_28d": 1180, "ratio": 1.09,
    "strength_share_pct": 71, "estimated_pct": 0 },
  "conditioning": {
    "weekly": [{ "week_start": "2026-12-07", "minutes_by_modality": { "run": 42 },
      "distance_by_modality": { "run": 4.8 }, "zone_minutes": [4, 30, 8, 0, 0] }],
    "by_modality": [{ "modality": "run", "sessions_28d": 6, "minutes_28d": 245,
      "longest_28d": { "duration_s": 3900, "distance": 7.1, "date": "2026-11-29" },
      "typical_easy_pace": "9:05/mi",
      "bests_180d": [{ "label": "5 km", "time_s": 1490, "pace": "8:00/mi", "date": "2026-10-18" }] }],
    "vo2max": { "latest": 46.2, "date": "2026-12-09", "change_90d": 1.4 }
  },
  "volume_history": [
    { "week_start": "2026-12-07", "sessions": 2, "hard_sets": 34,
      "sets_by_muscle": { "quads": 12, "chest": 10, "lats": 8 } }
  ],
  "long_term": { "first_session_date": "2023-10-02", "total_sessions": 412,
    "monthly": [{ "month": "2026-11", "sessions": 15,
      "top_e1rm": { "barbell_back_squat": 332, "barbell_bench_press": 241 } }],
    "all_time_prs": [{ "exercise_id": "barbell_back_squat", "name": "Barbell Back Squat",
      "e1rm": 345, "set": "295x4@9", "date": "2025-06-14" }] },
  "program": { "id": "prog_7", "name": "Winter strength block", "created_by": "assistant",
    "started": "2026-11-16", "week": 4, "total_weeks": 8,
    "phase": "accumulation", "split": "Upper/Lower, 4x/week" },
  "plan_outcomes": [
    { "plan_id": "p_112", "created_at": "2026-12-07T20:10:00-06:00", "name": "Lower A",
      "status": "completed", "session_id": "s_481", "completion_pct": 92,
      "substitutions": 1, "feedback": "Leg press was taken, swapped for split squats" }
  ],
  "notes": [{ "date": "2026-12-08", "text": "Shoulder felt fine on incline DB", "tags": ["pain"] }]
}
```

## Server-side envelope

What the server stores. It never sees the plaintext fields above at rest.

```ts
interface StoredSnapshot {
  account_id: string;                 // opaque, random; not derived from anything
  snapshot_id: string;
  schema_version: string;
  as_of: string;                      // plaintext so staleness can be reported
  size_bytes: number;
  nonce: string;                      // base64
  ciphertext: string;                 // base64, AES-256-GCM over the JSON
}
```

The key is derived (HKDF-SHA256) from the secret in the user's connector URL. The
phone encrypts, and the server decrypts only inside an MCP request. Request URLs must
never be logged.

## Tool surface (reads)

`get_training_context({ sections?: SectionKey[] })` returns the whole snapshot, or
only the listed sections plus the always-included core (`as_of`, `units`, `profile`,
`goals`, `constraints`, `gyms`, `schedule`, `recovery`, `program`). If
`as_of` is older than 48 h, the response starts with a staleness note.

## Decided

- **Sex:** collected, optional. It helps the assistant program, and the snapshot omits it when the user leaves it blank.
- **e1RM:** RPE-adjusted Epley, as above.
- **Body metrics:** shared by default. Granting Apple Health access for a data type includes it in the snapshot, and the user can withhold `body` in settings (recorded in `sharing`). Onboarding says plainly that the connected assistant will see it.
- **Cardio:** in scope for v1. HealthKit workouts are imported, steady cardio is logged as blocks, and lifting and cardio share one training-load measure.

## Open decisions

- **Exercise-stats cap:** 60 exercises / 180 days is a guess, so measure real token counts.
- **Full-history sync:** an encrypted opt-in for users who want the assistant to answer deep-history questions.
- **HealthKit import scope:** import every Apple Watch workout, or only some types?
