import { handle } from "./app";
import { D1Store } from "./store";

export interface Env {
  DB: D1Database;
  IMPORT_BASE?: string;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handle(request, { store: new D1Store(env.DB), importBase: env.IMPORT_BASE });
  },
} satisfies ExportedHandler<Env>;
