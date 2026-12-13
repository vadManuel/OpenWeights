#!/usr/bin/env python3
"""Build catalog/exercises.json from free-exercise-db plus our curation layer.

Usage:
    python3 catalog/scripts/build_catalog.py <path/to/free-exercise-db/exercises.json>

Inputs (all in catalog/):
    vocab.json      shared vocabulary (muscles, equipment, patterns, measures)
    curation.json   renames, aliases, staples, overrides, exclusions for source entries
    holds.json      exercises that can also be logged as a timed hold (hold: true)
    additions.json  exercises we wrote ourselves (not in the source)

Output:
    exercises.json  the published catalog. IDs in it are permanent: the build fails if
                    a previously published ID would disappear (deprecate it instead).

Stdlib only, Python 3.9+.
"""
import json
import re
import sys
from pathlib import Path

CATALOG = Path(__file__).resolve().parent.parent
SOURCE_NAME = "free-exercise-db"
SOURCE_COMMIT = "1932bd844ae839ec2d9bcdc95be43f49636ee0d4"
IMAGE_BASE = f"https://raw.githubusercontent.com/yuhonas/free-exercise-db/{SOURCE_COMMIT}/exercises/"

MUSCLE_MAP = {
    "abdominals": "abs", "abductors": "abductors", "adductors": "adductors",
    "biceps": "biceps", "calves": "calves", "chest": "chest", "forearms": "forearms",
    "glutes": "glutes", "hamstrings": "hamstrings", "lats": "lats",
    "lower back": "lower_back", "middle back": "upper_back", "neck": "neck",
    "quadriceps": "quads", "traps": "traps", "triceps": "triceps",
    # "shoulders" is split into front/side/rear delts by delts()
}

EQUIPMENT_MAP = {
    "barbell": ["barbell"], "dumbbell": ["dumbbells"], "cable": ["cable_machine"],
    "kettlebells": ["kettlebells"], "bands": ["resistance_bands"],
    "medicine ball": ["medicine_ball"], "exercise ball": ["stability_ball"],
    "foam roll": ["foam_roller"], "e-z curl bar": ["ez_bar"], "machine": ["machines"],
    "body only": [], "other": [], None: [],
}

CATEGORY_MAP = {
    "strength": "strength", "powerlifting": "strength", "olympic weightlifting": "olympic",
    "strongman": "strongman", "plyometrics": "plyometric", "cardio": "conditioning",
    "stretching": "mobility",
}

# Equipment that doesn't add external load: exercises using only these are bodyweight/reps.
NO_LOAD_EQUIPMENT = {
    "pull_up_bar", "dip_station", "bench", "incline_bench", "rings", "suspension_trainer",
    "plyo_box", "stability_ball", "foam_roller", "ab_wheel", "resistance_bands",
}


def has(pattern, text):
    return re.search(pattern, text) is not None


def slugify(text):
    return re.sub(r"_+", "_", re.sub(r"[^a-z0-9]+", "_", text.lower())).strip("_")


