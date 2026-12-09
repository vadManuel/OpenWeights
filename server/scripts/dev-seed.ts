/**
 * Plays the phone for local testing: makes a token (or reuses one), encrypts the
 * example snapshot from docs/snapshot-schema.md, uploads it, and prints the
 * connector URL to paste into an MCP client.
 *
 *   npx tsx scripts/dev-seed.ts [baseUrl] [token]
 */
import { readFileSync } from "node:fs";
import { generateToken, openAccount, seal } from "../src/crypto";

const base = process.argv[2] ?? "http://localhost:8787";
const token = process.argv[3] ?? generateToken();
const md = readFileSync(new URL("../../docs/snapshot-schema.md", import.meta.url), "utf8");
const snapshot = JSON.parse(md.match(/```json\n([\s\S]*?)```/)![1]!);
snapshot.as_of = new Date().toISOString().replace("Z", "+00:00");

const account = (await openAccount(token))!;
const envelope = await seal(account, "snapshot", snapshot.snapshot_id, snapshot);
const res = await fetch(`${base}/api/snapshot`, {
  method: "PUT",
  headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
  body: JSON.stringify({ snapshot_id: snapshot.snapshot_id, schema_version: snapshot.schema_version, as_of: snapshot.as_of, envelope }),
});
console.log(`upload: ${res.status} ${await res.text()}`);
console.log(`token:  ${token}`);
console.log(`mcp:    ${base}/mcp/${token}`);
