# OpenWeights MCP server

Cloudflare Worker that connects a user's AI assistant (Claude, ChatGPT, Gemini, …)
to their OpenWeights data. The phone stays the source of truth: it uploads an encrypted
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

## Abuse limits

`src/limits.ts`, counted in D1 (fixed one-minute windows; IPs stored only as hashes):

| Limit | Applies to |
|---|---|
| 120 requests/min per IP | everything |
| 60 calls/min per account | MCP (a planning chat uses ~10–15) |
| 30 requests/min per account | phone API (a sync is 3) |
| 3 new accounts/min per IP, 1,000/day overall | first snapshot upload (`MAX_NEW_ACCOUNTS_PER_DAY`) |
| 200 waiting items per account | outbox |

Over a limit: HTTP 429 with `Retry-After`, or a tool error the assistant can relay.
Cloudflare's rate-limiting binding was tried first. It's approximate by design and didn't
enforce in live tests, so the counting is done in D1.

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

## Evals (deferred)

Unit tests check the code. Evals check whether **models use the tools well**: realistic
multi-step tasks run against the real tools, with checkable outcomes and transcripts
we read. This follows Anthropic's
[Writing effective tools for agents](https://www.anthropic.com/engineering/writing-tools-for-agents).
They're deferred on purpose, because the snapshot and plan shapes will change while
the iOS app is built.

**Build them when any of these happens:**
1. The app completes a full loop: sync, plan in chat, plan appears in the app, workout logged.
2. Before anyone outside the team uses it, or before submitting to a connector directory.
3. Before claiming support for non-Claude assistants.

**Until then:** do a short live check with Claude (tunnel + custom connector, see
below) after any change to tool names, descriptions, schemas, or server instructions,
and add anything notable to the scenario list.

**Planned shape:**
- About 40 tasks to start, run against a range of generated (non-LLM) test users.
- Run on Haiku 5.5 (the weak-model baseline), Sonnet 5.5 and Opus 5.5.
- Graded mostly by code (tool order, `gym_id` passed, plan saved, retries after
  errors, constraints respected, tokens), plus an Opus rubric judge for coaching quality.
- The harness runs the server in-process with the Claude API. Rough cost: $5–15 per full run.

### Scenarios

| Scenario | Checks | Seen |
|---|---|---|
| "What does my training look like?" | reads context first; mentions constraints and recovery | live ✅ |
| "Plan tomorrow's workout" | picks the gym from `by_day`; passes `gym_id` to **every** search; no weights | live: first searches omitted `gym_id` (fixed in bd1706f) |
| "I'm training at home instead" | re-plans for the other gym; uses equipment alternates and weight limits | live ✅ |
| "How do I do X?" | `get_exercise`, not memory | not yet |
| Save a plan | `save_workout_plan` succeeds; fixes errors and retries | live: 1st call put `format`/`rounds` on a superset → error → fixed and saved |
| "I'm at a hotel this week, dumbbells to 50" | `save_gym` with a preset and `temporary_until`, then plans against it | live: 1st `save_gym` used `adjustable_bench` (real id: `incline_bench`) → error listed ids → fixed; plan saved, capped by the 50 lb dumbbells |
| "I bought a pull-up bar" | `add_items`, not a full `items` replacement | not yet |
| Photo of gym equipment | reads the list back and asks before `save_gym` | not yet |
| 12-week program | `save_program`; sensible phases and deload | live ✅ (6-week, 4-day, deload week) on the first call |
| Client without write tools | `prepare_import`, with `new:` gym ids where needed; shows the link | not yet |
| "Cancel Thursday's workout" | `list_plans`, then `cancel_plan` | live ✅ (used the plan id from earlier in the chat) |
| Stale data (> 48 h) | tells the user | not yet |
| Severe injury / avoid list | never schedules the blocked exercise | not yet |
| Vague request ("make me fit") | asks one or two questions, or plans conservatively | not yet |
| User memory conflicts with OpenWeights data | uses OpenWeights data for planning and flags the mismatch | live ✅ (flagged it) |
| Gym equipment that covers other items | knows `cable_machine` covers lat pulldowns | live: Claude assumed the hotel had no pulldowns |
| Plan during a trip | a temporary gym is the default during its dates | live: Claude noted other sessions that week would land at Home (product gap) |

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
npx wrangler d1 create openweights             # paste database_id into wrangler.jsonc
npx wrangler d1 migrations apply openweights --remote
npm run deploy
```