def classify_pattern(n, category, primary, mechanic, force):
    """First matching rule wins. n is the lowercased name."""
    if category == "stretching":
        return "mobility"
    if has(r"throw|slam|medicine ball (?!.*crunch)", n) and not has(r"pullover", n):
        return "throw"
    if category == "plyometrics":
        if has(r"mountain climber|sledgehammer", n):
            return "conditioning"
        return "jump"
    if category == "olympic weightlifting" or (has(r"\b(clean|snatch|jerk)\b", n) and not has(r"clean.?grip|clean deadlift", n)):
        return "olympic"
    if "neck" in primary or has(r"\bneck resistance", n):
        return "neck"
    if has(r"wrist|finger curl|plate pinch|hand squeeze|one handed hang|dead hang", n):
        return "grip"
    if has(r"farmer|yoke|carry|sled (drag|push)|prowler|\bdrag\b|overhead backward walk", n) and not has(r"curl", n):
        return "carry"
    if has(r"shrug", n):
        return "shrug"
    if has(r"calf|calves", n):
        return "calf_raise"
    if has(r"leg extension", n):
        return "knee_extension"
    if has(r"leg curl|hamstring curl|glute.?ham|nordic|hamstring slide|manual hamstring", n):
        return "knee_flexion"
    if has(r"abductor|abduction|monster walk|clam|lateral band walk", n):
        return "hip_abduction"
    if has(r"adductor|adduction|copenhagen", n):
        return "hip_adduction"
    if has(r"kickback", n) and "glutes" in primary:
        return "glute_isolation"
    if has(r"crunch|sit-?up|leg raise|knee.?(/hip )?raise|jackknife|v-up|\bpike\b|tuck|pull-?in|toe touch|flutter", n):
        return "core_flexion"
    if has(r"plank|rollout|ab roller|pallof|dead bug|bird dog|fallout|hollow|stir the pot|l-sit|wall sit|superman", n):
        return "core_stability"
    if has(r"twist|chop|russian|side bend|windmill|landmine 180|oblique", n):
        return "core_rotation"
    if has(r"burpee|jumping jack|battling rope|battle rope|shadow boxing|rope jumping|skating|bear crawl", n):
        return "conditioning"
    if has(r"lunge|split squat|step.?up|pistol|single-leg (high box )?squat|one leg barbell squat|single-leg leg press", n):
        return "lunge"
    if has(r"squat|leg press|hack", n):
        return "squat"
    if has(r"deadlift|\brdl\b|good morning|hip thrust|glute bridge|hip raise|swing|pull through|hyperextension|back extension|rack pull", n):
        return "hinge"
    if mechanic == "isolation" and "triceps" in primary:
        return "elbow_extension"
    if has(r"pushdown|skull ?crusher|tricep(s)? extension|kickback", n):
        return "elbow_extension"
    if mechanic == "isolation" and "biceps" in primary:
        return "elbow_flexion"
    if has(r"curl", n) and not has(r"leg curl|wrist", n):
        return "elbow_flexion"
    if has(r"(fly|flye|butterfly|crossover|pec deck|pullover)", n) and not has(r"reverse|rear|back fl", n):
        return "fly"
    if has(r"lateral|front raise|front .*raise|rear delt (?!row)|reverse (\w+ )?fl|back fl|face pull|pull apart|external rotation|internal rotation|upright|scaption|cuban|iron cross|deltoid raise|shoulder raise|\braise", n):
        return "shoulder_isolation"
    if has(r"pull[- ]?ups?\b|\bchin|pulldown|muscle up|rope climb|rocky pull", n):
        return "vertical_pull"
    if has(r"\brow|bench pull|rear delt row", n):
        return "horizontal_pull"
    if "shoulders" in primary and has(r"\bpress\b", n) and not has(r"bench|chest|floor|push-?up", n):
        return "vertical_push"
    if has(r"military|overhead|shoulder press|arnold|push press|handstand|jammer|bradford|thruster|see-?saw press|seated press|\bpress\b.*kettlebell|kettlebell.*\bpress\b|z press", n) and "chest" not in primary:
        return "vertical_push"
    if has(r"bench press|chest press|push-?up|\bdips?\b|floor press|svend|\bpress\b", n):
        return "horizontal_push"
    # Fallbacks by primary muscle
    p = primary[0] if primary else ""
    return {
        "chest": "horizontal_push", "shoulders": "vertical_push" if force == "push" else "shoulder_isolation",
        "lats": "vertical_pull", "middle back": "horizontal_pull", "quadriceps": "squat",
        "hamstrings": "hinge", "glutes": "hinge", "lower back": "hinge", "abdominals": "core_flexion",
        "biceps": "elbow_flexion", "triceps": "elbow_extension", "calves": "calf_raise",
        "traps": "shrug", "forearms": "grip",
    }.get(p, "other")


