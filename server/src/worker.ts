import { handle } from "./app";
import { D1Limits } from "./limits";
import { D1Store } from "./store";

export interface Env {
  DB: D1Database;
  IMPORT_BASE?: string;
  MAX_NEW_ACCOUNTS_PER_DAY?: string;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handle(request, {
      store: new D1Store(env.DB),
      importBase: env.IMPORT_BASE,
      maxNewAccountsPerDay: env.MAX_NEW_ACCOUNTS_PER_DAY ? Number(env.MAX_NEW_ACCOUNTS_PER_DAY) : undefined,
      limits: new D1Limits(env.DB),
    });
  },
} satisfies ExportedHandler<Env>;
