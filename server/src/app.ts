import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import { z } from "zod";
import { type Account, type Envelope, open, openAccount, safeEqual } from "./crypto";
import { HISTORY_KIND, HISTORY_RECORD, HistoryDoc } from "./history";
import { SERVER_NAME, SERVER_VERSION, SOURCE_URL, buildMcpServer } from "./mcp";
import { Snapshot } from "./snapshot";
import { DEFAULT_MAX_NEW_ACCOUNTS_PER_DAY, type Limits, noLimits } from "./limits";
import { type LiveChannel, LiveSchedule, type LiveClocks } from "./live";
import type { Store } from "./store";

export interface AppEnv {
  store: Store;
  now?: () => Date;
  /** Where import links point (a Universal Link domain). Default: <origin>/import. */
  importBase?: string;
  /**
   * Comma-separated "<team id>.<bundle id>" of apps that may open import links as
   * Universal Links. Unset: no apple-app-site-association file (a self-host without an app).
   */
  appleAppIds?: string;
  limits?: Limits;
  maxNewAccountsPerDay?: number;
  /** Lock-screen clock pushes (#3). Unset: the routes answer 501 (a self-host without APNs). */
  live?: LiveClocks;
  /** Live updates while the app is open. Unset: the socket route answers 501. */
  channel?: LiveChannel;
  /** Runs work after the response (the Worker's ctx.waitUntil); awaited when unset. */
  waitUntil?: (p: Promise<unknown>) => void;
}

const MAX_SNAPSHOT_BYTES = 512 * 1024;
/** Under D1's 2 MB limit for one value, with room for the row's other columns. */
const MAX_HISTORY_BYTES = 1_900_000;

/** Phone calls that show the app is still using an account (see src/retention.ts). */
const SYNC_ROUTES = new Set(["PUT /api/snapshot", "PUT /api/history", "GET /api/outbox", "POST /api/outbox/ack"]);

const EnvelopeSchema = z.object({ v: z.literal(1), nonce: z.string(), ciphertext: z.string() });
const SnapshotUpload = z.object({
  snapshot_id: z.string().min(1).max(64),
  schema_version: z.string().max(16),
  as_of: z.iso.datetime({ offset: true }),
  envelope: EnvelopeSchema,
});
const HistoryUpload = z.object({ as_of: z.iso.datetime({ offset: true }), envelope: EnvelopeSchema });

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

const notFound = () => json({ error: "not_found" }, 404);

function tooMany(message: string, retryAfterS = 60): Response {
  return new Response(JSON.stringify({ error: "rate_limited", message, retry_after_s: retryAfterS }), {
    status: 429,
    headers: { "content-type": "application/json", "retry-after": String(retryAfterS) },
  });
}

/**
 * Resolves a token to an account the caller may act as. A token for an account that
 * doesn't exist yet is valid (the first snapshot upload creates it); a token whose
 * secret doesn't match an existing account is not.
 */
async function authorize(token: string, store: Store): Promise<{ account: Account; exists: boolean } | null> {
  const account = await openAccount(token);
  if (!account) return null;
  const row = await store.getAccount(account.accountId);
  if (row && !safeEqual(row.secretHash, account.secretHash)) return null;
  return { account, exists: !!row };
}

