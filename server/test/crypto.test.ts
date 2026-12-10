import { describe, expect, it } from "vitest";
import { generateToken, open, openAccount, seal } from "../src/crypto";

describe("tokens and envelopes", () => {
  it("derives the same account and key from the same token", async () => {
    const token = generateToken();
    expect(token).toHaveLength(64);
    const a = (await openAccount(token))!;
    const b = (await openAccount(token))!;
    expect(a.accountId).toBe(b.accountId);
    const env = await seal(a, "snapshot", "s1", { hello: "world" });
    expect(await open(b, "snapshot", "s1", env)).toEqual({ hello: "world" });
  });

  it("rejects malformed tokens", async () => {
    expect(await openAccount("short")).toBeNull();
    expect(await openAccount("!".repeat(64))).toBeNull();
  });

  it("binds ciphertext to its record and key", async () => {
    const a = (await openAccount(generateToken()))!;
    const other = (await openAccount(generateToken()))!;
    const env = await seal(a, "snapshot", "s1", { x: 1 });
    await expect(open(a, "snapshot", "s2", env)).rejects.toThrow();
    await expect(open(a, "plan", "s1", env)).rejects.toThrow();
    await expect(open(other, "snapshot", "s1", env)).rejects.toThrow();
  });
});

describe("cross-language", () => {
  it("opens an envelope sealed by the iOS app (OpenWeightsKit)", async () => {
    const { readFileSync } = await import("node:fs");
    const v = JSON.parse(readFileSync(new URL("./fixtures/swift-vector.json", import.meta.url), "utf8"));
    const account = (await openAccount(v.token))!;
    expect(account.accountId).toBe(v.account_id_hex);
    expect(await open(account, v.kind, v.record_id, v.envelope)).toEqual(v.plaintext);
  });
});
