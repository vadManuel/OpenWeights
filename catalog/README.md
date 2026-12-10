# Exercise catalog

The shared exercise library. The iOS app bundles it, the MCP server searches it, and
every plan refers to exercises by its IDs.

| File | What it is |
|---|---|
| `vocab.json` | Single source of truth for muscle groups, equipment (with `satisfies` relations), movement patterns, measures, categories, cardio modalities |
| `exercises.json` | **Generated.** The published catalog (906 exercises, 129 staples) |
| `curation.json` | Hand edits on top of the source: canonical IDs, names, aliases, staples, field overrides, exclusions, deprecations |
| `additions.json` | Exercises written for this project that the source lacks (Bulgarian split squat, kettlebell swing, side plank, and 25 common in Fitbod exports such as hanging knee raise, dumbbell thruster and curtsy lunge, with Fitbod's names as aliases) |
| `gym-presets.json` | Templates for new gyms (commercial, home rack, dumbbells only, hotel, park, bodyweight, …), with typical weights in lb and kg. The build validates them against `vocab.json` |
| `scripts/fetch_source.sh` | Downloads the pinned source snapshot into `catalog/.source/` (gitignored) |
| `scripts/build_catalog.py` | Maps the source into our vocabulary, applies curation and additions, validates, and writes `exercises.json` |

## Rebuild

```sh
catalog/scripts/fetch_source.sh
python3 catalog/scripts/build_catalog.py catalog/.source/exercises.json
```

The build fails on: unknown vocabulary values, duplicate or malformed IDs, curation that
points at missing source entries, or **a previously published ID disappearing**.

## Rules

- **IDs are permanent.** Plans, logs and snapshots reference them. To retire one, add
  `{ "id", "replaced_by" }` to `curation.deprecated`, and the app and server will
  resolve it to the replacement.
- **Staples rank first in search.** They are the ~130 exercises most people actually
  program. Mark new ones in `curation.json` (`"staple": true`).
- **Fix mistakes in curation, not in `exercises.json`.** Use `override` for any field,
  e.g. `{ "primary_muscles": [...], "equipment_alternatives": [[...]] }`.
- **Equipment:** `equipment` is every item needed. `equipment_alternatives` lists
  other complete sets that also work (goblet squat: kettlebell, or dumbbell). An item
  counts as owned if the user has it or has something that `satisfies` it.

## How source fields are mapped

The source has one "shoulders" muscle, coarse equipment, and no movement patterns. The
build fills these in from exercise names (see `build_catalog.py`):

- **Muscles:** shoulders become front/side/rear delts based on the movement; oblique work
  gets obliques as primary; overhead pressing adds side delts.
- **Equipment:** inferred from the name (bench/incline, pull-up bar, dip station, rack for
  barbell squats and presses, smith machine, leg press, sled, …).
- **Pattern:** a rule list, checked in order (squat, hinge, horizontal/vertical push and pull, …).
- **Measure:** `load_reps`, `bodyweight` (±load), `reps`, `time`, or `load_distance`.

Staples were reviewed by hand. The long tail is rule-based: good enough for search,
and corrected through `curation.json` as problems show up.

## Source and license

Base data: [free-exercise-db](https://github.com/yuhonas/free-exercise-db) by yuhonas,
public domain ([Unlicense](https://github.com/yuhonas/free-exercise-db/blob/main/LICENSE.md)),
pinned to commit `1932bd8`. Image URLs point at that commit. Bundling or self-hosting the
images is still to be decided. `additions.json` content is original to this project.