def delts(n, force, pattern):
    """Split the source's single 'shoulders' muscle into front/side/rear (primary role)."""
    if has(r"rear|reverse (\w+ )?fl|face pull|pull apart|back fl|external rotation|cuban|sled reverse", n):
        return ["rear_delts"]
    if has(r"lateral|upright|deltoid raise|iron cross|side wrist|crucifix", n):
        return ["side_delts"]
    if pattern in ("horizontal_pull", "vertical_pull") or (force == "pull" and pattern != "olympic"):
        return ["rear_delts"]
    return ["front_delts"]


def map_muscles(src, n, pattern):
    force = src.get("force")
    primary, secondary = [], []
    for m in src["primaryMuscles"]:
        primary += delts(n, force, pattern) if m == "shoulders" else [MUSCLE_MAP[m]]
    for m in src["secondaryMuscles"]:
        if m == "shoulders":
            pulling = pattern in ("horizontal_pull", "vertical_pull") or force == "pull"
            secondary.append("rear_delts" if pulling else "front_delts")
        else:
            secondary.append(MUSCLE_MAP[m])
    # Overhead pressing loads side delts meaningfully as well.
    if pattern == "vertical_push" and "front_delts" in primary:
        secondary.append("side_delts")
    # Oblique-specific work: obliques primary, abs secondary.
    if has(r"oblique|side bend|twist|chop|windmill|side plank", n) and "abs" in primary:
        primary = ["obliques"] + [m for m in primary if m != "abs"]
        secondary.append("abs")
    primary = list(dict.fromkeys(primary))
    secondary = [m for m in dict.fromkeys(secondary) if m not in primary]
    return primary, secondary


# Which machine a source "machine" exercise needs, by name; first match wins. Anything
# unmatched (leverage deadlift, leverage shrug) keeps the old "machines" item.
MACHINE_RULES = [
    (r"reverse hyper", "ghd"),
    (r"glute ham", "ghd"),
    (r"hyperextension", "back_extension_bench"),
    (r"chair squat|lunge sprint", "smith_machine"),
    (r"hack squat|machine squat", "hack_squat_machine"),
    (r"leg extension", "leg_extension_machine"),
    (r"leg curl", "leg_curl_machine"),
    (r"abduct", "hip_abductor_machine"),
    (r"adduct", "hip_adductor_machine"),
    (r"calf", "calf_raise_machine"),
    (r"butterfly|machine fly|pec deck", "pec_deck_machine"),
    (r"chest press|bench press", "chest_press_machine"),
    (r"shoulder press|shoulder \(military\) press|military", "shoulder_press_machine"),
    (r"t-bar", "t_bar_row_machine"),
    (r"\brow\b", "row_machine"),
    (r"pull-?up|\bchin", "assisted_pull_up_machine"),
    (r"dip machine", "seated_dip_machine"),
    (r"bicep|preacher", "biceps_curl_machine"),
    (r"tricep", "triceps_extension_machine"),
    (r"ab crunch", "ab_crunch_machine"),
]
MACHINE_IDS = {item for _, item in MACHINE_RULES} - {"smith_machine"}
STRONGMAN_RULES = [
    (r"atlas", "atlas_stones"), (r"\bkeg\b", "keg"), (r"log lift", "log"), (r"yoke", "yoke"),
    (r"conan", "conans_wheel"), (r"circus bell", "circus_bell"), (r"rickshaw", "rickshaw"),
    (r"car deadlift", "car_deadlift_frame"), (r"tire", "tire"), (r"sledgehammer", "sledgehammer"),
]
SPECIALTY_RULES = [
    (r"chains", "chains"), (r"axle", "axle_bar"), (r"rope climb", "climbing_rope"), (r"heavy bag", "heavy_bag"),
    (r"balance board", "balance_board"), (r"head harness", "neck_harness"),
]


