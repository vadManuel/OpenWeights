import { afterEach, describe, expect, it, vi } from "vitest";
import { openAccount } from "../src/crypto";
import { LiveClock, MAX_SOCKETS, MemoryLiveChannel, PING, PONG } from "../src/live";
import { callJson, connect, docSnapshot, generateToken, makeApp, uploadSnapshot } from "./helpers";

/** An app with live updates, and an account that has synced once. */
async function setup({ synced = true } = {}) {
  const app = makeApp();
  const channel = new MemoryLiveChannel();
  (app.env as any).channel = channel;
  const token = generateToken();
  if (synced) await uploadSnapshot(app, token, docSnapshot());
  const { accountId } = (await openAccount(token))!;
  return { app, channel, token, accountId };
}

const open = (app: ReturnType<typeof makeApp>, token: string | null, upgrade = true) =>
  app.fetch("/api/live/socket", {
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), ...(upgrade ? { upgrade: "websocket" } : {}) },
  });

describe("live socket route", () => {
  it("hands an upgrade to the account's object, with how many items are waiting", async () => {
    const { app, channel, token, accountId } = await setup();
    expect((await open(app, token)).headers.get("x-test-upgraded")).toBe("1");
    expect(channel.connects).toEqual([{ accountId, pending: 0 }]);

    const client = await connect(app, token);
    await callJson(client, "save_note", { text: "Knee sore after squats", tags: ["pain"] });
    await open(app, token);
    expect(channel.connects.at(-1)).toEqual({ accountId, pending: 1 });
  });

  it("refuses without the phone's token, without an upgrade, or before the first sync", async () => {
    const { app, channel, token } = await setup();
    expect((await open(app, null)).status).toBe(401);
    expect((await open(app, "not-a-token")).status).toBe(401);
    expect((await open(app, token, false)).status).toBe(426);
    const fresh = await setup({ synced: false });
    expect((await open(fresh.app, fresh.token)).status).toBe(409);
    expect(channel.connects).toEqual([]);
    expect(fresh.channel.connects).toEqual([]);
  });

  it("answers 501 on a server without live updates", async () => {
    const app = makeApp();
    const token = generateToken();
    await uploadSnapshot(app, token, docSnapshot());
    expect((await open(app, token)).status).toBe(501);
  });
});

describe("telling the open app to sync", () => {
  it("nudges once per assistant call that queued something", async () => {
    const { app, channel, token, accountId } = await setup();
    const client = await connect(app, token);
    await callJson(client, "save_note", { text: "Slept badly", tags: [] });
    expect(channel.notified).toEqual([accountId]);
    await callJson(client, "log_body_metrics", {
      metrics: [
        { type: "weight_kg", date: "2026-12-10", value: 82.5 },
        { type: "sleep_hours", date: "2026-12-10", value: 7 },
      ],
    });
    expect(channel.notified).toEqual([accountId, accountId]);
  });

  it("doesn't nudge for reads or refused writes", async () => {
    const { app, channel, token } = await setup();
    const client = await connect(app, token);
    await callJson(client, "get_training_context");
    await callJson(client, "list_workouts");
    expect((await callJson(client, "save_note", { tags: ["pain"] })).text).toMatch(/text is required/);
    expect(channel.notified).toEqual([]);
  });

  it("still saves when the nudge fails", async () => {
    const { app, channel, token } = await setup();
    channel.failNotify = true;
    const client = await connect(app, token);
    const r = await callJson(client, "save_note", { text: "Shoulder fine today", tags: [] });
    expect(r.isError).toBeFalsy();
    const res = await app.fetch("/api/outbox", { headers: { authorization: `Bearer ${token}` } });
    expect((await res.json<any>()).items).toHaveLength(1);
  });
});

