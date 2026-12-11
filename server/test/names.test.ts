import { describe, expect, it } from "vitest";
import { plainExerciseName } from "../src/validate";

describe("plainExerciseName", () => {
  it("drops numbering in front of a name", () => {
    expect(plainExerciseName("1a. Dumbbell Shoulder Press, palms in")).toBe("Dumbbell Shoulder Press, palms in");
    expect(plainExerciseName("A1: Bench Press")).toBe("Bench Press");
    expect(plainExerciseName("B2) Cable Row")).toBe("Cable Row");
    expect(plainExerciseName("A1 - Pull-up")).toBe("Pull-up");
    expect(plainExerciseName("A1 Bench Press")).toBe("Bench Press");
    expect(plainExerciseName("3. Plank")).toBe("Plank");
  });
  it("leaves real names alone", () => {
    for (const n of ["T-Bar Row", "21s Curl", "3/4 Sit-up", "Bench Press", "V-Up", "Z Press", "90/90 Hip Switch"]) {
      expect(plainExerciseName(n)).toBe(n);
    }
  });
});
