import { b64urlDecode, b64urlEncode } from "./crypto";

/**
 * Import links carry a plan, program, and/or gym changes to the phone without the
 * server storing anything: the payload sits in the URL fragment, which browsers
 * never send to a server.
 *
 *   <importBase>#v1.<base64url(deflate-raw(JSON))>
 */
export const MAX_IMPORT_CHARS = 16 * 1024;

async function pipe(bytes: Uint8Array, stream: CompressionStream | DecompressionStream): Promise<Uint8Array> {
  const out = new Response(new Blob([bytes]).stream().pipeThrough(stream));
  return new Uint8Array(await out.arrayBuffer());
}

export async function encodeImport(payload: unknown): Promise<string> {
  const json = new TextEncoder().encode(JSON.stringify(payload));
  return `v1.${b64urlEncode(await pipe(json, new CompressionStream("deflate-raw")))}`;
}

export async function decodeImport(fragment: string): Promise<unknown> {
  const m = fragment.replace(/^#/, "").match(/^v1\.([A-Za-z0-9_-]+)$/);
  if (!m) throw new Error("not a v1 import fragment");
  const json = await pipe(b64urlDecode(m[1]!), new DecompressionStream("deflate-raw"));
  return JSON.parse(new TextDecoder().decode(json));
}
