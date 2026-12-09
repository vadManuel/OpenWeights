# Clout MCP server

Cloudflare Worker that connects a user's AI assistant (Claude, ChatGPT, Gemini, …)
to their Clout data. The phone stays the source of truth: it uploads an encrypted
training snapshot, and the assistant reads it through MCP tools. Design:
[`docs/snapshot-schema.md`](../docs/snapshot-schema.md), [`docs/plan-schema.md`](../docs/plan-schema.md).

## Endpoints

| Path | Who | What |
|---|---|---|
| `POST /mcp/<token>` | assistant | MCP, Streamable HTTP, stateless, JSON responses |
| `PUT /api/snapshot` | phone | upload the encrypted snapshot (≤ 512 KB) |
| `GET /api/outbox` | phone | plans / programs / gym changes waiting for pickup |
| `POST /api/outbox/ack` | phone | `{ ids }` delivered, delete them |
| `DELETE /api/account` | phone | delete everything for this account |

The phone sends `Authorization: Bearer <token>`. The token is 48 random bytes made by
the phone (base64url, 64 chars): a 16-byte account id plus a 32-byte secret.
The connector URL carries the same token in its path, because connector URLs can't
carry headers. **Never log request URLs.**

## Encryption

Data is stored as AES-256-GCM ciphertext under `HKDF-SHA256(secret, salt = account id,
info = "clout/v1/data")`, with AAD `"<accountIdHex>:<kind>:<recordId>"` (see
`src/crypto.ts`). The phone encrypts snapshots, and the server encrypts outbox
items. The server never stores the secret, only its SHA-256, so the database alone
can't be read. It does decrypt while handling a request, because the assistant
needs the plaintext.

## Tools (so far)

- `get_training_context`: the snapshot, with optional sections and a staleness note after 48 h
- `search_exercises`: catalog and custom exercises, filtered to what the gym can do
- `get_exercise`: full details and instructions

Next: plan validation, `prepare_import` (import links), `save_workout_plan` /
`save_program` / `save_gym` (outbox), `list_plans`, `cancel_plan`, and the gym overlay.

## Develop

```sh
npm install
npm test                      # unit + in-process MCP client tests
npm run typecheck
npm run db:migrate:local
npm run dev                   # http://localhost:8787
npx tsx scripts/dev-seed.ts   # plays the phone; prints a connector URL
```

To try it from Claude before deploying, expose the dev server with a tunnel (e.g.
`cloudflared tunnel --url http://localhost:8787`), run the seed script against the
tunnel URL, and add the printed `/mcp/<token>` URL as a custom connector.

## Deploy

```sh
npx wrangler d1 create clout             # paste database_id into wrangler.jsonc
npx wrangler d1 migrations apply clout --remote
npm run deploy
```
