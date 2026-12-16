/**
 * Live Activity clocks (#3). With the phone locked and the app asleep, nothing on the phone
 * can change the lock-screen card when a rest runs out. Before it sleeps, the app sends the
 * card(s) to show when its clocks run out; a Durable Object per account keeps them, and an
 * alarm sends each one to Apple at its time.
 *
 * What the server holds is sealed by the phone with a key only the phone and its widget
 * have: the content state is placeholders plus `sealed`, so the server (and Apple) never see
 * the workout. The push token and the sealed cards are deleted once sent or cancelled.
 */
import { z } from "zod";
import { type ApnsConfig, sendLiveUpdate } from "./apns";

/** At most this many clocks ahead (a get-ready, the hold, the rest after it, …). */
export const MAX_PUSHES = 8;
/** Clocks further off than this aren't scheduled: the app will be back long before. */
export const MAX_AHEAD_MS = 3 * 60 * 60 * 1000;
const MAX_STATE_BYTES = 3000; // APNs allows 4 KB for the whole payload

export const LiveSchedule = z.object({
  /** The activity's push token, hex. */
  token: z.string().regex(/^[0-9a-fA-F]{16,256}$/),
  /** Development-signed builds get their pushes from Apple's sandbox. */
  sandbox: z.boolean(),
  pushes: z
    .array(
      z.object({
        at: z.iso.datetime({ offset: true }),
        state: z.record(z.string(), z.unknown()).refine((s) => JSON.stringify(s).length <= MAX_STATE_BYTES, "state too large"),
      }),
    )
    .min(1)
    .max(MAX_PUSHES),
});
export type LiveSchedule = z.infer<typeof LiveSchedule>;

/** Schedules or cancels an account's clock pushes. */
export interface LiveClocks {
  schedule(accountId: string, schedule: LiveSchedule): Promise<void>;
  cancel(accountId: string): Promise<void>;
}

interface Job {
  token: string;
  sandbox: boolean;
  pushes: { atMs: number; state: unknown }[];
}

/** One per account: holds what's left of the schedule and wakes for the next push. */
export class LiveClock implements DurableObject {
  constructor(
    private ctx: DurableObjectState,
    private env: { APNS_KEY?: string; APNS_KEY_ID?: string; APNS_TEAM_ID?: string; APNS_BUNDLE_ID?: string },
  ) {}

  async fetch(request: Request): Promise<Response> {
    if (request.method === "DELETE") {
      await this.ctx.storage.deleteAlarm();
      await this.ctx.storage.deleteAll();
      return new Response(null, { status: 204 });
    }
    const job = (await request.json()) as Job;
    await this.ctx.storage.put("job", job);
    await this.ctx.storage.setAlarm(job.pushes[0]!.atMs);
    return new Response(null, { status: 204 });
  }

  async alarm(): Promise<void> {
    const job = await this.ctx.storage.get<Job>("job");
    const cfg = apnsConfig(this.env);
    if (!job || !cfg) return void (await this.ctx.storage.deleteAll());
    const now = Date.now();
    const due = job.pushes.filter((p) => p.atMs <= now + 500);
    const later = job.pushes.filter((p) => p.atMs > now + 500);
    // Late (a retried alarm): only the newest card that's due still matters.
    const last = due.at(-1);
    if (last) {
      const res = await sendLiveUpdate(
        cfg,
        { token: job.token, sandbox: job.sandbox, contentState: last.state, atS: Math.floor(last.atMs / 1000) },
        Math.floor(now / 1000),
      );
      if (!res.ok) console.log(`live push failed: ${res.status} ${res.reason ?? ""}`);
      // The activity is gone or the token is wrong: nothing later will land either.
      if (!res.ok && (res.status === 410 || res.reason === "BadDeviceToken")) return void (await this.ctx.storage.deleteAll());
    }
    if (later.length === 0) return void (await this.ctx.storage.deleteAll());
    await this.ctx.storage.put("job", { ...job, pushes: later });
    await this.ctx.storage.setAlarm(later[0]!.atMs);
  }
}

export function apnsConfig(env: { APNS_KEY?: string; APNS_KEY_ID?: string; APNS_TEAM_ID?: string; APNS_BUNDLE_ID?: string }): ApnsConfig | null {
  if (!env.APNS_KEY || !env.APNS_KEY_ID || !env.APNS_TEAM_ID || !env.APNS_BUNDLE_ID) return null;
  return { key: env.APNS_KEY, keyId: env.APNS_KEY_ID, teamId: env.APNS_TEAM_ID, bundleId: env.APNS_BUNDLE_ID };
}

/** Turns a checked schedule into the object's job: times in ms, sorted, only those ahead. */
export function toJob(s: LiveSchedule, nowMs: number): Job | null {
  const pushes = s.pushes
    .map((p) => ({ atMs: Date.parse(p.at), state: p.state }))
    .filter((p) => p.atMs > nowMs && p.atMs - nowMs <= MAX_AHEAD_MS)
    .sort((a, b) => a.atMs - b.atMs);
  return pushes.length ? { token: s.token.toLowerCase(), sandbox: s.sandbox, pushes } : null;
}

/** The Durable Object namespace behind `LiveClocks`. */
export class DurableLiveClocks implements LiveClocks {
  constructor(private ns: DurableObjectNamespace, private now: () => number = Date.now) {}

  private stub(accountId: string) {
    return this.ns.get(this.ns.idFromName(accountId));
  }

  async schedule(accountId: string, schedule: LiveSchedule) {
    const job = toJob(schedule, this.now());
    if (!job) return this.cancel(accountId);
    await this.stub(accountId).fetch("https://live/", { method: "PUT", body: JSON.stringify(job) });
  }

  async cancel(accountId: string) {
    await this.stub(accountId).fetch("https://live/", { method: "DELETE" });
  }
}

/** In-memory, for tests. */
export class MemoryLiveClocks implements LiveClocks {
  jobs = new Map<string, LiveSchedule>();
  async schedule(accountId: string, schedule: LiveSchedule) { this.jobs.set(accountId, schedule); }
  async cancel(accountId: string) { this.jobs.delete(accountId); }
}
