import { describe, expect, it } from "vitest";
import { EQUIPMENT, EQUIPMENT_CHOICES, EQUIPMENT_COVERAGE, MACHINE_IDS, canDo, getExercise, normalizeEquipment, ownedEquipment, searchExercises } from "../src/catalog";

describe("equipment", () => {
  it("follows satisfies relations", () => {
    const owned = ownedEquipment(["adjustable_dumbbells", "incline_bench", "cable_machine"]);
    expect(owned.has("dumbbells")).toBe(true);
    expect(owned.has("bench")).toBe(true);
    expect(owned.has("lat_pulldown")).toBe(true);
    expect(owned.has("barbell")).toBe(false);
  });

  it("splits the climbing wall, keeping climbing_wall as a legacy id that counts as both", () => {
    expect(EQUIPMENT_CHOICES).toEqual(expect.arrayContaining(["bouldering_wall", "rope_wall"]));
    expect(EQUIPMENT_CHOICES).not.toContain("climbing_wall");
    expect(EQUIPMENT).toContain("climbing_wall");
    expect(EQUIPMENT_COVERAGE).not.toMatch(/climbing_wall/);
    const legacy = ownedEquipment(["climbing_wall"]);
    expect(legacy.has("bouldering_wall") && legacy.has("rope_wall")).toBe(true);
    expect(ownedEquipment(["bouldering_wall"]).has("rope_wall")).toBe(false);
    expect(normalizeEquipment("climbing gym")).toBe("climbing_wall");
    expect(normalizeEquipment("Bouldering")).toBe("bouldering_wall");
    expect(normalizeEquipment("top rope")).toBe("rope_wall");
  });

  it("names machines, specialty gear and strongman implements one by one, keeping the old catch-alls as legacy ids", () => {
    for (const legacy of ["machines", "specialty", "strongman_implements"]) {
      expect(EQUIPMENT).toContain(legacy);
      expect(EQUIPMENT_CHOICES).not.toContain(legacy);
      expect(EQUIPMENT_COVERAGE).not.toMatch(new RegExp(`\\b${legacy} covers`));
    }
    expect(EQUIPMENT_CHOICES).toEqual(expect.arrayContaining(["chest_press_machine", "leg_curl_machine", "ghd", "yoke", "heavy_bag"]));
    for (const id of MACHINE_IDS) expect(EQUIPMENT_CHOICES).toContain(id);
    const old = ownedEquipment(["machines"]);
    expect(old.has("chest_press_machine") && old.has("back_extension_bench") && old.has("ghd")).toBe(true);
    expect(old.has("cable_machine")).toBe(false);
    expect(ownedEquipment(["strongman_implements"]).has("atlas_stones")).toBe(true);
    expect(ownedEquipment(["specialty"]).has("heavy_bag")).toBe(true);
    // Exercises name the machine, and the old item still does them.
    const press = getExercise("machine_chest_press")!;
    expect(canDo(press, ownedEquipment(["chest_press_machine"]))).toBe(true);
    expect(canDo(press, old)).toBe(true);
    expect(canDo(press, ownedEquipment(["leg_curl_machine"]))).toBe(false);
    expect(normalizeEquipment("chest press")).toBe("chest_press_machine");
    expect(normalizeEquipment("Pec deck")).toBe("pec_deck_machine");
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
