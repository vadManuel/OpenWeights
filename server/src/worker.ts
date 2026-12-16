import { handle } from "./app";
import { D1Limits } from "./limits";
import { DurableLiveChannel, DurableLiveClocks, apnsConfig } from "./live";
import { expireAccounts } from "./retention";
import { D1Store } from "./store";

export interface Env {
  DB: D1Database;
  IMPORT_BASE?: string;
  APPLE_APP_IDS?: string;
  MAX_NEW_ACCOUNTS_PER_DAY?: string;
  /** Lock-screen clock pushes and the open app's live socket (src/live.ts). The APNs key is a secret: `wrangler secret put APNS_KEY`. */
  LIVE?: DurableObjectNamespace;
  APNS_KEY?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_BUNDLE_ID?: string;
}

export { LiveClock } from "./live";

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    return handle(request, {
      store: new D1Store(env.DB),
      importBase: env.IMPORT_BASE,
      appleAppIds: env.APPLE_APP_IDS,
      maxNewAccountsPerDay: env.MAX_NEW_ACCOUNTS_PER_DAY ? Number(env.MAX_NEW_ACCOUNTS_PER_DAY) : undefined,
      limits: new D1Limits(env.DB),
      live: env.LIVE && apnsConfig(env) ? new DurableLiveClocks(env.LIVE) : undefined,
      channel: env.LIVE ? new DurableLiveChannel(env.LIVE) : undefined,
      waitUntil: (p) => ctx.waitUntil(p),
    });
  },

  // Daily (crons in wrangler.jsonc): delete abandoned accounts and old rate-limit counters.
  async scheduled(controller: ScheduledController, env: Env): Promise<void> {
    const expired = await expireAccounts(new D1Store(env.DB), new Date(controller.scheduledTime));
    const counters = await new D1Limits(env.DB).prune();
    console.log(`retention: deleted ${expired} accounts, ${counters} rate-limit counters`);
  },
} satisfies ExportedHandler<Env>;
