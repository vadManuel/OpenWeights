# Plan Schema — v1 (draft)

What the assistant sends to create workouts and programs. It is the write-side
counterpart to the [training snapshot](./snapshot-schema.md). "The assistant" is
whichever MCP client the user connects. See [Model support](#model-support).

## Core rule: the assistant prescribes intent, the phone resolves numbers

The assistant decides **what** to do and **how hard**: exercises, sets, rep ranges, RPE,
rest, zones, intervals. The phone decides **the exact load** when the session starts,
from the e1RM it has *then*, rounded to the user's real equipment.

- A plan made from Monday's snapshot is still right on Thursday.
- The assistant never does plate math and never hands out a wrong weight.
- **Progressive overload is automatic.** "3×5 @ RPE 8" resolves to a heavier load as
  the e1RM rises, so most exercises need no explicit progression rule.

Load resolution is the inverse of the snapshot's e1RM formula, rounded down to the
nearest weight the session's gym can make (its `weights`):

```
load = e1rm / (1 + (reps + (10 − rpe)) / 30)
```

For a rep range, the phone uses the bottom of the range.

## Lifecycle

Two delivery paths. Both run the same server validation, and the assistant uses
whichever its client allows.

```
              ┌─ save_workout_plan / save_program (write) ─► encrypted outbox ─► phone pulls ─┐
assistant ────┤                                                                                ├─► phone re-validates
              └─ prepare_import (read-only) ─► import link ─► user taps link in chat ─────────┘        │
                    errors at either step → assistant fixes and resends                                ▼
                                                                         Plans inbox ─► user starts session
                                                                                            │ loads resolved,
                                                                                            ▼ recovery checked
                                                                    session logged ─► plan_outcomes in next snapshot
```

| | Outbox (write) | Import link (read-only) |
|---|---|---|
| Works on | clients that allow write tools (e.g. Claude) | every MCP client, including read-only ones |
| Delivery | automatic; push notification "Your plan is ready" | user taps the link in the chat |
| Server stores plan | encrypted, until picked up (≤ 30 days) | never |

A new plan with `supersedes` replaces pending or delivered plans that have not been started.

### Import link format

```
https://<app-domain>/import#v1.<base64url(deflate(JSON))>
```

- **The plan travels in the URL fragment.** Browsers never send the part after `#` to a
  server, so the plan goes from the chat to the phone without touching the server.
- **The link is a Universal Link,** so it opens the app directly. Without the app
  installed, the page explains how to get it, and the plan still stays in the fragment.
- **Size:** compressed sessions are typically 1–3 KB, and a 12-week program 3–8 KB.
  Over 16 KB, `prepare_import` returns an error asking for a shorter plan, or for
  `save_program` if the client allows write tools.
- **Links are untrusted input.** Anyone can craft one, so the phone re-validates and
  the user reviews every plan before it is scheduled. A link never changes anything by itself.

## Workout plan

```ts
interface WorkoutPlan {
  schema_version: "1.0";
  based_on_snapshot_id: string;       // required; staleness is checked against this
  program_id?: string;                // set if these sessions belong to a program
  supersedes?: string[];              // plan_ids this replaces
  rationale: string;                  // ≤ 600 chars, shown to the user
  sessions: SessionPlan[];            // 1–7
  new_exercises?: NewExercise[];      // custom exercises the plan introduces
}

interface SessionPlan {
  ref: string;                        // unique within the plan: "A", "B", …
  name: string;                       // ≤ 24 chars: "Upper A: Heavy Press" (#19)
  date?: string;                      // suggested date; user can move it
  gym_id?: string;                    // default: gyms.by_day for the date, else default_gym_id
  estimated_minutes: number;
  intent?: string;                    // ≤ 280 chars, coach note shown at start
  encouragement: string;              // required, ≤ 140 chars: words of support shown as the workout starts (#20)
  warmup?: "auto" | "none";          // reserved: the app adds no warm-up itself; plan phase: warmup blocks
  blocks: Block[];                    // 1–16, in order; warm-up/cool-down blocks set phase
}
```

**Encouragement (#20).** Every workout gets a line of support, shown full screen as it
starts. Its job is feeling, not instructions: loads, paces, times, warm-ups and cautions go
in `intent`. It draws on what matters to the user (their goals in their own words, their
history, people and events they've mentioned), one idea in about 60–100 characters, varied
in kind (belief, a callback, the long game, light humour, gratitude), wordplay welcome.
Lines written for later weeks say only what will still be true on the day. Never a generic
slogan or guilt. The server warns (doesn't refuse) when a line looks like an instruction: a
number with a unit ("40 lb", "20 min", "3 x 10"), a pain score, RPE, or a warm-up; reps
and sets are fine. It must be new: the server refuses a line that matches one in the
snapshot's `recent_encouragement` (the last lines the phone received) or in a plan still
waiting to sync, ignoring case and punctuation, or that only changes the ending of one
(same first five words). Programs carry them per week (`weeks[].encouragement`, one per
workout in rotation order); templates don't.

```ts
```

### Blocks

One flat shape for every block. `type` decides which fields apply, and the
server checks the combination. Earlier drafts used a union of four block types,
nested inside warm-up, main, and cool-down lists. Inlined into JSON Schema, that
made the tool definitions about 3.5× larger (≈ 45k → 13k tokens across all tools).

```ts
interface Block {
  type: "straight" | "superset" | "circuit" | "cardio";
  phase?: "warmup" | "main" | "cooldown"; // default main; warmup/cooldown are optional rounds:
                                          // run first/last, skippable in one tap, left out of completion
                                          // their loaded moves take a fixed load (progression fixed), not rpe
  // straight: exactly 1 exercise, all sets, then move on
  // superset: 2–4 exercises, alternated set by set
  // circuit:  1–10 exercises, each with one SetGroup of count 1
  exercises?: Prescription[];
  rest_between_s?: number;            // superset: between exercises in a round
  format?: "rounds" | "amrap" | "emom"; // circuit (required)
  rounds?: number;                    // circuit rounds (required for rounds)
  time_cap_s?: number;                // circuit amrap/emom (required for these)
  rest_between_rounds_s?: number;
  modality?: CardioModality;          // cardio (required)
  indoor?: boolean;                   // cardio
  segments?: Segment[];               // cardio (required)
  resistance?: number;                // cardio: machine level (elliptical, indoor bike, stair; 0–100)
                                      // or damper (row, ski_erg; 1–10) for the whole block; the app
                                      // pre-fills it. Rejected on other modalities.
}
```

### Exercise prescription

```ts
interface Prescription {
  exercise_id: string;                // catalog id, or "custom:<slug>"
  name: string;                       // for readability; the phone trusts the id
  sets: SetGroup[];                   // in order, e.g. top set then back-offs
  rest_s?: number;                    // between sets; default from exercise type
  alternates?: string[];              // pre-approved swaps, best first (≤ 3)
  tempo?: string;                     // "3-1-1-0" (ecc-pause-con-pause)
  per_side?: boolean;                 // unilateral: reps are per side
  progression?: "auto" | "double" | "fixed"; // default auto (see below)
  cue?: string;                       // ≤ 140 chars: "Elbows 45°, pause on chest"
}

interface SetGroup {
  count: number;                      // 1–10
  kind?: "working" | "top" | "backoff" | "amrap" | "drop";
  reps?: number | [number, number];   // 5, or range [8, 12]
  time_s?: number;                    // holds, carries for time
  distance_m?: number;                // carries, sled
  intensity: Intensity;
}

// Flat object, not a union: set exactly one of rpe / pct_e1rm / pct_of_top / load.
// `bodyweight` and `assisted` are modifiers that combine with rpe.
// The server enforces the rules and says exactly what to fix.
interface Intensity {
  rpe?: number;                       // 5–10, preferred
  pct_e1rm?: number;                  // 0.5–1.0
  pct_of_top?: number;                // backoffs: 0.85 = 85% of today's top set
  load?: number;                      // fixed, in snapshot units.load
  bodyweight?: boolean;               // no external load; rpe optional
  assisted?: boolean;                 // phone picks assistance; rpe required
}
```

**Progression**

| Value | Behavior |
|---|---|
| `auto` | RPE/% targets resolve from the current e1RM. This is right for nearly everything. |
| `double` | Give a rep range and a starting `load` (or `rpe` to find it). The phone keeps last time's weight until every set reaches the top of the range, then goes up one step on the gym's equipment. Within a program, only sessions since its start count. Useful for dumbbells and machines with big jumps. |
| `fixed` | Use `load` exactly. For warm-up and cool-down blocks, rehab, tests, technique work, and fixed implements. |

**No history:** if the user has never done the exercise, the phone runs calibration.
It starts light, ramps up, and stops at the prescribed RPE. That set seeds the e1RM.
The assistant does nothing special.

### Cardio prescription

```ts
// A cardio block is a Block with type "cardio", modality, and segments.

// One flat segment type, no recursion. A `repeat` segment holds plain segments
// in `segments`; its own duration/distance/target are ignored.
interface Segment {
  kind: "warmup" | "steady" | "work" | "recover" | "cooldown" | "repeat";
  duration_s?: number;                // one of duration_s / distance required (except repeat)
  distance?: number;                  // units.distance; m for row/ski; swim_distance for swim
  target?: CardioTarget;
  incline_pct?: number;               // treadmill incline, −5 to 40 (not a target: set beside one)
  times?: number;                     // repeat only: 2–30
  segments?: PlainSegment[];          // repeat only: the segments to repeat
}
type PlainSegment = Omit<Segment, "times" | "segments">;

// Flat object: set exactly one target field.
interface CardioTarget {
  zone?: 1 | 2 | 3 | 4 | 5;
  zone_range?: [number, number];
  pace?: string;                      // "8:00/mi", "1:55/500m"
  power_w?: number;
  rpe?: number;
}
```

**Growing cardio.** A cardio block can set `progression: "auto"` with a ceiling
(`max_minutes` and/or `max_distance`). In a program, after each session the user
finished and called easy or about right, the phone grows its main part about 10%
(longer steady and work pieces, one more interval round; warm-up and cool-down pieces
stay). Hard keeps it; hard twice in a row backs off 5%. The phone keeps where each
block stands in the program (`cardio_progress`). A week's `cardio_scale` multiplies on
top, for easier weeks. Default `fixed`: as planned.

The phone shows segment prompts live, with zone and pace alerts. The Apple Watch
handles this later.

### New exercises

```ts
interface NewExercise {
  id: string;                         // "custom:landmine_press_half_kneeling"
  name: string;
  pattern: PatternId;                 // catalog/vocab.json (string in the tool schema, checked by the server)
  measure: Measure;                   // load_reps | bodyweight | reps | time | load_distance
  primary_muscles: MuscleGroup[];
  secondary_muscles?: MuscleGroup[];
  equipment: EquipmentId[];           // all required
  equipment_alternatives?: EquipmentId[][]; // other complete sets that also work
  instructions: string;               // ≤ 600 chars, numbered steps
}
```

The assistant should call `search_exercises` first and add an exercise only when nothing in the
catalog fits. The phone puts new exercises in the user's library marked "added by assistant",
where they can be edited or merged into a catalog exercise.

## Program

A multi-week block. The assistant writes **session templates plus a week-by-week
modifier table**. The phone generates each week's sessions from those, so a
12-week program stays small and the phone can adapt it.

```ts
interface ProgramPlan {
  schema_version: "1.0";
  based_on_snapshot_id: string;
  replaces_program_id?: string;
  name: string;                       // ≤ 32 chars: "Winter strength block"
  intent: string;                     // ≤ 600 chars: goal, split, how it progresses
  start_date: string;                 // weeks run Mon–Sun: week 1 = start_date to that Sunday
  split: string;                      // "Upper/Lower, 4x/week"
  days?: ("mon" | "tue" | "wed" | "thu" | "fri" | "sat" | "sun")[];
  templates: SessionPlan[];           // refs "A", "B", …; no date or encouragement
  rotation: string[];                 // weekly order: ["A", "B", "C", "D"]
  weeks: {                            // 1–16 entries
    week: number;
    phase: "accumulation" | "intensification" | "realization" | "deload" | "test";
    rpe_offset?: number;              // added to every RPE target: −2 to +1
    volume_scale?: number;            // multiplies set counts: 0.4 to 1.3 (min 1 set)
    cardio_scale?: number;            // multiplies cardio: 0.4 to 1.5 (main pieces longer, more interval rounds)
    note?: string;
    encouragement: string[];          // required: one new line per workout, in rotation order
  }[];
  new_exercises?: NewExercise[];
}
```

The assistant can still send a one-off plan with `program_id` to override a
specific upcoming session, for example "swap Thursday for a lighter session, I slept badly."

## Gyms

The user keeps a list of places they train (home, local gym, office gym, hotel,
bodyweight only), each with its equipment. Every session runs against one gym, and
both plan validation and `search_exercises` only allow what that gym has.
The [snapshot schema](./snapshot-schema.md) defines the `Gym` type.

**Which gym a session uses:** the plan's `gym_id`, else a trip gym whose
`temporary_from`–`temporary_until` covers the date, else `gyms.by_day` for that
weekday, else `default_gym_id`. The user can always switch at the start of the session.

**Equipment names:** the tools map common names to catalog ids ("adjustable bench" →
`incline_bench`, "cables" → `cable_machine`) using the `aliases` in `vocab.json`.

### Managing gyms in the app

- **Start from a preset** ([`catalog/gym-presets.json`](../catalog/gym-presets.json)):
  commercial gym, home rack, dumbbells only, bodyweight only, hotel, park, and
  others. Its items and typical weights are copied into the new gym, which keeps no
  link to the preset. Then edit the checklist, which is grouped by category and built from `vocab.json`.
- **Optional weight details:** dumbbell range or list, kettlebells, bar and plates,
  machine stack step. The more detail, the more exact the resolved loads.
- **Day defaults and travel gyms:** set a gym for certain weekdays, or mark one as
  temporary so it archives itself after the trip.

### Managing gyms through the assistant

```ts
// Create (no id) or update (id). For updates, prefer add_items/remove_items
// over replacing `items`, so a small change can't silently drop equipment.
interface GymChange {
  id?: string;                        // existing gym id; omit to create
  preset?: string;                    // create only: copy a preset's items and weights,
                                      // then apply the fields below
  name?: string;                      // required when creating
  items?: EquipmentId[];              // full replacement
  add_items?: EquipmentId[];
  remove_items?: EquipmentId[];
  weights?: AvailableWeights;         // merged field by field; weights.machines merged
                                      // machine by machine (snapshot-schema.md)
  notes?: string;
  temporary_from?: string;            // trip start; the gym is the default from..until
  temporary_until?: string;
  make_default?: boolean;
  set_days?: Day[];                   // make this the by_day gym for these days
  archive?: boolean;
}
```

- **Conversation:** "I just bought a pull-up bar" becomes `save_gym({ id: home, add_items: ["pull_up_bar"] })`.
  "I'm at a hotel this week: dumbbells to 50 and a treadmill" creates a temporary hotel gym.
- **Machines:** name each machine (`chest_press_machine`, `leg_curl_machine`, …), never the
  legacy catch-all `machines`. A machine's own numbers go in `weights.machines` under its id:
  "my lat pulldown is a kg stack in 5s with a 2.5 add-on" becomes
  `weights: { machines: { lat_pulldown: { unit: "kg", step: 5, addons: [2.5] } } }`; an uneven
  stack lists every pin in `values`; plate-loaded machines set `plates: true`. The assistant
  asks rather than assumes, and still never prescribes weights.
- **Photos:** assistants that can see images can identify equipment from a photo of
  the gym. The server instructions say to read the list back and get the user's OK before saving.
- **Applied right away, easy to undo:** the phone applies assistant changes when it
  picks them up and shows "Assistant updated Home garage: + pull-up bar" with
  **Undo**. Gym edits are low-risk, so they don't need an approval step.
- **Server overlay:** until the phone picks up a `save_gym` change and uploads a new
  snapshot, the server applies the pending change on top of the stored snapshot for
  `get_training_context`, `search_exercises`, and plan validation. So "I'm at a hotel
  with dumbbells to 50, plan me something" works in a single conversation.
- **Read-only clients:** `prepare_import` takes gym changes and a plan together, so one
  link can carry both. New gyms in a payload use `id: "new:<slug>"`, the plan can
  reference that id, and the phone assigns a real id on import and rewrites the references.

### Switching gyms at the start of a session

The plan says Home, but the user is at the hotel. **Switch gym** at session start
re-resolves every exercise against the new gym, with no assistant needed:

1. **Keep** the exercise if the new gym can do it.
2. Otherwise use the **first `alternates` entry** that fits.
3. Otherwise use the **best catalog match**: same pattern, overlapping primary muscles,
   compatible measure, staples first.
4. If nothing fits, **drop** the block and flag it.

Targets (sets, reps, RPE) carry over unchanged. Loads are resolved against the new gym's `weights`.

## Validation

The server validates against the catalog and the decrypted snapshot, then returns
**errors** (plan rejected) or **warnings** (plan accepted). Messages say exactly which
field is wrong and what would fix it ("`sets[0].intensity`: set exactly one of rpe,
pct_e1rm, pct_of_top, load; got rpe and load"), so any model can correct and resend.

| Check | Result |
|---|---|
| Unknown `exercise_id` (not catalog, not user custom, not in `new_exercises`) | error |
| A `new_exercises` entry named like a catalog exercise or alias (plurals and brackets ignored) | error, naming the catalog id |
| A `new_exercises` id whose slug matches a catalog id (name differs) | warning |
| A session with `leg_swing` but not `lateral_leg_swing`, or the other way round | warning |
| Exercise or muscle hits an active `constraint` (`avoid_exercise`, or `injury` with severity `severe`) | error |
| Required equipment missing from the session's gym (checking `equipment`, then each `equipment_alternatives` set, with `satisfies` applied) | error, unless an alternate exercise fits |
| Numbers out of range (RPE, reps, set count, offsets) | error |
| `amrap` / `emom` without `time_cap_s`, segment with neither duration nor distance | error |
| `Intensity` / `CardioTarget` with zero or several of its exclusive fields set | error |
| `based_on_snapshot_id` is not the latest snapshot | warning, with what changed since |
| `estimated_minutes` > 125% of `schedule.session_minutes` | warning |
| Hard sets for a muscle with `recovery_pct` < 40 on the first session | warning |
| `injury` constraint of severity `mild`/`moderate` touched | warning |
| `rationale` or `intent` over length | truncated, warning |

Size limit: 64 KB per call.

## Tools

| Tool | Annotation | Input | Returns |
|---|---|---|---|
| `get_training_context` | read-only | `{ sections? }` | snapshot (see snapshot schema) |
| `search_exercises` | read-only | `{ query?, gym_id?, muscles?, pattern?, measure?, limit? }` | `[{ id, name, pattern, measure, primary_muscles, secondary_muscles, equipment, equipment_alternatives, staple }]`, staples ranked first; only exercises the gym can do (default gym if omitted; `gym_id: "any"` disables the filter) |
| `get_exercise` | read-only | `{ id }` | full entry with instructions and media URL |
| `prepare_import` | read-only | `{ gyms?: GymChange[], plan?: WorkoutPlan, program?: ProgramPlan }` | `{ import_url, summary, warnings[] }` or `{ errors[] }` |
| `list_plans` | read-only | `{ status? }` | recent plans and their status, to avoid duplicates |
| `save_workout_plan` | write | `WorkoutPlan` | `{ plan_id, status: "queued", warnings[] }` or `{ errors[] }` |
| `save_program` | write | `ProgramPlan` | `{ program_id, status: "queued", warnings[] }` or `{ errors[] }` |
| `cancel_plan` | write | `{ plan_id }` | ok if not yet started |
| `save_gym` | write | `GymChange` | `{ gym_id, gym, warnings[] }` or `{ errors[] }` |

Tools that read and change workouts, profile, constraints, notes, body metrics and
program responses are under [Managing workouts, profile and more](#managing-workouts-profile-and-more).

`prepare_import` truly has no side effects: it validates and encodes, and stores nothing.
Its `summary` is a short readable version of the payload for the assistant to show
next to the link. Server instructions tell the assistant to prefer the save tools when
they are available and to fall back to `prepare_import` otherwise.

The catalog is static public data, so it is stored and searched on the server in
plaintext. Users' custom exercises come from `custom_exercises` in their encrypted
snapshot, and `search_exercises` merges them into its results.

## Model support

Any MCP client can connect. The design keeps **a floor that's the same for every model**
and **a ceiling set by the model**.

- **Floor (deterministic, every model):** schema validation, constraint enforcement,
  equipment checks, load resolution, recovery checks. A weak model can produce a
  boring plan, never an unsafe or broken one.
- **Ceiling (the model decides):** the full schema stays available. Periodization,
  back-off sets, intervals, supersets and rationale are all optional fields, so capable
  models use them and weaker ones leave them out. No feature is removed to suit the
  weakest client.

Rules that keep it that way:

1. **Flatten the shapes, keep the features.** Flat objects with "exactly one of" rules
   (`Intensity`, `CardioTarget`) and no recursive types. That's equally easy for strong
   models and safer for weak ones.
2. **Code does math and safety; the model does coaching.** Code never picks exercises
   or designs sessions to make up for a weak model.
3. **Instructions state domain rules, not scripts.** Server instructions say what
   matters (respect constraints, check recovery, prefer catalog exercises, explain the
   reasoning) and leave the judgment to the model.
4. **Claude is the benchmark.** A fixed set of test scenarios (shoulder injury, hotel
   gym, deload week, half-marathon build, returning after 3 weeks off, 30-minute time
   cap) is tuned against Claude. Other clients must produce valid, safe plans, and
   don't need to match Claude's quality.
5. **Honest positioning:** "Works with any MCP-compatible assistant. Best with Claude."

Client support changes often. Check each client's current MCP rules (write tools,
plan tiers, mobile) before release.

## Example

```json
{
  "schema_version": "1.0",
  "based_on_snapshot_id": "01JF3Q8Z7K2M4N5P6R7S8T9V0W",
  "program_id": "prog_7",
  "rationale": "Quads are still recovering from Monday's squats and yesterday's run, so this is an upper day. Chest is fresh, so it leads with heavy incline pressing, which your shoulder tolerated last week, instead of overhead work. A short zone 2 row finishes the session without loading the legs.",
  "sessions": [
    {
      "ref": "A",
      "name": "Upper A: Heavy Press",
      "date": "2026-12-10",
      "estimated_minutes": 60,
      "intent": "Week 4 of accumulation. Top set should feel like 2 reps left.",
      "encouragement": "Your incline press is up 10 lb in a month. Trust the work and own that top set.",
      "warmup": "auto",
      "blocks": [
        { "type": "straight", "exercises": [{
            "exercise_id": "incline_dumbbell_press", "name": "Incline Dumbbell Press",
            "sets": [
              { "count": 1, "kind": "top", "reps": 6, "intensity": { "rpe": 8 } },
              { "count": 3, "kind": "backoff", "reps": 8, "intensity": { "pct_of_top": 0.88 } }
            ],
            "rest_s": 150, "alternates": ["barbell_bench_press"],
            "progression": "double", "cue": "Elbows ~45°, stop if shoulder pinches" }] },
        { "type": "superset", "exercises": [
            { "exercise_id": "chest_supported_row", "name": "Chest-Supported Row",
              "sets": [{ "count": 3, "reps": [8, 10], "intensity": { "rpe": 8 } }],
              "rest_s": 90, "alternates": ["one_arm_dumbbell_row"] },
            { "exercise_id": "rear_delt_fly", "name": "Rear Delt Fly",
              "sets": [{ "count": 3, "reps": [12, 15], "intensity": { "rpe": 9 } }],
              "rest_s": 60 }
          ] },
        { "type": "straight", "exercises": [{
            "exercise_id": "pull_up", "name": "Pull-Up",
            "sets": [{ "count": 3, "reps": [5, 8], "intensity": { "bodyweight": true, "rpe": 8 } }],
            "rest_s": 120 }] },
        { "type": "cardio", "phase": "cooldown", "modality": "row", "indoor": true, "segments": [
            { "kind": "steady", "duration_s": 900, "target": { "zone": 2 } }
          ] }
      ]
    }
  ]
}
```

## Open decisions

- **Gym auto-select by location:** pick the gym from where the user is (geofence)?
  If added, location stays on the phone and is never in the snapshot.
- **Plan inbox UX:** do queued plans need the user to accept them, or do they appear on the calendar directly?
- **Recovery overrides:** when a planned muscle is still under 40% recovered at start time, should the phone offer alternates, cut sets, or just warn?
- **Watch:** live cardio segments on Apple Watch, v1 or later?


## History import (`import_history`)

Past workouts from another app's export (Fitbod, Strong, Hevy…) or an OpenWeights export.
The assistant reads the file, maps exercise names with `search_exercises`, and sends the
sessions in batches of at most 30 sessions and 1,500 sets. The phone saves each session once:
`external_id` is checked, so repeating an import adds nothing. To correct an earlier import
(a wrong exercise or cardio type, a missing set), send the fixed sessions again with
`replace: true`: each replaces the imported session with the same `external_id`, sets and
cardio included. Sessions logged in the app are never replaced. An OpenWeights export's
`history` field is already in this shape.

```ts
interface HistoryImport {
  source: string;                     // "fitbod", "strong", "hevy", "openweights", …
  sessions: HistorySession[];         // 1–30, oldest first
  new_exercises?: NewExercise[];      // only for names nothing in the catalog matches
  replace?: boolean;                  // corrections: replace imported sessions by external_id
}

interface HistorySession {
  external_id: string;                // stable: "fitbod:2026-12-09T23:40:59Z"
  started_at: string;                 // ISO 8601 with offset; only a date → local noon
  ended_at?: string;
  name?: string;
  notes?: string;
  session_rpe?: number;
  exercises?: { exercise_id: string; sets: HistorySet[] }[];
  cardio?: { modality: CardioModality; indoor?: boolean; duration_s: number; distance_m?: number;
             avg_hr?: number; max_hr?: number; avg_power_w?: number; incline_pct?: number;
             resistance?: number;   // level (elliptical, indoor bike, stair) or damper 1–10 (row, ski_erg)
             climbs?: Climb[];      // climb only, at most 60
             rpe?: number }[];
}

interface Climb {
  kind: "boulder" | "rope";
  grade: string;                      // 1–16 chars: "V4", "6B+", "V2–V4", "5.10c", "5.10+", "6b+", "Blue"
  scale: "v" | "font" | "vrange" | "yds" | "ydspm" | "french" | "colors";
  rank?: number;                      // colors: place in the gym's circuit, 1 = easiest
  tries: number;                      // ≥ 1
  sent: number;                       // 0…tries
}

interface HistorySet {
  reps?: number;
  load_kg?: number;   // barbell: bar + plates; dumbbells/kettlebells: ONE implement
                      // (Fitbod's Weight is per dumbbell; ignore its multiplier);
                      // machine: the stack; bodyweight: added (+) or assisted (−)
  time_s?: number;
  distance_m?: number;
  rpe?: number;
  warmup?: boolean;   // kept out of strength estimates
}
```

Sessions arrive with `source: "import"`.

## Managing workouts, profile and more

The assistant can manage what the app holds, not just plan. Every change is one outbox
item the phone applies the next time the app opens. Nothing on the server changes the
phone's data directly.

### Full history (phone → server)

After each sync, if its history changed, the phone uploads all of it as one encrypted
document: `PUT /api/history` with `{ as_of, envelope }`, sealed with kind `"history_doc"`
and record id `"history"` (≤ 1.9 MB). The server checks that it decrypts and has the shape
below, then replaces the stored copy. Unknown keys are kept, so the phone can add fields.

```ts
interface HistoryDoc {
  schema_version: "1.0";
  as_of: string;                       // ISO 8601 with offset; must match the request's as_of
  workouts: WorkoutRecord[];           // every live session, oldest first
  recently_deleted: DeletedWorkout[];  // trash, last 30 days, newest first
}
interface WorkoutRecord {
  session_id: string;                  // phone ULID, stable
  external_id?: string;                // imports: "fitbod:…"; logged from chat: "assistant:…"
  source: string;                      // "app" | "import" | "assistant"
  started_at: string; ended_at?: string; local_date: string;   // YYYY-MM-DD
  name?: string; gym_id?: string; plan_id?: string; session_rpe?: number;
  notes?: string;                      // omitted when the user doesn't share notes
  paused_s?: number;
  active_kcal?: number;                // 1.2: Apple Watch's measured active calories, else the estimate
  active_kcal_measured?: true;         // 1.2: set when active_kcal was measured
  exercises: { exercise_id: string; substituted_for?: string;
               sets: { reps?: number; load_kg?: number; time_s?: number; distance_m?: number;
                       rpe?: number; warmup?: boolean }[] }[];
  cardio: { modality: string; indoor?: boolean; duration_s: number; distance_m?: number;
            avg_hr?: number; max_hr?: number; avg_power_w?: number; incline_pct?: number;
            resistance?: number; climbs?: Climb[]; rpe?: number }[];
}
interface DeletedWorkout {
  trash_id: string;
  reason: "deleted" | "edited";        // edited: the version before an edit
  deleted_at: string; deleted_by: "user" | "assistant";
  workout: WorkoutRecord;
}
```

The read tools replay pending outbox items over the stored copy, in order, so a chat sees
its own deletes, edits, restores and logged workouts before the phone syncs (rows carry
`pending`). Each replay step skips what the document already shows, so an item the phone
has applied but not yet acked doesn't apply twice. Restoring an edited version is the one
step that can't tell; the phone should upload the history **after** acking.

### Tools

| Tool | Annotation | Input | Outbox kind |
|---|---|---|---|
| `list_workouts` | read-only | `{ from?, to?, exercise_id?, query?, include_deleted?, limit? (30, ≤ 100), cursor? }` | none. Returns rows: `session_id`, `date`, `name`, `gym`, `minutes`, `exercises` (names), `sets`, `cardio`, `source`, `deleted?`, `pending?`, newest first, and `next_cursor` |
| `get_workout` | read-only | `{ session_id }` | none. Returns the workout in full (`load_kg` and `load` in the user's units) and its `trash` entries |
| `log_workout` | write | one `HistorySession` without `external_id` | `history`, with `source: "assistant"` and `external_id: "assistant:<ulid>"` |
| `update_workout` | destructive | `{ session_id, changes: WorkoutChanges }` | `workout_update` |
| `delete_workouts` | destructive | `{ session_ids }` (≤ 50) | `workout_delete` |
| `restore_workouts` | destructive | `{ session_ids }` (≤ 50) | `workout_restore` |
| `update_profile` | destructive | `SettingsChange` (no `sharing`) | `settings` |
| `save_constraint` | destructive | `{ id?, remove?, kind?, description?, muscles?, exercise_ids?, severity?, since?, until? }` | `constraint` |
| `save_note` | destructive | `{ id?, remove?, date?, text?, tags? }` | `note` |
| `log_body_metrics` | write | `{ metrics: { type, date, value }[] }` (≤ 60) | `body_metrics` |
| `respond_to_program` | write | `{ program_id, action: "accept" \| "decline" }` | `program_response` |

Validation, with nothing saved on errors:

- Session ids must be live workouts (in Recently deleted, for restore).
- Exercise ids, including `substituted_for`, must be in the catalog or the user's custom
  exercises. Gym ids must be the user's gyms, counting gyms saved from chat.
- Constraint muscles must be muscle group ids, and `until` can't be before `since`.
- Body metrics must be in range and not in the future.
- `program_id` must be the snapshot's `program` (or an entry of `programs` /
  `pending_programs`), or a program saved from chat.
- `update_workout` can't edit notes the user doesn't share.
- Updating or removing a constraint or note needs its `id`, so the snapshot's
  `constraints[]` and `notes[]` should carry ids.

Pending constraints count for planning at once, like pending gym changes, so a new injury
limits the very next `save_workout_plan`. Pending profile, goals and schedule changes do
too. A units change waits for the phone, because every load in the snapshot is in the old
units until it syncs. A workout logged from chat is listed under its `assistant:` id until
the phone has it. Deleting it before then removes the outbox item instead. Sharing (what
the assistant may see) can only be changed in the app.

### Payloads (decrypted by the phone)

| kind | payload |
|---|---|
| `workout_delete` | `{ session_ids: string[] }` → each moves to Recently deleted (reason "deleted", by "assistant") |
| `workout_update` | `{ session_id, changes: WorkoutChanges }` → the old version goes to Recently deleted (reason "edited"); the session keeps its id |
| `workout_restore` | `{ session_ids: string[] }` → restores the newest trash entry for each id (an "edited" one swaps back, putting the current version in the trash) |
| `settings` | `SettingsChange`, merged field by field |
| `constraint` | `{ constraint: Constraint }` (create/replace by id) or `{ remove_id }` |
| `note` | `{ note: { id, date, text, tags? } }` or `{ remove_id }` |
| `body_metrics` | `{ metrics: { type: "weight_kg" \| "body_fat_pct" \| "resting_hr" \| "hrv_ms" \| "sleep_hours" \| "vo2max" \| "neck_cm" \| "waist_cm" \| "hips_cm" \| "chest_mm" \| "abdomen_mm" \| "thigh_mm" \| "triceps_mm" \| "suprailiac_mm", date, value }[] }` |
| `program_response` | `{ program_id, action: "accept" \| "decline" }` |
| `history` | `{ import_id, created_at, history: HistoryImport }`: a logged workout has `source: "assistant"` |

```ts
interface WorkoutChanges {            // only the fields given change; lists replace whole
  started_at?: string; ended_at?: string; name?: string; gym_id?: string;
  session_rpe?: number; notes?: string;
  exercises?: WorkoutRecord["exercises"];   // substituted_for optional; loads in kg
  cardio?: WorkoutRecord["cardio"];
}
interface SettingsChange {
  units?: { load?: "kg" | "lb"; body_weight?: "kg" | "lb"; distance?: "km" | "mi"; swim_distance?: "m" | "yd" };
  profile?: { experience?: "beginner" | "intermediate" | "advanced"; birth_year?: number; sex?: "female" | "male";
              height_cm?: number; training_age_years?: number; cardio_experience?: "none" | "recreational" | "trained" };
  goals?: { primary?: Goal; secondary?: Goal[]; focus_muscles?: MuscleGroup[]; notes?: string };
  schedule?: { target_sessions_per_week?: number; preferred_days?: Day[]; session_minutes?: number };
}
interface Constraint {
  id: string;                          // the server makes a ULID when creating
  kind: "injury" | "avoid_exercise" | "avoid_movement" | "preference";
  description: string; muscles?: MuscleGroup[]; exercise_ids?: string[];
  severity?: "mild" | "moderate" | "severe"; since?: string; until?: string;
}
```

Updating a constraint or note sends the whole record: the fields given, over the current
ones.