def map_equipment(src, n, pattern):
    eq = list(EQUIPMENT_MAP[src.get("equipment")])

    def add(*items):
        for i in items:
            if i not in eq:
                eq.append(i)

    def drop(*items):
        for i in items:
            if i in eq:
                eq.remove(i)

    if has(r"smith", n):
        drop("machines", "barbell"); add("smith_machine")
    if has(r"leg press", n):
        drop("machines"); add("leg_press")
    if has(r"pulldown", n) and "cable_machine" in eq:
        drop("cable_machine"); add("lat_pulldown")
    if has(r"trap bar", n):
        drop("barbell"); add("trap_bar")
    if has(r"landmine", n):
        add("barbell", "landmine")
    if has(r"suspended", n) or has(r"with straps", n):
        add("suspension_trainer")
    if has(r"pull[- ]?ups?\b|\bchin|muscle up|hanging|scapular pull|one handed hang|rocky pull", n) and not has(r"crunch|press to chin", n):
        add("pull_up_bar")
    if has(r"ring dip", n):
        add("rings")
    elif has(r"bench dip", n):
        add("bench")
    elif has(r"\bdips?\b|parallel bar", n) and not has(r"jerk dip|dip machine|dip squat", n):
        add("dip_station")
    if has(r"inverted row", n) and "suspension_trainer" not in eq:
        add("barbell", "squat_rack")
    if has(r"\bsled\b|prowler", n):
        add("sled")
    for pat, item in STRONGMAN_RULES:
        if has(pat, n):
            add(item)
    if has(r"box jump|box skip|box shuffle|depth jump|\bbox\b", n) and not eq:
        add("plyo_box")
    if has(r"\bplate", n):
        add("weight_plates")
    if has(r"rope jumping", n):
        add("jump_rope")
    if has(r"battling rope", n):
        add("battle_ropes")
    if has(r"ab roller", n):
        add("ab_wheel")
    for pat, item in SPECIALTY_RULES:
        if has(pat, n):
            add(item)
    if has(r"with bands|band ", n):
        add("resistance_bands")
    if has(r"hyperextension", n) and not has(r"no hyperextension bench|\bball\b", n):
        add("machines")
    if has(r"no hyperextension bench", n):
        add("bench")
    # "machines" from the source names no machine: say which one, from the name.
    if "machines" in eq:
        for pat, item in MACHINE_RULES:
            if has(pat, n):
                drop("machines")
                if item == "smith_machine":
                    drop("barbell")
                add(item)
                break
    # Benches. Machines and cables don't need a separate bench.
    if not ({"machines", "smith_machine", "leg_press", "back_extension_bench", "ghd"} | MACHINE_IDS) & set(eq):
        if has(r"incline", n) and not has(r"push-?up", n):
            add("incline_bench")
        elif has(r"\bbench\b|decline|preacher|flat bench", n) and not has(r"to a bench|bench sprint", n):
            add("bench")
    # A barbell lift that starts from shoulders/back or a bench press needs a rack.
    if "barbell" in eq and (
        (pattern in ("squat", "lunge") and not has(r"hack|jump|step.?up", n))
        or (pattern == "horizontal_push" and has(r"bench press", n))
        or (pattern == "vertical_push" and has(r"military|shoulder press|behind the neck|push press", n))
    ):
        add("squat_rack")
    return eq


def map_measure(category, pattern, n, equipment, mechanic, force):
    if category == "stretching":
        return "time"
    if pattern == "carry":
        return "load_distance"
    if has(r"plank|hold|hollow|wall sit|l-sit|one handed hang|dead hang|isometric", n) or (force == "static" and pattern in ("core_stability", "grip")):
        return "time"
    if pattern == "conditioning":
        return "reps" if has(r"burpee", n) else "time"
    if pattern in ("jump", "throw"):
        return "reps"
    if set(equipment) <= NO_LOAD_EQUIPMENT and not has(r"weighted", n):
        if mechanic == "compound" and pattern in ("vertical_pull", "horizontal_pull", "horizontal_push", "vertical_push", "squat", "lunge", "hinge"):
            return "bodyweight"
        return "reps"
    if has(r"weighted (pull|chin|dip)", n):
        return "bodyweight"
    return "load_reps"


