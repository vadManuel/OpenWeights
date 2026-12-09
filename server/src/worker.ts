import { handle } from "./app";
import { D1Store } from "./store";

export interface Env {
  DB: D1Database;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handle(request, { store: new D1Store(env.DB) });
  },
} satisfies ExportedHandler<Env>;
