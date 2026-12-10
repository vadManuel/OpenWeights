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

## Tools

| Tool | Kind | What it does |
|---|---|---|
| `get_training_context` | read | Snapshot, with pending gym changes applied, `today` in the user's time zone, and a staleness note after 48 h |
| `search_exercises` | read | Catalog and custom exercises, filtered to what a gym can do |
| `get_exercise` | read | Full details and instructions |
| `list_plans` | read | Plans waiting for the phone, recent plan outcomes, current program |
| `prepare_import` | read | Validates plan / program / gym changes and returns an import link. Stores nothing |
| `save_workout_plan` | write | Validates and queues 1–7 sessions for the phone |
| `save_program` | write | Validates and queues a multi-week program |
| `save_gym` | write | Creates or updates a gym, immediately visible to the other tools |
| `cancel_plan` | write | Removes a pending plan, or asks the phone to drop a delivered one |

Validation (`src/validate.ts`) returns **errors** (nothing saved) and **warnings**
(saved, worth telling the user), each with a path and a fix: unknown exercises,
equipment the gym lacks (unless an alternate fits), constraint conflicts, sets that
don't match how the exercise is measured, poor recovery, long sessions, stale data.
Structural rules live in the Zod schemas (`src/plan.ts`), so the SDK reports them as
`message at path`.

**Keep the tool definitions small.** Every chat loads them. All nine come to about
13k tokens. Prefer flat shapes and validated strings over nested unions and large
enums, which JSON Schema inlines at every use.

### Outbox payloads (decrypted by the phone)

| kind | payload |
|---|---|
| `plan` | `{ plan_id, created_at, plan }` |
| `program` | `{ program_id, created_at, program }` |
| `gym` | `{ change_id, created_at, created, gym_id, change }`: apply `change` to the gym `gym_id` (create it if `created` and missing) |
| `cancel` | `{ plan_id, created_at }`: drop the plan unless started |

The phone should upload its new snapshot **before** acking a `gym` item. The server
re-applies pending gym changes over the stored snapshot, and doing it in that order
keeps them visible throughout. Re-applying a change the phone already has is safe.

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