def is_unilateral(n, pattern):
    return has(r"one-?arm|one arm|single-?arm|single-?leg|one-?leg|one leg|alternat|unilateral", n) or pattern == "lunge"


def check_vocab(entry, vocab):
    muscles = {m["id"] for m in vocab["muscle_groups"]}
    equipment = {e["id"] for e in vocab["equipment"]}
    patterns = {p["id"] for p in vocab["patterns"]}
    measures = {m["id"] for m in vocab["measures"]}
    errs = []
    for m in entry["primary_muscles"] + entry["secondary_muscles"]:
        if m not in muscles:
            errs.append(f"muscle {m}")
    for e in entry["equipment"] + [i for alt in entry["equipment_alternatives"] for i in alt]:
        if e not in equipment:
            errs.append(f"equipment {e}")
    if entry["pattern"] not in patterns:
        errs.append(f"pattern {entry['pattern']}")
    if entry["measure"] not in measures:
        errs.append(f"measure {entry['measure']}")
    if entry["category"] not in vocab["categories"]:
        errs.append(f"category {entry['category']}")
    if not entry["primary_muscles"]:
        errs.append("no primary muscles")
    if errs:
        raise SystemExit(f"vocab error in {entry['id']}: {', '.join(errs)}")


def check_equipment_aliases(vocab):
    ids = {e["id"] for e in vocab["equipment"]}
    seen = {}
    for e in vocab["equipment"]:
        for a in e.get("aliases", []):
            if a in ids or a in seen:
                raise SystemExit(f"equipment alias {a} clashes ({e['id']} / {seen.get(a, a)})")
            seen[a] = e["id"]