/** A socket as the object sees it. */
class FakeSocket {
  sent: string[] = [];
  closed: { code: number; reason: string } | null = null;
  constructor(public broken = false) {}
  send(s: string) {
    if (this.broken || this.closed) throw new TypeError("WebSocket is closed");
    this.sent.push(s);
  }
  close(code: number, reason: string) {
    if (code === 1005 || code === 1006) throw new TypeError("invalid close code");
    this.closed = { code, reason };
  }
}

/** The object with a fake state, and the Workers globals Node doesn't have. */
function liveClock(open: FakeSocket[] = []) {
  const sockets = [...open];
  let autoResponse: unknown;
  vi.stubGlobal(
    "WebSocketRequestResponsePair",
    class {
      constructor(public request: string, public response: string) {}
    },
  );
  vi.stubGlobal(
    "WebSocketPair",
    class {
      0 = new FakeSocket();
      1 = new FakeSocket();
    },
  );
  // Node's Response refuses status 101.
  vi.stubGlobal(
    "Response",
    class {
      constructor(public body: unknown, public init: { status: number; webSocket?: unknown }) {}
      get status() { return this.init.status; }
    },
  );
  const storage = { deleteAlarm: vi.fn(async () => {}), deleteAll: vi.fn(async () => {}) };
  const ctx = {
    storage,
    acceptWebSocket: (ws: FakeSocket) => sockets.push(ws),
    getWebSockets: () => sockets.filter((s) => !s.closed),
    setWebSocketAutoResponse: (pair: unknown) => (autoResponse = pair),
  };
  const clock = new LiveClock(ctx as any, {});
  return { clock, sockets, storage, autoResponse: () => autoResponse as { request: string; response: string } };
}

const messages = (s: FakeSocket) => s.sent.map((m) => JSON.parse(m));

describe("LiveClock sockets", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("answers pings itself, so an idle socket never wakes the object", () => {
    const { autoResponse } = liveClock();
    expect(autoResponse()).toMatchObject({ request: PING, response: PONG });
  });

  it("says hello with the waiting count, and keeps at most a few sockets", async () => {
    const old = Array.from({ length: MAX_SOCKETS }, () => new FakeSocket());
    const { clock, sockets } = liveClock(old);
    const res = (await clock.fetch(new Request("https://live/socket?pending=3"))) as any;
    expect(res.status).toBe(101);
    const accepted = sockets.at(-1)!;
    expect(messages(accepted)).toEqual([{ t: "hello", pending: 3 }]);
    expect(old[0]!.closed?.code).toBe(1008); // the oldest made room
    expect(old.slice(1).every((s) => !s.closed)).toBe(true);
    await clock.fetch(new Request("https://live/socket?pending=nonsense"));
    expect(messages(sockets.at(-1)!)).toEqual([{ t: "hello", pending: 0 }]);
  });

  it("tells every open socket to sync, past one that's gone", async () => {
    const a = new FakeSocket();
    const gone = new FakeSocket(true);
    const b = new FakeSocket();
    const { clock } = liveClock([a, gone, b]);
    expect(clock.broadcast({ t: "sync" })).toBe(2);
    await clock.fetch(new Request("https://live/notify", { method: "POST" }));
    expect(messages(a)).toEqual([{ t: "sync" }, { t: "sync" }]);
    expect(messages(b)).toEqual([{ t: "sync" }, { t: "sync" }]);
  });

  it("closes the sockets when the account is deleted", async () => {
    const a = new FakeSocket();
    const { clock, storage } = liveClock([a]);
    await clock.fetch(new Request("https://live/", { method: "DELETE" }));
    expect(storage.deleteAll).toHaveBeenCalled();
    expect(a.closed?.code).toBe(1000);
  });

  it("finishes a close the phone started, even an abnormal one", async () => {
    const { clock } = liveClock();
    const a = new FakeSocket();
    await clock.webSocketClose(a as any, 1001, "going away");
    expect(a.closed).toEqual({ code: 1001, reason: "going away" });
    const b = new FakeSocket();
    await clock.webSocketClose(b as any, 1006, "");
    expect(b.closed?.code).toBe(1000);
  });
});
