import { describe, expect, it } from "vitest";
import { canDo, getExercise, ownedEquipment, searchExercises } from "../src/catalog";

describe("equipment", () => {
  it("follows satisfies relations", () => {
    const owned = ownedEquipment(["adjustable_dumbbells", "incline_bench", "cable_machine"]);
    expect(owned.has("dumbbells")).toBe(true);
    expect(owned.has("bench")).toBe(true);
    expect(owned.has("lat_pulldown")).toBe(true);
    expect(owned.has("barbell")).toBe(false);
  });

  it("accepts any complete alternative set", () => {
    const goblet = getExercise("goblet_squat")!;
    expect(canDo(goblet, ownedEquipment(["dumbbells"]))).toBe(true);
    expect(canDo(goblet, ownedEquipment(["resistance_bands"]))).toBe(false);
  });
});

describe("search", () => {
  it("finds exercises by alias", () => {
    expect(searchExercises({ query: "rdl" })[0]!.id).toBe("romanian_deadlift");
    expect(searchExercises({ query: "ohp" })[0]!.id).toBe("barbell_overhead_press");
  });

  it("filters to what the gym can do", () => {
    const bodyweight = searchExercises({ owned: ownedEquipment([]), limit: 50 });
    expect(bodyweight.length).toBeGreaterThan(10);
    expect(bodyweight.every((e) => e.equipment.length === 0 || e.equipment_alternatives.some((a) => a.length === 0))).toBe(true);
    const chest = searchExercises({ muscles: ["chest"], owned: ownedEquipment(["adjustable_dumbbells", "incline_bench"]) });
    expect(chest.map((e) => e.id)).toContain("dumbbell_bench_press");
    expect(chest.map((e) => e.id)).not.toContain("barbell_bench_press");
  });

  it("lists a catalog exercise ahead of a custom copy of it", () => {
    const copy = (id: string, name: string) => ({
      ...getExercise("tibialis_raise")!, id, name, aliases: [], staple: false, custom: true,
    });
    const custom = [copy("custom:tibialis_raise", "Tibialis Raise"), copy("custom:tib_thing", "Tib Raises")];
    const ids = searchExercises({ query: "tibialis raise" }, custom).map((e) => e.id);
    expect(ids[0]).toBe("tibialis_raise");
    expect(ids.indexOf("custom:tibialis_raise")).toBeGreaterThan(0);
    // A custom exercise with no catalog namesake still gets its boost.
    const own = [{ ...copy("custom:my_tib_drill", "My Tib Drill") }];
    expect(searchExercises({ query: "my tib drill" }, own)[0]!.id).toBe("custom:my_tib_drill");
  });

  it("ranks staples first", () => {
    const rows = searchExercises({ pattern: "vertical_pull", limit: 5 });
    expect(rows.every((e) => e.staple)).toBe(true);
  });
});