def check_gym_presets(presets, vocab):
    equipment = {e["id"] for e in vocab["equipment"]}
    ids = set()
    for p in presets["presets"]:
        if p["id"] in ids:
            raise SystemExit(f"duplicate gym preset {p['id']}")
        ids.add(p["id"])
        bad = [i for i in p["items"] if i not in equipment]
        if bad:
            raise SystemExit(f"gym preset {p['id']}: unknown equipment {bad}")
        for unit, w in p.get("default_weights", {}).items():
            if unit not in ("lb", "kg"):
                raise SystemExit(f"gym preset {p['id']}: bad unit {unit}")


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    source = json.loads(Path(sys.argv[1]).read_text())
    vocab = json.loads((CATALOG / "vocab.json").read_text())
    curation = json.loads((CATALOG / "curation.json").read_text())
    additions = json.loads((CATALOG / "additions.json").read_text())
    check_gym_presets(json.loads((CATALOG / "gym-presets.json").read_text()), vocab)
    check_equipment_aliases(vocab)
    out_path = CATALOG / "exercises.json"
    previous = json.loads(out_path.read_text()) if out_path.exists() else None

    by_source = {c["source_id"]: c for c in curation["entries"]}
    excluded = {x["source_id"]: x for x in curation["exclude"]}
    source_ids = {s["id"] for s in source}
    for sid in list(by_source) + list(excluded):
        if sid not in source_ids:
            raise SystemExit(f"curation references unknown source_id {sid}")

    exercises, seen = [], {}
    for src in source:
        sid = src["id"]
        if sid in excluded:
            continue
        cur = by_source.get(sid, {})
        name = cur.get("name", src["name"])
        n = src["name"].lower()
        category_src = src["category"]
        pattern = classify_pattern(n, category_src, src["primaryMuscles"], src.get("mechanic"), src.get("force"))
        primary, secondary = map_muscles(src, n, pattern)
        equipment = map_equipment(src, n, pattern)
        entry = {
            "id": cur.get("id", slugify(sid)),
            "name": name,
            "aliases": cur.get("aliases", []),
            "staple": cur.get("staple", False),
            "category": CATEGORY_MAP[category_src],
            "pattern": pattern,
            "measure": map_measure(category_src, pattern, n, equipment, src.get("mechanic"), src.get("force")),
            "mechanic": src.get("mechanic"),
            "level": src["level"],
            "unilateral": is_unilateral(n, pattern),
            "primary_muscles": primary,
            "secondary_muscles": secondary,
            "equipment": equipment,
            "equipment_alternatives": [],
            "instructions": src["instructions"],
            "images": [IMAGE_BASE + p for p in src["images"]],
            "source": {"name": SOURCE_NAME, "id": sid},
        }
        entry.update(cur.get("override", {}))
        exercises.append(entry)

    for add in additions["exercises"]:
        entry = {"aliases": [], "staple": False, "equipment_alternatives": [], "images": [], "source": {"name": "openweights"}}
        entry.update(add)
        exercises.append(entry)

    # Exercises that can also be logged as a timed hold, set by set (holds.json, reviewed by hand).
    holds = json.loads((CATALOG / "holds.json").read_text())["ids"]
    by_id = {e["id"]: e for e in exercises}
    for hid in holds:
        if hid not in by_id:
            raise SystemExit(f"holds.json references unknown id {hid}")
        if by_id[hid]["measure"] in ("time", "load_time", "load_distance"):
            raise SystemExit(f"holds.json: {hid} is already timed or a distance")
        by_id[hid]["hold"] = True

    for e in exercises:
        check_vocab(e, vocab)
        if e["id"] in seen:
            raise SystemExit(f"duplicate id {e['id']} ({seen[e['id']]} / {e['name']})")
        seen[e["id"]] = e["name"]
        if not re.fullmatch(r"[a-z0-9]+(_[a-z0-9]+)*", e["id"]):
            raise SystemExit(f"bad id {e['id']}")

    # Published IDs are permanent.
    deprecated = {d["id"]: d for d in curation.get("deprecated", [])}
    if previous:
        for old in previous["exercises"]:
            if old["id"] not in seen and old["id"] not in deprecated:
                raise SystemExit(f"published id {old['id']} disappeared; add it to curation.deprecated")
    for d in deprecated.values():
        if d["replaced_by"] not in seen:
            raise SystemExit(f"deprecated {d['id']} points to unknown {d['replaced_by']}")

    exercises.sort(key=lambda e: (not e["staple"], e["name"].lower()))
    catalog = {
        "version": (previous["version"] + 1) if previous and previous["exercises"] != exercises else (previous or {}).get("version", 1),
        "vocab_version": vocab["version"],
        "source": {"name": SOURCE_NAME, "commit": SOURCE_COMMIT, "license": "Unlicense"},
        "count": len(exercises),
        "exercises": exercises,
        "deprecated": list(deprecated.values()),
    }
    out_path.write_text(json.dumps(catalog, indent=1, ensure_ascii=False) + "\n")

    # The iOS app bundles copies (SwiftPM can't bundle symlinks). Keep them identical;
    # OpenWeightsKit's tests fail if they drift.
    ios = CATALOG.parent / "ios" / "OpenWeightsKit" / "Sources" / "OpenWeightsKit" / "CatalogData"
    if ios.is_dir():
        for name in ("exercises.json", "vocab.json", "gym-presets.json"):
            (ios / name).write_bytes((CATALOG / name).read_bytes())

    # Report
    from collections import Counter
    print(f"{len(exercises)} exercises ({sum(e['staple'] for e in exercises)} staples, "
          f"{len(additions['exercises'])} additions, {len(excluded)} excluded) -> {out_path.relative_to(CATALOG.parent)}")
    print("patterns:", dict(Counter(e["pattern"] for e in exercises).most_common()))
    print("measures:", dict(Counter(e["measure"] for e in exercises).most_common()))
    print("holds:", sum(1 for e in exercises if e.get("hold")))


if __name__ == "__main__":
    main()