export async function handle(request: Request, env: AppEnv): Promise<Response> {
  const now = env.now ?? (() => new Date());
  const limits = env.limits ?? noLimits;
  const url = new URL(request.url);
  const path = url.pathname;
  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";

  if (!(await limits.allow("ip", ip))) return tooMany("Too many requests from this network. Try again in a minute.");

  if (path === "/" && request.method === "GET") {
    return json({ name: SERVER_NAME, version: SERVER_VERSION, license: "AGPL-3.0-only", source: SOURCE_URL });
  }

  // Import links land here when the app isn't installed. The plan stays in the URL
  // fragment, which the browser never sends, so this page never sees it.
  if (path === "/import" && request.method === "GET") {
    return new Response(IMPORT_PAGE, { headers: { "content-type": "text/html; charset=utf-8" } });
  }

  // Lets the iOS app open import links itself instead of this server's page. Apple's
  // CDN fetches it, so it must be JSON at exactly this path with no redirect.
  if (path === "/.well-known/apple-app-site-association" && request.method === "GET") {
    const appIDs = (env.appleAppIds ?? "").split(",").map((s) => s.trim()).filter(Boolean);
    if (appIDs.length === 0) return notFound();
    return json({
      applinks: { details: [{ appIDs, components: [{ "/": "/import", comment: "Import links from the assistant" }] }] },
    });
  }

  // MCP endpoint. The token is in the path because connector URLs can't carry headers.
  const mcp = path.match(/^\/mcp\/([A-Za-z0-9_-]{64})\/?$/);
  if (mcp) {
    const auth = await authorize(mcp[1]!, env.store);
    if (!auth) return notFound();
    if (request.method !== "POST") {
      // Stateless server: no standalone SSE stream and no sessions to delete.
      return new Response(null, { status: 405, headers: { allow: "POST" } });
    }
    if (!(await limits.allow("mcp", auth.account.accountId))) {
      return tooMany("Too many OpenWeights tool calls in the last minute. Wait a minute, then continue.");
    }
    const importBase = env.importBase ?? `${url.origin}/import`;
    let queued = false;
    const server = buildMcpServer({ account: auth.account, store: env.store, now, importBase, onQueued: () => (queued = true) });
    const transport = new WebStandardStreamableHTTPServerTransport({
      sessionIdGenerator: undefined,
      enableJsonResponse: true,
    });
    await server.connect(transport);
    // JSON responses: the tools have finished when this resolves.
    const response = await transport.handleRequest(request);
    // Something is waiting for the phone: an open app syncs now instead of on its next open.
    if (queued && env.channel) {
      const nudge = env.channel.notify(auth.account.accountId).catch((e) => console.log(`live notify failed: ${e}`));
      if (env.waitUntil) env.waitUntil(nudge);
      else await nudge;
    }
    return response;
  }

  // Phone API. The token travels in the Authorization header.
  if (path.startsWith("/api/")) {
    const bearer = request.headers.get("authorization")?.match(/^Bearer ([A-Za-z0-9_-]{64})$/)?.[1];
    const auth = bearer ? await authorize(bearer, env.store) : null;
    if (!auth) return json({ error: "unauthorized" }, 401);
    const { account } = auth;
    const route = `${request.method} ${path}`;
    if (!(await limits.allow("phone", account.accountId))) return tooMany("Syncing too often. Try again in a minute.");
    // Only the phone keeps an account alive: an assistant reading old data through MCP
    // isn't a sign anyone still has the app. New accounts get it when created.
    if (auth.exists && SYNC_ROUTES.has(route)) await env.store.touchAccount(account.accountId, now().toISOString());

    if (route === "PUT /api/snapshot") {
      const raw = await request.text();
      if (raw.length > MAX_SNAPSHOT_BYTES) return json({ error: "too_large", max_bytes: MAX_SNAPSHOT_BYTES }, 413);
      const parsed = SnapshotUpload.safeParse(safeJson(raw));
      if (!parsed.success) return json({ error: "invalid_request", issues: parsed.error.issues }, 400);
      const up = parsed.data;
      // Check the ciphertext is readable and well-formed before storing it, so a
      // client bug surfaces here instead of in the middle of a conversation.
      let inner: unknown;
      try {
        inner = await open(account, "snapshot", up.snapshot_id, up.envelope as Envelope);
      } catch {
        return json({ error: "undecryptable" }, 422);
      }
      const snap = Snapshot.safeParse(inner);
      if (!snap.success) return json({ error: "invalid_snapshot", issues: snap.error.issues.slice(0, 20) }, 422);
      if (snap.data.snapshot_id !== up.snapshot_id || snap.data.as_of !== up.as_of) {
        return json({ error: "metadata_mismatch" }, 422);
      }
      if (!auth.exists) {
        if (!(await limits.allow("create", ip))) return tooMany("Too many new accounts from this network. Try again in a minute.");
        const dayStart = now().toISOString().slice(0, 10) + "T00:00:00.000Z";
        const created = await env.store.countAccountsCreatedSince(dayStart);
        if (created >= (env.maxNewAccountsPerDay ?? DEFAULT_MAX_NEW_ACCOUNTS_PER_DAY)) {
          return json({ error: "signups_paused", message: "This server isn't accepting new accounts today. Try again tomorrow." }, 503);
        }
        await env.store.createAccount(account.accountId, account.secretHash, now().toISOString());
      }
      await env.store.putSnapshot(account.accountId, {
        snapshotId: up.snapshot_id,
        schemaVersion: up.schema_version,
        asOf: up.as_of,
        sizeBytes: raw.length,
        envelope: up.envelope as Envelope,
      });
      return json({ ok: true, snapshot_id: up.snapshot_id });
    }

    if (route === "PUT /api/history") {
      // The snapshot upload creates the account (and applies the signup limits); the
      // history only ever follows it.
      if (!auth.exists) return json({ error: "no_account", message: "Upload a snapshot first." }, 409);
      const tooLarge = () => json({ error: "too_large", max_bytes: MAX_HISTORY_BYTES }, 413);
      if (Number(request.headers.get("content-length") ?? 0) > MAX_HISTORY_BYTES) return tooLarge();
      const raw = await request.text();
      if (raw.length > MAX_HISTORY_BYTES) return tooLarge();
      const parsed = HistoryUpload.safeParse(safeJson(raw));
      if (!parsed.success) return json({ error: "invalid_request", issues: parsed.error.issues }, 400);
      const up = parsed.data;
      let inner: unknown;
      try {
        inner = await open(account, HISTORY_KIND, HISTORY_RECORD, up.envelope as Envelope);
      } catch {
        return json({ error: "undecryptable" }, 422);
      }
      const doc = HistoryDoc.safeParse(inner);
      if (!doc.success) return json({ error: "invalid_history", issues: doc.error.issues.slice(0, 20) }, 422);
      if (doc.data.as_of !== up.as_of) return json({ error: "metadata_mismatch" }, 422);
      await env.store.putHistoryDoc(account.accountId, {
        asOf: up.as_of,
        sizeBytes: raw.length,
        updatedAt: now().toISOString(),
        envelope: up.envelope as Envelope,
      });
      return json({ ok: true, as_of: up.as_of });
    }

    if (route === "GET /api/outbox") {
      const items = auth.exists ? await env.store.listOutbox(account.accountId, now().toISOString()) : [];
      return json({
        items: items.map((i) => ({ id: i.id, kind: i.kind, created_at: i.createdAt, envelope: i.envelope })),
      });
    }

    if (route === "POST /api/outbox/ack") {
      const body = z.object({ ids: z.array(z.string()).max(100) }).safeParse(safeJson(await request.text()));
      if (!body.success) return json({ error: "invalid_request" }, 400);
      const deleted = await env.store.deleteOutbox(account.accountId, body.data.ids);
      return json({ ok: true, deleted });
    }

    // The phone is going to sleep with a clock running: push the card that comes after it.
    if (route === "PUT /api/live") {
      if (!env.live) return json({ error: "not_configured" }, 501);
      const parsed = LiveSchedule.safeParse(safeJson(await request.text()));
      if (!parsed.success) return json({ error: "invalid_request", issues: parsed.error.issues.slice(0, 10) }, 400);
      await env.live.schedule(account.accountId, parsed.data);
      return json({ ok: true });
    }

    // Back in the app (or the workout ended): nothing to push.
    if (route === "DELETE /api/live") {
      if (!env.live) return json({ error: "not_configured" }, 501);
      await env.live.cancel(account.accountId);
      return json({ ok: true });
    }

    // The open app's live socket (src/live.ts). Only for an account that exists: the first
    // sync creates it.
    if (route === "GET /api/live/socket") {
      if (!env.channel) return json({ error: "not_configured" }, 501);
      if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return json({ error: "upgrade_required" }, 426);
      if (!auth.exists) return json({ error: "no_account", message: "Sync once first." }, 409);
      const pending = await env.store.countOutbox(account.accountId, now().toISOString());
      return env.channel.connect(account.accountId, request, pending);
    }

    if (route === "DELETE /api/account") {
      await env.live?.cancel(account.accountId);
      await env.store.deleteAccount(account.accountId);
      return json({ ok: true });
    }

    return notFound();
  }

  return notFound();
}

const IMPORT_PAGE = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Open in OpenWeights</title>
<style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:32rem;margin:15vh auto;padding:0 1.5rem;color:#1c1c1e}
@media(prefers-color-scheme:dark){body{background:#000;color:#f2f2f7}}</style></head>
<body><h1>Open this in OpenWeights</h1>
<p>This link holds a workout from your assistant. Open it on the iPhone where OpenWeights is installed to review and save it.</p>
<p>Nothing in the link is sent to this server.</p>
<p><small><a href="${SOURCE_URL}">Source code</a> (AGPL-3.0)</small></p></body></html>`;

function safeJson(s: string): unknown {
  try {
    return JSON.parse(s);
  } catch {
    return undefined;
  }
}
