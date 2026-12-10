/**
 * Writes an import-link fixture made by the server's real encoder, for the iOS tests.
 *   npx tsx scripts/make-import-vector.ts
 */
import { writeFileSync } from "node:fs";
import { encodeImport } from "../src/importlink";

const payload = {
  v: 1,
  created_at: "2026-12-10T18:00:00.000Z",
  based_on_snapshot_id: "SNAP",
  gyms: [{ id: "new:hotel", name: "Hotel", preset: "hotel_gym", temporary_until: "2026-12-14" }],
  plan: {
    based_on_snapshot_id: "SNAP",
    rationale: "Hotel upper day.",
    sessions: [
      {
        ref: "A", name: "Hotel Upper", date: "2026-12-11", gym_id: "new:hotel", estimated_minutes: 45,
        blocks: [{ type: "straight", exercises: [{ exercise_id: "dumbbell_bench_press", name: "DB Bench", sets: [{ count: 3, reps: [8, 12], intensity: { rpe: 8 } }] }] }],
      },
    ],
  },
};
const fragment = await encodeImport(payload);
writeFileSync(
  new URL("../../ios/OpenWeightsKit/Tests/OpenWeightsKitTests/Fixtures/import-vector.json", import.meta.url),
  JSON.stringify({ url: `https://openweights.example/import#${fragment}`, payload }, null, 2) + "\n",
);
console.log("fragment chars:", fragment.length);
