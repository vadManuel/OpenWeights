/**
 * Account tokens and encryption at rest.
 *
 * Token: 48 random bytes made by the phone, base64url-encoded (64 chars).
 *   bytes 0..15  account id (public-ish: it names the database row)
 *   bytes 16..47 secret      (never stored; only its SHA-256 is)
 *
 * The same token appears in the connector URL (/mcp/<token>) and in the phone's
 * Authorization header. Everything stored is AES-256-GCM ciphertext under a key
 * derived from the secret, so the database alone reveals nothing.
 *
 * The Swift side must match exactly: HKDF-SHA256(ikm: secret, salt: accountId,
 * info: "clout/v1/data"), AES-GCM with a 12-byte random nonce, and AAD
 * "<accountIdHex>:<kind>:<recordId>".
 */

const TOKEN_BYTES = 48;
const ACCOUNT_BYTES = 16;
// "clout" is the project's original name. This label is part of the encryption contract
// with every installed app: never change it.
const HKDF_INFO = new TextEncoder().encode("clout/v1/data");

export interface Account {
  accountId: string; // hex
  secretHash: string; // hex SHA-256 of the secret
  key: CryptoKey; // AES-256-GCM
}

export interface Envelope {
  v: 1;
  nonce: string; // base64url, 12 bytes
  ciphertext: string; // base64url, includes the GCM tag
}

export function b64urlEncode(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function b64urlDecode(s: string): Uint8Array {
  if (!/^[A-Za-z0-9_-]*$/.test(s)) throw new Error("invalid base64url");
  const pad = s.length % 4 === 0 ? "" : "=".repeat(4 - (s.length % 4));
  const bin = atob(s.replace(/-/g, "+").replace(/_/g, "/") + pad);
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

function hex(bytes: Uint8Array): string {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Generates a new token. The phone does this; the server only needs it for tests and dev. */
export function generateToken(): string {
  return b64urlEncode(crypto.getRandomValues(new Uint8Array(TOKEN_BYTES)));
}

/** Parses a token and derives the account's key. Returns null for anything malformed. */
export async function openAccount(token: string): Promise<Account | null> {
  let bytes: Uint8Array;
  try {
    bytes = b64urlDecode(token);
  } catch {
    return null;
  }
  if (bytes.length !== TOKEN_BYTES) return null;
  const idBytes = bytes.slice(0, ACCOUNT_BYTES);
  const secret = bytes.slice(ACCOUNT_BYTES);
  const secretHash = hex(new Uint8Array(await crypto.subtle.digest("SHA-256", secret)));
  const ikm = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveKey"]);
  const key = await crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: idBytes, info: HKDF_INFO },
    ikm,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
  return { accountId: hex(idBytes), secretHash, key };
}

/** Constant-time comparison for equal-length hex strings. */
export function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function aad(account: Account, kind: string, recordId: string): Uint8Array {
  return new TextEncoder().encode(`${account.accountId}:${kind}:${recordId}`);
}

export async function seal(account: Account, kind: string, recordId: string, value: unknown): Promise<Envelope> {
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const plaintext = new TextEncoder().encode(JSON.stringify(value));
  const ct = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv: nonce, additionalData: aad(account, kind, recordId) },
    account.key,
    plaintext,
  );
  return { v: 1, nonce: b64urlEncode(nonce), ciphertext: b64urlEncode(new Uint8Array(ct)) };
}

export async function open<T = unknown>(account: Account, kind: string, recordId: string, env: Envelope): Promise<T> {
  const pt = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: b64urlDecode(env.nonce), additionalData: aad(account, kind, recordId) },
    account.key,
    b64urlDecode(env.ciphertext),
  );
  return JSON.parse(new TextDecoder().decode(pt)) as T;
}
