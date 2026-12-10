/**
 * Writes a cross-language test vector: a token and an envelope sealed by the
 * server's crypto, which the Swift tests must open. Re-run only if the scheme changes.
 *
 *   npx tsx scripts/make-crypto-vector.ts
 */
import { writeFileSync } from "node:fs";
import { generateToken, openAccount, seal } from "../src/crypto";

const token = generateToken();
const account = (await openAccount(token))!;
const plaintext = { hello: "from typescript", n: 42, nested: { units: "lb" } };
const envelope = await seal(account, "snapshot", "vector-1", plaintext);
const out = { token, account_id_hex: account.accountId, kind: "snapshot", record_id: "vector-1", plaintext, envelope };
writeFileSync(
  new URL("../../ios/OpenWeightsKit/Tests/OpenWeightsKitTests/Fixtures/ts-vector.json", import.meta.url),
  JSON.stringify(out, null, 2) + "\n",
);
console.log("wrote ts-vector.json for account", account.accountId);
