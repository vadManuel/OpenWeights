/**
 * Apple Push Notification service: Live Activity updates only.
 *
 * Signed with a token-based APNs key (.p8): an ES256 JWT, renewed well inside Apple's
 * one-hour limit. WebCrypto's ECDSA signature is already the raw r||s form a JWT uses.
 */
import { b64urlEncode } from "./crypto";

export interface ApnsConfig {
  /** The .p8 file's contents (PEM, PKCS#8). */
  key: string;
  keyId: string;
  teamId: string;
  /** The app's bundle id; Live Activity pushes go to "<bundle id>.push-type.liveactivity". */
  bundleId: string;
}

export const APNS_HOSTS = { production: "api.push.apple.com", sandbox: "api.sandbox.push.apple.com" } as const;

let cached: { keyId: string; iat: number; jwt: string } | undefined;

/** The provider token. Reused for 50 minutes (Apple refuses ones older than an hour). */
export async function providerToken(cfg: ApnsConfig, nowS: number): Promise<string> {
  if (cached && cached.keyId === cfg.keyId && nowS - cached.iat < 50 * 60) return cached.jwt;
  const der = Uint8Array.from(atob(cfg.key.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const enc = (o: unknown) => b64urlEncode(new TextEncoder().encode(JSON.stringify(o)));
  const unsigned = `${enc({ alg: "ES256", kid: cfg.keyId })}.${enc({ iss: cfg.teamId, iat: nowS })}`;
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned));
  const jwt = `${unsigned}.${b64urlEncode(new Uint8Array(sig))}`;
  cached = { keyId: cfg.keyId, iat: nowS, jwt };
  return jwt;
}

export interface PushResult {
  ok: boolean;
  status: number;
  /** Apple's reason on failure: "BadDeviceToken", "ExpiredToken", … */
  reason?: string;
}

/** The body of a Live Activity update: the new content state, as of `atS`. */
export function liveUpdateBody(contentState: unknown, atS: number): string {
  return JSON.stringify({ aps: { timestamp: atS, event: "update", "content-state": contentState } });
}

/** Sends one Live Activity update to the activity's push token. */
export async function sendLiveUpdate(
  cfg: ApnsConfig,
  push: { token: string; sandbox: boolean; contentState: unknown; atS: number },
  nowS: number,
  fetchFn: typeof fetch = fetch,
): Promise<PushResult> {
  const host = push.sandbox ? APNS_HOSTS.sandbox : APNS_HOSTS.production;
  const res = await fetchFn(`https://${host}/3/device/${push.token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${await providerToken(cfg, nowS)}`,
      "apns-push-type": "liveactivity",
      "apns-topic": `${cfg.bundleId}.push-type.liveactivity`,
      "apns-priority": "10",
      // Worthless once the next clock would have run out: don't deliver it late.
      "apns-expiration": String(push.atS + 120),
    },
    body: liveUpdateBody(push.contentState, push.atS),
  });
  if (res.status === 200) return { ok: true, status: 200 };
  const reason = ((await res.json().catch(() => ({}))) as { reason?: string }).reason;
  return { ok: false, status: res.status, reason };
}
