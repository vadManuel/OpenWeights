import { describe, expect, it } from "vitest";
import { b64urlDecode, openAccount } from "../src/crypto";
import { liveUpdateBody, providerToken, sendLiveUpdate } from "../src/apns";
import { MAX_AHEAD_MS, MemoryLiveClocks, toJob } from "../src/live";
import { generateToken, makeApp } from "./helpers";

const TOKEN_HEX = "ab".repeat(32);
const sealedState = { phase: "set", title: "", detail: "", progress: "", sealed: "c2VhbGVk" };

function appWithLive() {
  const app = makeApp(new Date("2026-12-16T03:00:00Z"));
  const live = new MemoryLiveClocks();
  (app.env as any).live = live;
  return { ...app, live };
}

const put = (app: ReturnType<typeof makeApp>, token: string, body: unknown, method = "PUT") =>
  app.fetch("/api/live", { method, headers: { authorization: `Bearer ${token}` }, body: body === undefined ? undefined : JSON.stringify(body) });

describe("lock-screen clock pushes", () => {
  it("schedules the cards the phone sends, and cancels them", async () => {
    const app = appWithLive();
    const token = generateToken();
    const { accountId } = (await openAccount(token))!;
    const schedule = { token: TOKEN_HEX, sandbox: true, pushes: [{ at: "2026-12-16T03:01:30Z", state: sealedState }] };
    expect((await put(app, token, schedule)).status).toBe(200);
    expect(app.live.jobs.get(accountId)).toEqual(schedule);
    expect((await put(app, token, undefined, "DELETE")).status).toBe(200);
    expect(app.live.jobs.has(accountId)).toBe(false);
  });

  it("refuses a malformed token, too many cards, or a card too big for APNs", async () => {
    const app = appWithLive();
    const token = generateToken();
    const at = "2026-12-16T03:01:30Z";
    expect((await put(app, token, { token: "not hex", sandbox: true, pushes: [{ at, state: sealedState }] })).status).toBe(400);
    const nine = Array.from({ length: 9 }, () => ({ at, state: sealedState }));
    expect((await put(app, token, { token: TOKEN_HEX, sandbox: true, pushes: nine })).status).toBe(400);
    const huge = { ...sealedState, sealed: "x".repeat(4000) };
    expect((await put(app, token, { token: TOKEN_HEX, sandbox: true, pushes: [{ at, state: huge }] })).status).toBe(400);
  });

  it("answers 501 on a server without APNs", async () => {
    const app = makeApp();
    expect((await put(app, generateToken(), { token: TOKEN_HEX, sandbox: true, pushes: [] })).status).toBe(501);
  });

  it("deleting the account drops its pending cards", async () => {
    const app = appWithLive();
    const token = generateToken();
    const { accountId } = (await openAccount(token))!;
    await put(app, token, { token: TOKEN_HEX, sandbox: false, pushes: [{ at: "2026-12-16T03:01:30Z", state: sealedState }] });
    await app.fetch("/api/account", { method: "DELETE", headers: { authorization: `Bearer ${token}` } });
    expect(app.live.jobs.has(accountId)).toBe(false);
  });

  it("keeps only cards ahead and within three hours, soonest first", () => {
    const now = Date.parse("2026-12-16T03:00:00Z");
    const iso = (ms: number) => new Date(now + ms).toISOString();
    const job = toJob(
      {
        token: TOKEN_HEX.toUpperCase(),
        sandbox: true,
        pushes: [
          { at: iso(90_000), state: { n: 2 } },
          { at: iso(10_000), state: { n: 1 } },
          { at: iso(-5_000), state: { n: 0 } },
          { at: iso(MAX_AHEAD_MS + 1), state: { n: 3 } },
        ],
      },
      now,
    );
    expect(job?.token).toBe(TOKEN_HEX);
    expect(job?.pushes.map((p) => (p.state as any).n)).toEqual([1, 2]);
    expect(toJob({ token: TOKEN_HEX, sandbox: true, pushes: [{ at: iso(-1), state: {} }] }, now)).toBeNull();
  });
});

describe("APNs", () => {
  async function p8() {
    const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const der = new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer);
    const b64 = btoa(String.fromCharCode(...der)).replace(/(.{64})/g, "$1\n");
    return { pem: `-----BEGIN PRIVATE KEY-----\n${b64}\n-----END PRIVATE KEY-----\n`, pub: pair.publicKey };
  }

  it("signs an ES256 provider token Apple can check with the key's public half", async () => {
    const { pem, pub } = await p8();
    const jwt = await providerToken({ key: pem, keyId: "KEY1234567", teamId: "TEAM123456", bundleId: "app.test" }, 1_800_000_000);
    const [h, c, sig] = jwt.split(".");
    expect(JSON.parse(new TextDecoder().decode(b64urlDecode(h!)))).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(JSON.parse(new TextDecoder().decode(b64urlDecode(c!)))).toEqual({ iss: "TEAM123456", iat: 1_800_000_000 });
    const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pub, b64urlDecode(sig!), new TextEncoder().encode(`${h}.${c}`));
    expect(ok).toBe(true);
  });

  it("posts a Live Activity update to the sandbox or production host", async () => {
    const { pem } = await p8();
    const cfg = { key: pem, keyId: "KEY2234567", teamId: "TEAM123456", bundleId: "app.openweights.ios" };
    const seen: { url: string; init: RequestInit }[] = [];
    const fake = (async (url: string, init: RequestInit) => {
      seen.push({ url, init });
      return seen.length === 1 ? new Response(null, { status: 200 }) : Response.json({ reason: "BadDeviceToken" }, { status: 400 });
    }) as unknown as typeof fetch;
    const push = { token: TOKEN_HEX, sandbox: true, contentState: sealedState, atS: 1_800_000_090 };
    expect(await sendLiveUpdate(cfg, push, 1_800_000_090, fake)).toEqual({ ok: true, status: 200 });
    expect(await sendLiveUpdate(cfg, { ...push, sandbox: false }, 1_800_000_090, fake)).toEqual({ ok: false, status: 400, reason: "BadDeviceToken" });
    expect(seen[0]!.url).toBe(`https://api.sandbox.push.apple.com/3/device/${TOKEN_HEX}`);
    expect(seen[1]!.url).toBe(`https://api.push.apple.com/3/device/${TOKEN_HEX}`);
    const headers = seen[0]!.init.headers as Record<string, string>;
    expect(headers["apns-push-type"]).toBe("liveactivity");
    expect(headers["apns-topic"]).toBe("app.openweights.ios.push-type.liveactivity");
    expect(headers.authorization).toMatch(/^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    expect(JSON.parse(seen[0]!.init.body as string)).toEqual({ aps: { timestamp: 1_800_000_090, event: "update", "content-state": sealedState } });
    expect(liveUpdateBody({}, 1)).toBe('{"aps":{"timestamp":1,"event":"update","content-state":{}}}');
  });
});
